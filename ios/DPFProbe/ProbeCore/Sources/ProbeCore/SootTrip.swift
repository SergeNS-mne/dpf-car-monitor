import Foundation

/// Мини-график сажи за последнюю поездку — восстановление из журналов на телефоне.
///
/// С 06.12.2026 (сборка 14) график хранится в файле и остаётся на экране после остановки и без мониторинга
/// (решение владельца). Раньше он жил только в памяти: после обновления приложения файла ещё нет, а журналы поездок
/// на телефоне есть (`soot_g` в опросе `22061F`), поэтому один раз график берётся из них.
public enum SootTrip {
    public struct Point: Equatable, Sendable {
        public let date: Date
        public let grams: Double
        public init(date: Date, grams: Double) { self.date = date; self.grams = grams }
    }

    /// Перерыв дольше этого — новая поездка (как в списке поездок и у мини-графика).
    public static let tripGapSeconds: TimeInterval = TripAccumulator.parkedGapSeconds

    /// Точки сажи одного файла журнала, по времени. Сеанс с эмулятором на Mac — пусто: это не машина.
    /// `lines` — строки, отобранные `SootByKm.relevantLines` (в них есть и признаки эмулятора).
    public static func points(lines: [[String: Any]]) -> [Point] {
        var acc = TripAccumulator()
        for j in lines { acc.add(j) }
        guard !acc.summary.emulator else { return [] }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [Point] = []
        for j in lines {
            guard let g = number(j["soot_g"]), g.isFinite, g >= 0, let ts = j["ts"] as? String,
                  let d = f.date(from: ts) ?? TripRecord.date(ts) else { continue }
            out.append(Point(date: d, grams: g))
        }
        return out.sorted { $0.date < $1.date }
    }

    /// Последняя поездка. `files` — точки файлов журнала от новых к старым; файлы без сажи (текущий запуск без связи)
    /// пропускаются; соседние файлы склеиваются, если перерыв между ними не дольше `tripGapSeconds` (короткая остановка).
    public static func lastTrip(newestFirst files: [[Point]]) -> [Point] {
        var out: [Point] = []
        for f in files where !f.isEmpty {
            if out.isEmpty { out = f; continue }
            guard let first = out.first, let last = f.last,
                  first.date.timeIntervalSince(last.date) <= tripGapSeconds else { break }
            out = f + out
        }
        // Внутри файла тоже может быть стоянка дольше 10 мин — берём только то, что после неё.
        if let i = out.indices.dropFirst().last(where: { out[$0].date.timeIntervalSince(out[$0 - 1].date) > tripGapSeconds }) {
            out = Array(out[i...])
        }
        return out
    }

    /// Как копит мини-график: точка не чаще `step` (последняя — всегда), не больше `maxPoints` (прореживание через точку).
    public static func thin(_ p: [Point], step: TimeInterval, maxPoints: Int) -> [Point] {
        var out: [Point] = []
        for x in p {
            if out.count >= 2, x.date.timeIntervalSince(out[out.count - 2].date) < step {
                out[out.count - 1] = x
            } else {
                out.append(x)
            }
        }
        while out.count > maxPoints, let last = out.last {
            out = out.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
            if out.last != last { out.append(last) }
        }
        return out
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
