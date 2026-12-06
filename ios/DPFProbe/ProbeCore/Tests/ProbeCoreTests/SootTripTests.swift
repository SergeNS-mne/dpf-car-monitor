import XCTest
@testable import ProbeCore

/// Мини-график сажи за последнюю поездку из журналов (06.12.2026: после установки сборки 14 график был пуст).
final class SootTripTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func p(_ s: Double, _ g: Double) -> SootTrip.Point { .init(date: t0.addingTimeInterval(s), grams: g) }

    func testPointsFromJournalLines() throws {
        let log = """
        {"app":"background","event":"log_started","ts":"2026-12-06T13:55:48.850+03:00"}
        {"cmd":"22061F","event":"poll","soot_g":7.7789306640625,"soot_u16":5098,"ts":"2026-12-06T13:55:50.034+03:00"}
        {"cmd":"010C","event":"poll","rpm":1425.5,"ts":"2026-12-06T13:55:50.500+03:00"}
        {"cmd":"22061F","event":"poll","soot_g":7.79,"ts":"2026-12-06T13:55:52.100+03:00"}
        """
        let pts = SootTrip.points(lines: SootByKm.relevantLines(Data(log.utf8)))
        XCTAssertEqual(pts.count, 2)
        XCTAssertEqual(pts[0].grams, 7.7789306640625, accuracy: 1e-9)
        XCTAssertLessThan(pts[0].date, pts[1].date)
    }

    func testEmulatorSessionIgnored() {
        let log = """
        {"adapter":"\(RegenHistoryPolicy.emulatorAdapterName)","event":"ble_connected","mono":1,"ts":"2026-12-06T13:55:48.850+03:00"}
        {"cmd":"22061F","event":"poll","mono":2,"soot_g":12.5,"ts":"2026-12-06T13:55:50.034+03:00"}
        """
        XCTAssertEqual(SootTrip.points(lines: SootByKm.relevantLines(Data(log.utf8))), [])
    }

    /// Новый запуск без связи (пустой файл) пропускается; файлы через короткую остановку склеиваются, через долгую — нет.
    func testLastTrip() {
        let older = [p(0, 7.0), p(600, 7.2)]
        let prev = [p(900, 7.3), p(1500, 7.5)]          // 5 мин после older — та же поездка
        let latest = [p(5_000, 7.6), p(5_600, 7.9)]     // через ~58 мин — новая поездка
        XCTAssertEqual(SootTrip.lastTrip(newestFirst: [[], latest, prev, older]), latest)
        XCTAssertEqual(SootTrip.lastTrip(newestFirst: [[], prev, older]), older + prev)
        XCTAssertEqual(SootTrip.lastTrip(newestFirst: [[p(0, 1), p(60, 1.1), p(3_000, 2), p(3_060, 2.1)]]),
                       [p(3_000, 2), p(3_060, 2.1)])
        XCTAssertEqual(SootTrip.lastTrip(newestFirst: [[], []]), [])
    }

    func testThin() {
        let raw = (0..<30).map { p(Double($0) * 3, Double($0)) }   // раз в 3 с
        let t = SootTrip.thin(raw, step: 10, maxPoints: 1_500)
        XCTAssertEqual(t.last, raw.last)
        XCTAssertTrue(t.count < raw.count)
        let many = (0..<4_000).map { p(Double($0) * 20, 1) }
        let m = SootTrip.thin(many, step: 10, maxPoints: 1_500)
        XCTAssertLessThanOrEqual(m.count, 1_500)
        XCTAssertEqual(m.first, many.first)
        XCTAssertEqual(m.last, many.last)
    }
}
