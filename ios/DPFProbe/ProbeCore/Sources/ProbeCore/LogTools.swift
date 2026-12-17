import Foundation
import Compression

// MARK: - Журнал: сжатие, сводка поездки, таблицы для разбора (21.11.2026)
//
// Исходник — JSONL (строка — событие, сырые байты ответов): по нему можно пересчитать всё заново.
// Закрытые файлы хранятся сжатыми (.jsonl.gz — стандартный gzip, открывается на Mac и в Python),
// первой строкой — сводка поездки `trip_summary`. Для выгрузки строятся две таблицы CSV и текстовая сводка.

public enum Gzip {
    /// Стандартный gzip (RFC 1952): заголовок, DEFLATE, CRC32, длина.
    public static func compress(_ data: Data) -> Data? {
        let capacity = data.count + data.count / 16 + 1024
        var out = Data(count: capacity)
        let n = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)   // у Apple ZLIB — «голый» DEFLATE
            }
        }
        guard n > 0 || data.isEmpty else { return nil }
        var gz = Data([0x1F, 0x8B, 0x08, 0, 0, 0, 0, 0, 0, 0xFF])
        if data.isEmpty { gz.append(contentsOf: [0x03, 0x00]) } else { gz.append(out.prefix(n)) }
        gz.append(le32(CRC32.checksum(data)))
        gz.append(le32(UInt32(truncatingIfNeeded: data.count)))
        return gz
    }

    /// Распаковать gzip, который записали мы (без дополнительных полей заголовка).
    public static func decompress(_ gz: Data) -> Data? {
        let b = [UInt8](gz)
        guard b.count >= 18, b[0] == 0x1F, b[1] == 0x8B, b[2] == 0x08 else { return nil }
        var start = 10
        let flags = b[3]
        if flags & 0x04 != 0, b.count > start + 2 { start += 2 + Int(b[start]) | Int(b[start + 1]) << 8 }
        if flags & 0x08 != 0 { while start < b.count, b[start] != 0 { start += 1 }; start += 1 }
        if flags & 0x10 != 0 { while start < b.count, b[start] != 0 { start += 1 }; start += 1 }
        if flags & 0x02 != 0 { start += 2 }
        let t = b.count - 8
        guard start <= t else { return nil }
        let size = Int(UInt32(b[t + 4]) | UInt32(b[t + 5]) << 8 | UInt32(b[t + 6]) << 16 | UInt32(b[t + 7]) << 24)
        let crc = UInt32(b[t]) | UInt32(b[t + 1]) << 8 | UInt32(b[t + 2]) << 16 | UInt32(b[t + 3]) << 24
        if size == 0 { return Data() }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { dst in
            b.withUnsafeBufferPointer { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.baseAddress! + start, t - start, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == size, CRC32.checksum(out) == crc else { return nil }
        return out
    }

    private static func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)])
    }
}

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            for byte in raw.bindMemory(to: UInt8.self) { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}

/// Строки журнала как словари (битые строки пропускаются).
public enum LogLines {
    public static func parse(_ data: Data) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] { out.append(o) }
        }
        return out
    }
}

private func num(_ v: Any?) -> Double? {
    switch v {
    case let d as Double: return d
    case let i as Int: return Double(i)
    case let n as NSNumber: return n.doubleValue
    default: return nil
    }
}

// MARK: - Сводка поездки

public struct TripSummary: Equatable, Sendable {
    public var start: String?
    public var end: String?
    public var durationMin: Int = 0
    public var distanceKm: Double = 0
    public var maxSpeed: Int = 0
    public var sootStart: Double?
    public var sootEnd: Double?
    public var sootMax: Double?
    public var activeRegen = false
    public var passiveMinutes: Int = 0
    public var kmSinceRegenStart: Double?
    public var kmSinceRegenEnd: Double?
    public var engineFaults: String?
    public var oilLevelMM: Int?
    public var oilVolumeL: Double?
    public var disconnects = 0
    public var polls = 0
    // Вкладка «Поездки» (22.11.2026): диапазоны температур и участок для сравнения поездок.
    public var oilStartC: Double?
    public var oilMinC: Double?
    public var oilMaxC: Double?
    public var coolantMinC: Double?
    public var coolantMaxC: Double?
    /// Участок для «Что копит сажу»: вся поездка или её часть до начала активной регенерации
    /// (прожиг сам сжигает сажу — с ним сравнение не о езде). Пробег, изменение сажи, минуты.
    public var accumKm: Double?
    public var accumSootG: Double?
    public var accumMin: Double?
    /// «Что копит сажу» (06.12.2026), на том же участке, что `accumSootG`: секунды работы двигателя, из них на месте
    /// (скорость 0) и с горячим выхлопом (первый датчик `0178` от `TripCompare.hotExhaustC`). nil — нет опроса.
    public var runSeconds: Double?
    public var idleSeconds: Double?
    public var hotExhaustSeconds: Double?
    /// Точная длительность (для средней скорости), секунды опроса от первого до последнего ответа.
    public var durationSeconds: Double = 0
    /// Сеанс с эмулятором адаптера на Mac (проверки дома) — не поездка машины.
    public var emulator = false

    public var hasDriving: Bool { polls > 0 }

    /// Версия полей поездки в `trip_summary`: сводку другой версии не берём, файл пересчитывается из журнала.
    /// 2 — 22.11.2026: диапазоны температур, участок для сравнения, признак эмулятора.
    /// 3 — 24.11.2026: температуры масла и ОЖ — только при работающем двигателе (до пуска блок отвечает «−40 °C»).
    /// 4 — 25.11.2026: −40 °C (A = 0) в первые секунды после пуска не считается температурой.
    /// 5 — 06.12.2026: время работы двигателя, холостого хода и горячего выхлопа («Что копит сажу»).
    public static let tripFieldsVersion = 5

    /// Средняя скорость: пробег ÷ всё время поездки вместе со стоянками (как бортовой компьютер).
    public var avgSpeedKmh: Double? {
        durationSeconds >= 60 ? distanceKm / (durationSeconds / 3600) : nil
    }

    public static func from(_ lines: [[String: Any]]) -> TripSummary {
        var acc = TripAccumulator()
        for j in lines { acc.add(j) }
        return acc.summary
    }

    /// Первая строка сжатого файла.
    public var jsonLine: [String: Any] {
        var o: [String: Any] = ["event": "trip_summary", "log_format": LogFormat.version, "polls": polls, "duration_min": durationMin,
                                "distance_km": distanceKm, "max_speed_kmh": maxSpeed, "active_regen": activeRegen,
                                "passive_regen_min": passiveMinutes, "disconnects": disconnects]
        if let start { o["start"] = start }
        if let end { o["end"] = end }
        if let sootStart { o["soot_start_g"] = (sootStart * 10).rounded() / 10 }
        if let sootEnd { o["soot_end_g"] = (sootEnd * 10).rounded() / 10 }
        if let sootMax { o["soot_max_g"] = (sootMax * 10).rounded() / 10 }
        if let kmSinceRegenStart { o["km_since_regen_start"] = kmSinceRegenStart.rounded() }
        if let kmSinceRegenEnd { o["km_since_regen_end"] = kmSinceRegenEnd.rounded() }
        if let engineFaults { o["engine_faults"] = engineFaults }
        if let oilLevelMM { o["oil_level_mm"] = oilLevelMM }
        if let oilVolumeL { o["oil_volume_l"] = oilVolumeL }
        func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        if let v = avgSpeedKmh { o["avg_speed_kmh"] = r1(v) }
        if let v = oilStartC { o["oil_start_c"] = r1(v) }
        if let v = oilMinC { o["oil_min_c"] = r1(v) }
        if let v = oilMaxC { o["oil_max_c"] = r1(v) }
        if let v = coolantMinC { o["coolant_min_c"] = r1(v) }
        if let v = coolantMaxC { o["coolant_max_c"] = r1(v) }
        if let v = accumKm { o["soot_accum_km"] = (v * 100).rounded() / 100 }
        if let v = accumSootG { o["soot_accum_g"] = (v * 1000).rounded() / 1000 }
        if let v = accumMin { o["soot_accum_min"] = r1(v) }
        if let v = runSeconds { o["run_s"] = v.rounded() }
        if let v = idleSeconds { o["idle_s"] = v.rounded() }
        if let v = hotExhaustSeconds { o["hot_exhaust_s"] = v.rounded() }
        o["duration_s"] = durationSeconds.rounded()
        o["trip_fields"] = Self.tripFieldsVersion
        if emulator { o["emulator"] = true }
        return o
    }

    /// Человекочитаемо (по-русски — владелец читает сводку сам).
    public var text: String {
        func g(_ v: Double?) -> String { v.map { String(format: "%.1f г", $0).replacingOccurrences(of: ".", with: ",") } ?? "—" }
        var l: [String] = []
        l.append("Начало: \(Self.clock(start) ?? "—") · конец: \(Self.clock(end) ?? "—")")
        l.append("Опрос: \(durationMin) мин · примерно \(String(format: "%.0f", distanceKm)) км · максимум \(maxSpeed) км/ч"
                 + (avgSpeedKmh.map { " · средняя \(String(format: "%.0f", $0)) км/ч" } ?? ""))
        func c(_ a: Double?, _ b: Double?) -> String? {
            guard let a, let b else { return nil }
            return "\(Int(a.rounded()))–\(Int(b.rounded())) °C"
        }
        if let o = c(oilMinC, oilMaxC) { l.append("Масло: \(o)" + (c(coolantMinC, coolantMaxC).map { " · ОЖ: \($0)" } ?? "")) }
        l.append("Сажа: \(g(sootStart)) → \(g(sootEnd)) · максимум \(g(sootMax))")
        l.append("Регенерация: " + (activeRegen ? "была активная" : "активной не было") + " · пассивная \(passiveMinutes) мин")
        if let a = kmSinceRegenStart, let b = kmSinceRegenEnd {
            l.append("Пробег с регенерации: \(Int(a.rounded())) → \(Int(b.rounded())) км")
        }
        if let lvl = oilLevelMM {
            l.append("Масло на стоянке: \(lvl) мм" + (oilVolumeL.map { String(format: " · %.1f л", $0).replacingOccurrences(of: ".", with: ",") } ?? ""))
        }
        l.append("Ошибки двигателя: " + ((engineFaults?.isEmpty ?? true) ? "нет" : engineFaults!))
        l.append("Обрывов связи: \(disconnects)")
        return l.joined(separator: "\n")
    }

    /// «2026-11-21T19:22:08.957+03:00» → «21.11 19:22».
    public static func clock(_ ts: String?) -> String? {
        guard let ts, ts.count >= 16 else { return nil }
        let c = Array(ts)
        return "\(String(c[8...9])).\(String(c[5...6])) \(String(c[11...15]))"
    }
}

// MARK: - Таблицы CSV (разделитель «;», десятичная запятая — открываются в Numbers и Excel с русской настройкой)

public enum LogCSV {
    public static let pollHeader = ["время", "скорость_кмч", "обороты", "регенерация", "заполнение_проц", "сажа_г",
                                    "выхлоп_макс_C", "перепад_DPF_кПа", "ОЖ_C", "масло_C", "АКПП_C", "пробег_с_регенерации_км"]

    /// Строка на круг опроса: круг начинается с запроса `018B`.
    public static func pollRows(_ lines: [[String: Any]]) -> [[String]] {
        var rows: [[String]] = []
        var row: [String: String] = [:]
        var lastKm: String?
        func flush() {
            guard row["время"] != nil else { return }
            row["пробег_с_регенерации_км"] = lastKm
            rows.append(pollHeader.map { row[$0] ?? "" })
            row = [:]
        }
        for j in lines {
            let e = j["event"] as? String
            if e == "km_since_regen", let k = num(j["km"]) { lastKm = dec(k, 2) }
            guard e == "poll", let cmd = j["cmd"] as? String else { continue }
            if cmd == "018B" { flush(); row["время"] = time(j["ts"]) }
            if row["время"] == nil { row["время"] = time(j["ts"]) }
            if let r = j["regen_read"] as? String { row["регенерация"] = r }
            if let v = num(j["trigger_pct"]) { row["заполнение_проц"] = dec(v, 1) }
            if let v = num(j["soot_g"]) { row["сажа_г"] = dec(v, 2) }
            if let v = num(j["egt_max_c"]) { row["выхлоп_макс_C"] = dec(v, 1) }
            if let v = num(j["dpf_dp_kpa"]) { row["перепад_DPF_кПа"] = dec(v, 2) }
            if let v = num(j["speed_kmh"]) { row["скорость_кмч"] = dec(v, 0) }
            if let v = num(j["rpm"]) { row["обороты"] = dec(v, 0) }
            if let v = num(j["coolant_c"]) { row["ОЖ_C"] = dec(v, 0) }
            if let v = num(j["oil_c"]) { row["масло_C"] = dec(v, 0) }
            if let v = num(j["atf_c"]) { row["АКПП_C"] = dec(v, 0) }
        }
        flush()
        return rows
    }

    public static let healthHeader = ["время", "группа", "скорость_кмч", "обороты",
        "масло_мм", "масло_л", "масло_верный_замер", "до_ТО_км", "одометр_км", "ГБЦ_C", "топливо_C", "сеть_В",
        "лопатки_задано", "лопатки_факт", "наддув_задано_кПа", "наддув_факт_кПа", "ДМРВ_гс", "воздух_после_ИК_C",
        "турбина2_заслонка_задано", "турбина2_заслонка_факт", "дроссель_задано", "дроссель_факт",
        "EGR_задано", "EGR_факт", "байпас_команда", "газы_EGR_C",
        "форсунка1_мг", "форсунка2_мг", "форсунка3_мг", "форсунка4_мг", "форсунка5_мг", "форсунка6_мг",
        "рампа_задано_МПа", "рампа_факт_МПа", "перегревы_АКПП", "перегревы_масла", "перегревы_ОЖ",
        "режим_высоты", "высота_перед", "высота_зад",
        "опора_ПП_ед", "опора_ЛП_ед", "опора_ПЗ_ед", "опора_ЛЗ_ед", "шина1_бар", "шина2_бар", "шина3_бар", "шина4_бар"]

    /// Строка на чтение группы «Состояния», значения пересчитаны из сырых байтов (`HealthDecoder`).
    public static func healthRows(_ lines: [[String: Any]]) -> [[String]] {
        var rows: [[String]] = []
        var speed: Double?, rpm: Double?
        // «Верный замер» масла пишется в журнал сразу после чтения группы — собираем заранее.
        let settled = lines.compactMap { ($0["event"] as? String) == "oil_level_settled" ? num($0["mono"]) : nil }
        for j in lines {
            let e = j["event"] as? String
            if e == "poll" {
                if let v = num(j["speed_kmh"]) { speed = v }
                if let v = num(j["rpm"]) { rpm = v }
            }
            guard e == "health_group", let group = j["group"] as? String else { continue }
            var s = HealthSnapshot()
            for (k, v) in j where k.count >= 4 && (k.hasPrefix("22") || k.hasPrefix("01")) {
                guard let hex = v as? String, let bytes = hexBytes(hex) else { continue }
                HealthDecoder.apply(k, data: bytes, to: &s)
            }
            var r: [String: String] = ["время": time(j["ts"]), "группа": group,
                                       "скорость_кмч": speed.map { dec($0, 0) } ?? "", "обороты": rpm.map { dec($0, 0) } ?? ""]
            r["масло_мм"] = s.oilLevelMM.map(String.init)
            r["масло_л"] = s.oilVolumeL.map { dec($0, 1) }
            if group == "oil", let m = num(j["mono"]), settled.contains(where: { $0 >= m && $0 - m < 5 }) { r["масло_верный_замер"] = "да" }
            r["до_ТО_км"] = s.serviceKm.map(String.init)
            r["одометр_км"] = s.odometerKm.map(String.init)
            r["ГБЦ_C"] = s.headC.map { dec($0, 0) }
            r["топливо_C"] = s.fuelC.map { dec($0, 0) }
            r["сеть_В"] = s.ecuVolts.map { dec($0, 2) }
            r["лопатки_задано"] = s.vaneDesired.map { dec($0, 1) }
            r["лопатки_факт"] = s.vaneActual.map { dec($0, 1) }
            r["наддув_задано_кПа"] = s.boostDesiredKPa.map { dec($0, 1) }
            r["наддув_факт_кПа"] = s.boostActualKPa.map { dec($0, 1) }
            r["ДМРВ_гс"] = s.mafGs.map { dec($0, 1) }
            r["воздух_после_ИК_C"] = s.chargeAirC.map { dec($0, 0) }
            r["турбина2_заслонка_задано"] = s.shutoffDesired.map { dec($0, 1) }
            r["турбина2_заслонка_факт"] = s.shutoffActual.map { dec($0, 1) }
            r["дроссель_задано"] = s.throttleDesired.map { dec($0, 1) }
            r["дроссель_факт"] = s.throttleActual.map { dec($0, 1) }
            r["EGR_задано"] = s.egrDesired.map { dec($0, 1) }
            r["EGR_факт"] = s.egrActual.map { dec($0, 1) }
            r["байпас_команда"] = s.bypassCommand.map { dec($0, 0) }
            r["газы_EGR_C"] = s.egrGasC.map { dec($0, 0) }
            for (i, t) in (s.injectorTrimsMg ?? []).enumerated() where i < 6 { r["форсунка\(i + 1)_мг"] = dec(t, 2) }
            r["рампа_задано_МПа"] = s.railDesiredMPa.map { dec($0, 2) }
            r["рампа_факт_МПа"] = s.railActualMPa.map { dec($0, 2) }
            r["перегревы_АКПП"] = s.overheatsATF.map(String.init)
            r["перегревы_масла"] = s.overheatsOil.map(String.init)
            r["перегревы_ОЖ"] = s.overheatsCoolant.map(String.init)
            r["режим_высоты"] = s.rideMode.map(String.init)
            r["высота_перед"] = s.heightFront.map(String.init)
            r["высота_зад"] = s.heightRear.map(String.init)
            let springs = ["опора_ЛП_ед", "опора_ПП_ед", "опора_ЛЗ_ед", "опора_ПЗ_ед"]   // порядок `springsRaw`: лев./прав.
            for (i, v) in (s.springsRaw ?? []).enumerated() where i < 4 && v.isFinite { r[springs[i]] = String(Int(v)) }
            for (i, b) in (s.tyresBar ?? []).enumerated() where i < 4 && b.isFinite { r["шина\(i + 1)_бар"] = dec(b, 2) }
            rows.append(healthHeader.map { r[$0] ?? "" })
        }
        return rows
    }

    public static func render(header: [String], rows: [[String]], includeHeader: Bool = true) -> String {
        var out = includeHeader ? header.joined(separator: ";") + "\n" : ""
        for r in rows { out += r.joined(separator: ";") + "\n" }
        return out
    }

    static func hexBytes(_ s: String) -> [UInt8]? {
        guard s.count % 2 == 0, !s.isEmpty else { return nil }
        var out: [UInt8] = []
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    /// «2026-11-21T19:22:08.957+03:00» → «2026-11-21 19:22:08».
    static func time(_ v: Any?) -> String {
        guard let s = v as? String, s.count >= 19 else { return "" }
        return String(s.prefix(19)).replacingOccurrences(of: "T", with: " ")
    }

    static func dec(_ v: Double, _ digits: Int) -> String {
        String(format: "%.\(digits)f", v).replacingOccurrences(of: ".", with: ",")
    }
}
