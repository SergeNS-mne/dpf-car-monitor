import Foundation

// MARK: - Поездки: сводка, графики, сравнение «Что копит сажу» (вкладка «Поездки», утверждена владельцем 22.11.2026)
//
// Всё считается из уже записанного журнала, новых запросов к машине нет.
// Сводка поездки — `TripSummary` (первая строка сжатого файла и `summary.txt`), копится построчно (`TripAccumulator`),
// чтобы текущую поездку можно было дочитывать по мере записи. Сводки хранятся отдельным файлом без срока (`TripStore`):
// журналы удаляются через 30/90 дней, а сравнение поездок нужно за месяцы.

private func num(_ v: Any?) -> Double? {
    switch v {
    case let d as Double: return d
    case let i as Int: return Double(i)
    case let n as NSNumber: return n.doubleValue
    default: return nil
    }
}

/// Сводка поездки, собираемая построчно.
public struct TripAccumulator: Sendable {
    /// Перерыв в опросе дольше этого — приложение спало (стоянка): в длительность поездки не входит.
    /// В журналах до 22.11.2026 один файл мог вмещать несколько поездок одного запуска приложения.
    public static let parkedGapSeconds: Double = 600
    /// Служба Apple Continuity, которую видно у Mac: эмулятор адаптера на Mac (`mac-lab`) показывает её
    /// в `gatt_profile`, настоящий vLinker — нет. По ней узнаются домашние проверки и в старых журналах.
    public static let macContinuityService = "D0611E78-BBB4-4591-A5F8-487910AE4366"

    private var s = TripSummary()
    private var firstMono: Double?
    private var lastPollMono: Double?
    private var lastSpeed: (mono: Double, kmh: Double)?
    private var lastRegen: (mono: Double, passive: Bool)?
    private var passiveSeconds = 0.0
    private var pollStart: String?
    private var pollEnd: String?
    private var lastSoot: Double?
    private var frozen = false
    /// Двигатель работает (последние обороты от 50): температуры масла и ОЖ в диапазон поездки — только тогда.
    /// 24.11.2026 при включённом зажигании до пуска блок ответил на `015C` нулём — «масло −40 °C» в итогах поездки.
    private var engineRunning = false

    public init() {}

    public mutating func add(_ j: [String: Any]) {
        let e = j["event"] as? String
        if e == "trip_summary" { return }
        if s.start == nil { s.start = j["ts"] as? String }
        s.end = j["ts"] as? String
        guard let mono = num(j["mono"]) else { return }
        switch e {
        case "poll":
            s.polls += 1
            if pollStart == nil { pollStart = j["ts"] as? String }
            pollEnd = j["ts"] as? String
            if firstMono == nil { firstMono = mono }
            if let p = lastPollMono, mono > p, mono - p <= Self.parkedGapSeconds { s.durationSeconds += mono - p }
            lastPollMono = mono
            if let v = num(j["speed_kmh"]) {
                if let p = lastSpeed, mono > p.mono, mono - p.mono <= 10 {
                    s.distanceKm += (p.kmh + v) / 2 * (mono - p.mono) / 3600
                }
                lastSpeed = (mono, v)
                s.maxSpeed = max(s.maxSpeed, Int(v))
            }
            if let g = num(j["soot_g"]) {
                if s.sootStart == nil { s.sootStart = g }
                s.sootEnd = g
                s.sootMax = max(s.sootMax ?? g, g)
                if !frozen { lastSoot = g }
            }
            if let r = num(j["rpm"]) { engineRunning = r >= EngineStopDetector.stoppedBelowRPM }
            // −40 °C (A = 0) — «нет значения» у блока при пуске (старые журналы писали его как температуру).
            if let v = num(j["oil_c"]), engineRunning, v > -40 {
                if s.oilStartC == nil { s.oilStartC = v }
                s.oilMinC = min(s.oilMinC ?? v, v)
                s.oilMaxC = max(s.oilMaxC ?? v, v)
            }
            if let v = num(j["coolant_c"]), engineRunning, v > -40 {
                s.coolantMinC = min(s.coolantMinC ?? v, v)
                s.coolantMaxC = max(s.coolantMaxC ?? v, v)
            }
            if let r = j["regen_read"] as? String {
                if r == "active" { s.activeRegen = true }
                if let p = lastRegen, p.passive, mono - p.mono <= 30 { passiveSeconds += mono - p.mono }
                lastRegen = (mono, r == "passive")
            }
            // Начало активной регенерации (после фильтра двух чтений) — дальше сажа падает из-за прожига:
            // участок для сравнения поездок заканчивается здесь.
            if !frozen, (j["regen_confirmed"] as? String) == "active" {
                frozen = true
                s.accumKm = s.distanceKm
                s.accumMin = s.durationSeconds / 60
                if let a = s.sootStart, let b = lastSoot { s.accumSootG = b - a }
            }
        case "km_since_regen":
            if let k = num(j["km"]) {
                if s.kmSinceRegenStart == nil { s.kmSinceRegenStart = k }
                s.kmSinceRegenEnd = k
            }
        case "engine_faults":
            let codes = [j["stored"] as? String, j["pending"] as? String].compactMap { $0 }.filter { !$0.isEmpty }
            s.engineFaults = codes.joined(separator: ",")
        case "oil_level_settled":
            s.oilLevelMM = num(j["level_mm"]).map { Int($0) }
            s.oilVolumeL = num(j["volume_l"]).flatMap { $0 >= 0 ? $0 : nil }
        case "ble_disconnected":
            s.disconnects += 1
        case "gatt_profile":
            if let services = j["services"] as? [[String: Any]],
               services.contains(where: { ($0["service"] as? String)?.uppercased() == Self.macContinuityService }) {
                s.emulator = true
            }
        default:
            break
        }
        if let name = j["adapter"] as? String, RegenHistoryPolicy.isEmulator(adapterName: name) { s.emulator = true }
    }

    public var summary: TripSummary {
        var r = s
        r.durationMin = Int((r.durationSeconds / 60).rounded())
        // Начало и конец поездки — по опросу машины (файл может начинаться раньше: запуск приложения, ожидание адаптера).
        if let pollStart { r.start = pollStart }
        if let pollEnd { r.end = pollEnd }
        r.passiveMinutes = Int((passiveSeconds / 60).rounded())
        if !frozen {
            r.accumKm = r.polls > 0 ? r.distanceKm : nil
            r.accumMin = r.polls > 0 ? r.durationSeconds / 60 : nil
            if let a = r.sootStart, let b = r.sootEnd { r.accumSootG = b - a }
        }
        r.distanceKm = (r.distanceKm * 10).rounded() / 10
        return r
    }
}

extension TripSummary {
    /// Сводка из первой строки сжатого файла — только если её записала версия с полями поездок (`duration_s`).
    /// Старые сводки неполные: такие файлы пересчитываются из журнала.
    public init?(summaryLine j: [String: Any]) {
        guard (j["event"] as? String) == "trip_summary", let d = num(j["duration_s"]),
              num(j["trip_fields"]).map(Int.init) == Self.tripFieldsVersion else { return nil }
        self.init()
        start = j["start"] as? String
        end = j["end"] as? String
        durationSeconds = d
        durationMin = Int((d / 60).rounded())
        distanceKm = num(j["distance_km"]) ?? 0
        maxSpeed = num(j["max_speed_kmh"]).map { Int($0) } ?? 0
        polls = num(j["polls"]).map { Int($0) } ?? 0
        activeRegen = (j["active_regen"] as? Bool) ?? false
        passiveMinutes = num(j["passive_regen_min"]).map { Int($0) } ?? 0
        disconnects = num(j["disconnects"]).map { Int($0) } ?? 0
        sootStart = num(j["soot_start_g"])
        sootEnd = num(j["soot_end_g"])
        sootMax = num(j["soot_max_g"])
        kmSinceRegenStart = num(j["km_since_regen_start"])
        kmSinceRegenEnd = num(j["km_since_regen_end"])
        engineFaults = j["engine_faults"] as? String
        oilLevelMM = num(j["oil_level_mm"]).map { Int($0) }
        oilVolumeL = num(j["oil_volume_l"])
        oilStartC = num(j["oil_start_c"])
        oilMinC = num(j["oil_min_c"])
        oilMaxC = num(j["oil_max_c"])
        coolantMinC = num(j["coolant_min_c"])
        coolantMaxC = num(j["coolant_max_c"])
        accumKm = num(j["soot_accum_km"])
        accumSootG = num(j["soot_accum_g"])
        accumMin = num(j["soot_accum_min"])
        emulator = (j["emulator"] as? Bool) ?? false
    }
}

// MARK: - Запись в списке поездок

public struct TripRecord: Codable, Equatable, Sendable, Identifiable {
    /// Имя файла журнала без расширения и без «-regen»: `probe-20261121-192208`.
    public var id: String
    public var start: Date
    public var end: Date
    public var durationMin: Double
    public var distanceKm: Double
    public var avgSpeedKmh: Double?
    public var maxSpeedKmh: Int
    public var oilStartC: Double?
    public var oilMinC: Double?
    public var oilMaxC: Double?
    public var coolantMinC: Double?
    public var coolantMaxC: Double?
    public var sootStartG: Double?
    public var sootEndG: Double?
    public var activeRegen: Bool
    public var passiveMinutes: Int
    public var accumKm: Double?
    public var accumSootG: Double?
    public var accumMin: Double?

    public init?(id: String, summary s: TripSummary) {
        guard s.hasDriving, !s.emulator, let a = Self.date(s.start), let b = Self.date(s.end) else { return nil }
        self.id = id
        start = a
        end = b
        durationMin = s.durationSeconds / 60
        distanceKm = s.distanceKm
        avgSpeedKmh = s.avgSpeedKmh
        maxSpeedKmh = s.maxSpeed
        oilStartC = s.oilStartC
        oilMinC = s.oilMinC
        oilMaxC = s.oilMaxC
        coolantMinC = s.coolantMinC
        coolantMaxC = s.coolantMaxC
        sootStartG = s.sootStart
        sootEndG = s.sootEnd
        activeRegen = s.activeRegen
        passiveMinutes = s.passiveMinutes
        accumKm = s.accumKm
        accumSootG = s.accumSootG
        accumMin = s.accumMin
    }

    /// В списке не показываем «поездки» без езды: подключение на минуту дома, проверка адаптера.
    public var isListed: Bool { distanceKm >= 0.1 || durationMin >= 3 }

    public var sootChangeG: Double? {
        guard let a = sootStartG, let b = sootEndG else { return nil }
        return b - a
    }

    static func date(_ ts: String?) -> Date? {
        guard let ts else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: ts) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: ts)
    }
}

// MARK: - «Что копит сажу»: сравнение групп поездок

public enum TripCompare {
    /// Граница «быстрой» поездки по средней скорости. Источник: JLR «Diesel Particulate Filter — System Operation»
    /// (TOPIx, L494): регенерация идёт при 60–120 км/ч, «возможна и при меньшей скорости, но дольше — при средней 48 км/ч (30 mph)».
    public static let briskAvgKmh: Double = 48
    /// Холодный запуск — масло ниже границы «прогрето» главного экрана (`FluidNorms`, масло от 70 °C).
    public static var warmOilC: Double { FluidNorms.bands(.oil).warmFrom }
    /// Поездка с активной регенерацией идёт в сравнение, только если до прожига ехали не меньше 10 мин.
    public static let minAccumMinutesBeforeActive: Double = 10
    /// Группа меньше 1 км — сажа на 100 км не считается (одна стоянка на холостых дала бы бесконечность).
    public static let minGroupKm: Double = 1

    public struct Group: Equatable, Sendable {
        public var trips = 0
        public var km = 0.0
        public var sootG = 0.0
        public init() {}
        /// Вся сажа группы ÷ все её километры × 100: короткая поездка не перекашивает итог.
        public var per100km: Double? { trips > 0 && km >= minGroupKm ? sootG / km * 100 : nil }
        mutating func add(km k: Double, soot g: Double) { trips += 1; km += k; sootG += g }
    }

    public struct Result: Equatable, Sendable {
        public var brisk = Group()
        public var slow = Group()
        public var coldStart = Group()
        public var warmStart = Group()
        public var trips = 0
        public var km = 0.0
        public var from: Date?
        public var to: Date?
        public var activeRegens = 0
    }

    /// Участок поездки, который идёт в сравнение: пробег, сажа, средняя скорость участка.
    static func part(_ t: TripRecord) -> (km: Double, soot: Double, avg: Double)? {
        guard t.isListed, let km = t.accumKm, let g = t.accumSootG, let m = t.accumMin, m > 0 else { return nil }
        if t.activeRegen && m < minAccumMinutesBeforeActive { return nil }
        return (km, g, km / (m / 60))
    }

    public static func compare(_ trips: [TripRecord]) -> Result {
        var r = Result()
        for t in trips where t.isListed {
            if t.activeRegen { r.activeRegens += 1 }
            guard let p = part(t) else { continue }
            r.trips += 1
            r.km += p.km
            r.from = min(r.from ?? t.start, t.start)
            r.to = max(r.to ?? t.end, t.end)
            if p.avg >= briskAvgKmh { r.brisk.add(km: p.km, soot: p.soot) } else { r.slow.add(km: p.km, soot: p.soot) }
            if let o = t.oilStartC {
                if o < warmOilC { r.coldStart.add(km: p.km, soot: p.soot) } else { r.warmStart.add(km: p.km, soot: p.soot) }
            }
        }
        return r
    }
}

// MARK: - Графики одной поездки

public struct TripSeries: Sendable {
    public struct Point: Sendable, Identifiable {
        public var id: Int
        public var date: Date
        /// Номер участка: после стоянки (перерыв в опросе) линия не соединяется.
        public var segment: Int
        public var soot: Double?
        public var oil: Double?
        public var coolant: Double?
        public var speed: Double?
    }

    public struct Band: Sendable, Identifiable {
        public var id: Int
        public var start: Date
        public var end: Date
        public var active: Bool
    }

    public var points: [Point] = []
    public var bands: [Band] = []
    public init() {}

    /// Средние за каждые `bucketSeconds` (по умолчанию 30 с): в длинной поездке десятки тысяч ответов.
    public static func build(_ lines: [[String: Any]], bucketSeconds: Double = 30) -> TripSeries {
        struct Acc { var soot = [Double](), oil = [Double](), cool = [Double](), speed = [Double](); var active = 0, passive = 0, regenReads = 0 }
        var mono0: Double?, date0: Date?
        var buckets: [Int: Acc] = [:]
        for j in lines where (j["event"] as? String) == "poll" {
            guard let mono = num(j["mono"]) else { continue }
            if mono0 == nil {
                guard let d = TripRecord.date(j["ts"] as? String) else { continue }
                mono0 = mono; date0 = d
            }
            guard let m0 = mono0, mono >= m0 else { continue }
            let k = Int((mono - m0) / bucketSeconds)
            var a = buckets[k] ?? Acc()
            if let v = num(j["soot_g"]) { a.soot.append(v) }
            if let v = num(j["oil_c"]) { a.oil.append(v) }
            if let v = num(j["coolant_c"]) { a.cool.append(v) }
            if let v = num(j["speed_kmh"]) { a.speed.append(v) }
            let st = (j["regen_confirmed"] as? String).flatMap { $0 == "unknown" ? nil : $0 } ?? (j["regen_read"] as? String)
            if let st {
                a.regenReads += 1
                if st == "active" { a.active += 1 } else if st == "passive" { a.passive += 1 }
            }
            buckets[k] = a
        }
        guard let d0 = date0 else { return TripSeries() }
        func avg(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        var out = TripSeries()
        var segment = 0
        var prevK: Int?
        let gapBuckets = Int(TripAccumulator.parkedGapSeconds / bucketSeconds)
        let mergeBuckets = max(1, Int(120 / bucketSeconds))
        var band: (start: Int, end: Int, active: Bool)?
        func closeBand() {
            guard let b = band else { return }
            out.bands.append(Band(id: out.bands.count, start: d0.addingTimeInterval(Double(b.start) * bucketSeconds),
                                  end: d0.addingTimeInterval(Double(b.end + 1) * bucketSeconds), active: b.active))
            band = nil
        }
        for k in buckets.keys.sorted() {
            let a = buckets[k]!
            if let p = prevK, k - p > gapBuckets { segment += 1; closeBand() }
            prevK = k
            out.points.append(Point(id: k, date: d0.addingTimeInterval((Double(k) + 0.5) * bucketSeconds), segment: segment,
                                    soot: avg(a.soot), oil: avg(a.oil), coolant: avg(a.cool), speed: avg(a.speed)))
            // Состояние отрезка: активная, если было хоть одно подтверждённое «активная»; пассивная — если большинство чтений.
            let state: Bool? = a.active > 0 ? true : (a.regenReads > 0 && a.passive * 2 > a.regenReads ? false : nil)
            // Короткие провалы (до 2 мин) внутри одной регенерации не дробят полосу.
            if let st = state {
                if let b = band, b.active == st, k - b.end <= mergeBuckets { band = (b.start, k, st) } else { closeBand(); band = (k, k, st) }
            } else if let b = band, k - b.end > mergeBuckets {
                closeBand()
            }
        }
        closeBand()
        return out
    }
}

// MARK: - Хранилище сводок (файл без срока хранения)

public enum TripStore {
    public struct File: Codable, Equatable, Sendable {
        /// 2 — 22.11.2026: сеансы с эмулятором на Mac не считаются поездками (список пересобирается).
        /// 3 — 24.11.2026: температуры только при работающем двигателе (список пересобирается).
        /// 4 — 25.11.2026: −40 °C в первые секунды после пуска — не температура (список пересобирается).
        public static let currentVersion = 4
        public var version = currentVersion
        public var trips: [TripRecord] = []
        /// Журналы без езды — чтобы не перечитывать их при каждом запуске.
        public var skipped: [String] = []
        public init() {}
    }

    public static func decode(_ data: Data?) -> File {
        guard let data, let f = try? JSONDecoder.trips.decode(File.self, from: data),
              f.version == File.currentVersion else { return File() }
        return f
    }

    public static func encode(_ f: File) -> Data? { try? JSONEncoder.trips.encode(f) }

    public static func upsert(_ r: TripRecord, in f: inout File) {
        f.trips.removeAll { $0.id == r.id }
        f.trips.append(r)
        f.trips.sort { $0.start > $1.start }
    }

    public static func known(_ id: String, in f: File) -> Bool {
        f.trips.contains { $0.id == id } || f.skipped.contains(id)
    }

    /// `probe-20261121-192208-regen.jsonl.gz` → `probe-20261121-192208`.
    public static func tripID(fileName n: String) -> String {
        var s = n
        for suffix in [".gz", ".jsonl", "-regen"] where s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        return s
    }
}

extension JSONDecoder {
    static var trips: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

extension JSONEncoder {
    static var trips: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }
}
