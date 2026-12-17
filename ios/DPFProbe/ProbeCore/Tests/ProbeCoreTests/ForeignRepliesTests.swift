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

final class OwnLateRepliesTests: XCTestCase {
    func testLateReplyAfterAbortIsOwn() {
        var o = OwnLateReplies()
        o.expect(at: 10)
        XCTAssertTrue(o.claim(at: 10.05))   // 17.12.2026: ответ через 5–50 мс после обрыва
        XCTAssertFalse(o.claim(at: 10.1))   // второй ответ на ту же команду — уже не свой
    }

    func testOwnReplyExpires() {
        var o = OwnLateReplies()
        o.expect(at: 10)
        XCTAssertFalse(o.claim(at: 14))     // через 3+ с — не свой
        XCTAssertEqual(o.pending, 0)
    }

    func testVINLoopNoLongerLooksLikeCarScanner() {
        // Журнал тестировщика 17.12.2026: раз в ~0,9 с обрыв своей команды и опоздавший ответ на неё.
        // Раньше 10 таких ответов за 30 с — «работает Car Scanner»; теперь все свои, детектор молчит.
        var o = OwnLateReplies()
        var d = ForeignReplyDetector()
        var fired = false
        for i in 0..<40 {
            let t = 100 + Double(i) * 0.9
            o.expect(at: t)
            if !o.claim(at: t + 0.05), d.note(at: t + 0.05) { fired = true }
        }
        XCTAssertFalse(fired)
    }

    func testCarScannerFloodStillDetected() {
        // Car Scanner: 5–8 чужих ответов в секунду; наши команды при этом обрываются по тайм-ауту раз в 4 с.
        var o = OwnLateReplies()
        var d = ForeignReplyDetector()
        var fired = false
        for i in 0..<60 {
            let t = 200 + Double(i) * 0.15
            if i % 27 == 0 { o.expect(at: t) }
            if !o.claim(at: t), d.note(at: t) { fired = true }
        }
        XCTAssertTrue(fired)
    }
}
