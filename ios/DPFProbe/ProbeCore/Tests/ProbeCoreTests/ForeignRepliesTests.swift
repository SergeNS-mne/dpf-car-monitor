import XCTest
@testable import ProbeCore

final class ForeignRepliesTests: XCTestCase {
    func testNormalTrickleDoesNotTrigger() {
        // Обычная работа: до 4 опоздавших ответов за 30 с.
        var d = ForeignReplyDetector()
        for i in 0..<40 { XCTAssertFalse(d.note(at: Double(i) * 8)) }
    }

    func testFloodTriggersOnce() {
        // Car Scanner: 5–8 чужих ответов в секунду.
        var d = ForeignReplyDetector()
        var fired = 0
        for i in 0..<30 { if d.note(at: 100 + Double(i) * 0.15) { fired += 1 } }
        XCTAssertEqual(fired, 3)   // 30 ответов, порог 10 — окно очищается после срабатывания
        XCTAssertEqual(d.count, 0)
    }

    func testThirteenInThirtySecondsTriggers() {
        // 09.12.2026 13:31 у тестировщика — 13 чужих ответов за 30 с.
        var d = ForeignReplyDetector()
        let hits = (0..<13).map { d.note(at: Double($0) * 2) }
        XCTAssertTrue(hits.contains(true))
    }

    func testOldRepliesLeaveWindow() {
        var d = ForeignReplyDetector()
        for i in 0..<9 { _ = d.note(at: Double(i)) }
        XCTAssertFalse(d.note(at: 100))   // прошлые девять вышли из окна
        XCTAssertEqual(d.count, 1)
    }
}
