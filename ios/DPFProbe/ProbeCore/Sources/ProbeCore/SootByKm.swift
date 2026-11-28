import Foundation

// MARK: - Сажа с регенерации по пробегу (решение владельца 28.11.2026)

/// Точки «пробег от регенерации — масса сажи» для всплывающего окошка у мини-графика сажи.
/// Приложение копит их само (раз в 30 с вместе с чтением счётчика ЭБУ `0434`) и хранит на телефоне,
/// поэтому окошко открывается сразу. Один раз после обновления начало текущего цикла подтягивается из журнала (`Builder`).
/// Цикл — от регенерации до регенерации: новый начинается, когда счётчик падает (ЭБУ обнулил его после прожига).
/// Во время активной регенерации ЭБУ сбрасывает счётчик постепенно (27.11: 801 → 317 → 0) — эти чтения не точки.
public enum SootByKm {
    public struct Point: Codable, Sendable, Equatable, Identifiable {
        public var date: Date
        /// Пробег от последней регенерации (счётчик ЭБУ), км.
        public var km: Double
        public var grams: Double
        public var id: Date { date }
        public init(date: Date, km: Double, grams: Double) { self.date = date; self.km = km; self.grams = grams }
    }

    /// Сажа старше этого не сопоставляется с пробегом.
    public static let maxSootAgeSeconds: TimeInterval = 90
    /// Падение счётчика больше этого — начало нового цикла (в одном цикле счётчик только растёт).
    public static let resetDropKm = 1.0

    /// Добавить точку текущего цикла. Счётчик упал — регенерация прошла, цикл начинается заново.
    /// Возвращает false, если точка ничего не добавила (повтор).
    @discardableResult
    public static func append(_ points: inout [Point], km: Double, grams: Double, at date: Date) -> Bool {
        if let last = points.last, km < last.km - resetDropKm { points.removeAll() }
        if let last = points.last, last.km == km, last.grams == grams { return false }
        points.append(Point(date: date, km: km, grams: grams))
        return true
    }

    /// Начало цикла из журнала + накопленные приложением точки: журнал — только то, что раньше первой точки
    /// и относится к тому же циклу (счётчик не больше первой точки).
    public static func merge(backfill: [Point], stored: [Point]) -> [Point] {
        guard let first = stored.first else { return backfill }
        guard let lastOld = backfill.last, lastOld.km <= first.km + resetDropKm else { return stored }
        return backfill.filter { $0.date < first.date } + stored
    }

    // MARK: Начало цикла из журнала (один раз после обновления)

    /// Строки журнала, нужные разбору: отбор до разбора JSON (журнал поездки — десятки тысяч строк).
    /// `gatt_profile` и `adapter` — чтобы узнать сеанс с эмулятором на Mac (его не учитываем).
    public static let markers: [Data] = ["km_since_regen", "\"soot_g\"", "regen_confirmed", "gatt_profile", "\"adapter\""]
        .map { Data($0.utf8) }

    public static func relevantLines(_ data: Data) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard markers.contains(where: { line.range(of: $0) != nil }),
                  let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            out.append(o)
        }
        return out
    }

    /// Разбор журналов по порядку времени: каждый файл — `addTrip(_:)`. Итог — точки последнего цикла.
    /// Пробег — событие `km_since_regen`, сажа — последний `soot_g` не старше 90 с.
    public struct Builder: Sendable {
        public private(set) var points: [Point] = []
        private var state: String?
        private var soot: (date: Date, grams: Double)?
        public init() {}

        /// Один файл журнала. Сеанс с эмулятором пропускается целиком.
        public mutating func addTrip(_ lines: [[String: Any]]) {
            var acc = TripAccumulator()
            for j in lines { acc.add(j) }
            soot = nil
            state = nil
            guard !acc.summary.emulator else { return }
            for j in lines { add(j) }
        }

        private mutating func add(_ j: [String: Any]) {
            if let s = j["regen_confirmed"] as? String, s != "unknown" { state = s }
            if let g = number(j["soot_g"]), let d = TripRecord.date(j["ts"] as? String) { soot = (d, g) }
            guard (j["event"] as? String) == "km_since_regen", let km = number(j["km"]),
                  state != "active", let d = TripRecord.date(j["ts"] as? String) else { return }
            // Сброс счётчика без свежей сажи — всё равно новый цикл.
            if let last = points.last, km < last.km - SootByKm.resetDropKm { points.removeAll() }
            guard let s = soot, d.timeIntervalSince(s.date) <= SootByKm.maxSootAgeSeconds,
                  d >= s.date.addingTimeInterval(-5) else { return }
            SootByKm.append(&points, km: km, grams: s.grams, at: d)
        }
    }

    private static func number(_ v: Any?) -> Double? {
        switch v {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        default: return nil
        }
    }
}
