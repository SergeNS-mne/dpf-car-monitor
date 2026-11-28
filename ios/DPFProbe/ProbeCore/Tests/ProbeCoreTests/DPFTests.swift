import XCTest
@testable import ProbeCore

final class RegenReportTests: XCTestCase {
    /// Реальный ответ ЭБУ на 018B, снятый Codex 13.11.2026 (`7E8 … 41 8B 73 00 61 02 73 01 AD`).
    func testRealCarResponse() {
        let r = RegenReport(data: [0x73, 0x00, 0x61, 0x02, 0x73, 0x01, 0xAD])!
        XCTAssertEqual(r.state, .inactive)
        XCTAssertEqual(r.state.code, 0)
        XCTAssertEqual(r.triggerPercent!, 38.039, accuracy: 0.01)
        XCTAssertEqual(r.averageIntervalMin, 627)
        XCTAssertEqual(r.averageDistanceKm, 429)
    }

    /// Реальный ответ машины 17.11.2026 в DPF Monitor (ATS0, ATH0): двухкадровый, с заполнителем в конце.
    /// Ошибка разбора заполнителя давала 11 байт вместо 7 — регенерация и проценты не показывались.
    func testRealMultiFrameFromApp_2026_11_17() {
        let reply = ELMParser.parse(raw: "009\r0:418B73006B03\r1:45026C00000000\r\r", command: "018B")
        XCTAssertEqual(reply.status, .ok)
        let data = OBD.positiveData(lines: reply.lines, request: [0x01, 0x8B])
        XCTAssertEqual(data, [0x73, 0x00, 0x6B, 0x03, 0x45, 0x02, 0x6C])
        let r = RegenReport(data: data!)!
        XCTAssertEqual(r.state, .inactive)
        XCTAssertEqual(r.triggerPercent!, 41.96, accuracy: 0.01)
        XCTAssertEqual(r.averageIntervalMin, 837)
        XCTAssertEqual(r.averageDistanceKm, 620)
    }

    func testRealSootFromApp_2026_11_17() {
        let reply = ELMParser.parse(raw: "62061F1780\r\r", command: "22061F")
        let data = OBD.positiveData(lines: reply.lines, request: [0x22, 0x06, 0x1F])!
        XCTAssertEqual(SootReading(raw: data).u16, 6016)
    }

    /// Сверка с Car Scanner 17.11.2026: график «[ECM] DPF Soot» ≈ 9,18 г в 14:28, у нас в 14:29 сырые 6016.
    func testGramsMatchCarScanner_2026_11_17() {
        XCTAssertEqual(SootReading(raw: [0x17, 0x80]).grams!, 9.18, accuracy: 0.005)
        XCTAssertEqual(SootReading(raw: [0x17, 0x86]).grams!, 9.189, accuracy: 0.005)
        XCTAssertEqual(SootReading(raw: [0x00, 0x00]).grams!, 0)
        XCTAssertNil(SootReading(raw: [0x17]).grams)
        XCTAssertNil(SootReading(raw: [0x17, 0x80, 0x00]).grams)   // неожиданная длина — без граммов
        XCTAssertEqual(SootReading(raw: [0xFF, 0xFF]).grams!, 99.998, accuracy: 0.001)
        XCTAssertTrue(SootReading.gramsFormulaVerified)    // подтверждено владельцем 18.11.2026
    }

    func testPassiveAndActive() {
        XCTAssertEqual(RegenReport(data: [0x73, 0x01, 0, 0, 0, 0, 0])!.state, .passive)
        XCTAssertEqual(RegenReport(data: [0x73, 0x03, 0, 0, 0, 0, 0])!.state, .active)
    }

    func testUnsupportedFlags() {
        // Статус не поддерживается — состояние неизвестно, проценты не показываются.
        let r = RegenReport(data: [0x00, 0x03, 0x61, 0, 0, 0, 0])!
        XCTAssertEqual(r.state, .unknown)
        XCTAssertNil(r.triggerPercent)
        // Идёт регенерация, но тип не поддерживается — неизвестно, а не «активная».
        XCTAssertEqual(RegenReport(data: [0x01, 0x03, 0, 0, 0, 0, 0])!.state, .unknown)
    }

    func testWrongLength() {
        XCTAssertNil(RegenReport(data: [0x73, 0x00]))
    }

    func testEndToEndFromELMLines() {
        let data = OBD.positiveData(lines: ["418B730061027301AD"], request: [0x01, 0x8B])!
        XCTAssertEqual(RegenReport(data: data)?.averageDistanceKm, 429)
    }
}

final class SootReadingTests: XCTestCase {
    func testRawUntilFormulaKnown() {
        let data = OBD.positiveData(lines: ["62061F00F7"], request: [0x22, 0x06, 0x1F])!
        let s = SootReading(raw: data)
        XCTAssertEqual(s.hex, "00F7")
        XCTAssertEqual(s.u16, 247)
        XCTAssertEqual(s.grams!, 0.3769, accuracy: 0.0001)   // 247 / 655.36
    }
}

final class RegenStateMachineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func feed(_ fsm: inout RegenStateMachine, _ states: [RegenState], step: TimeInterval = 3) -> [RegenEvent] {
        var out: [RegenEvent] = []
        for (i, s) in states.enumerated() {
            if let e = fsm.observe(s, at: t0.addingTimeInterval(Double(i) * step)) { out.append(e) }
        }
        return out
    }

    func testNormalCycle_0_1_2_2_0() {
        var f = RegenStateMachine(confirmCount: 2)
        let ev = feed(&f, [.inactive, .inactive, .passive, .passive, .active, .active, .active, .inactive, .inactive])
        XCTAssertEqual(ev, [.activeStarted, .activeEnded])
        XCTAssertEqual(f.state, .inactive)
    }

    func testSingleNoisyActiveIgnored() {
        var f = RegenStateMachine(confirmCount: 2)
        let ev = feed(&f, [.inactive, .inactive, .active, .inactive, .inactive])
        XCTAssertEqual(ev, [])
        XCTAssertEqual(f.state, .inactive)
    }

    func testStartupDuringActiveIsDiscovered() {
        var f = RegenStateMachine(confirmCount: 2)
        XCTAssertEqual(feed(&f, [.active, .active]), [.activeDiscovered])
    }

    func testDisconnectDuringActiveNoFalseEnd() {
        var f = RegenStateMachine(confirmCount: 2)
        _ = feed(&f, [.inactive, .inactive, .active, .active])
        f.linkLost(at: t0.addingTimeInterval(20))
        XCTAssertEqual(f.state, .unknown)
        XCTAssertTrue(f.wasActiveBeforeLoss)
        // Короткий обрыв, снова 2 — продолжение, без повторного объявления.
        XCTAssertNil(f.observe(.active, at: t0.addingTimeInterval(60)))
        XCTAssertNil(f.observe(.active, at: t0.addingTimeInterval(63)))
        XCTAssertEqual(f.state, .active)
        // Затем нормальное завершение.
        XCTAssertNil(f.observe(.inactive, at: t0.addingTimeInterval(66)))
        XCTAssertEqual(f.observe(.inactive, at: t0.addingTimeInterval(69)), .activeEnded)
    }

    func testLongGapActiveIsDiscoveredAgain() {
        var f = RegenStateMachine(confirmCount: 2, shortGap: 300)
        _ = feed(&f, [.active, .active])
        f.linkLost(at: t0.addingTimeInterval(10))
        XCTAssertNil(f.observe(.active, at: t0.addingTimeInterval(1000)))
        XCTAssertEqual(f.observe(.active, at: t0.addingTimeInterval(1003)), .activeDiscovered)
    }

    func testEndedWhileDisconnected() {
        var f = RegenStateMachine(confirmCount: 2)
        _ = feed(&f, [.inactive, .inactive, .active, .active])
        f.linkLost(at: t0.addingTimeInterval(20))
        XCTAssertNil(f.observe(.inactive, at: t0.addingTimeInterval(200)))
        XCTAssertEqual(f.observe(.inactive, at: t0.addingTimeInterval(203)), .activeEnded)
    }

    func testUnknownReadingsDoNotChangeState() {
        var f = RegenStateMachine(confirmCount: 2)
        _ = feed(&f, [.inactive, .inactive])
        XCTAssertNil(f.observe(.unknown, at: t0.addingTimeInterval(10)))
        XCTAssertEqual(f.state, .inactive)
    }
}

final class DistanceSinceRegenTests: XCTestCase {
    /// Ответы машины 21.11.2026 (проба кодов).
    func testRealCarValues() {
        XCTAssertEqual(DistanceSinceRegen.km([0x00, 0x03, 0x3C, 0xFC])!, 323.83, accuracy: 0.01)
        XCTAssertEqual(DistanceSinceRegen.km([0x00, 0x03, 0x4A, 0x02])!, 328.92, accuracy: 0.01)
    }

    func testRejectsWrongLengthAndImplausible() {
        XCTAssertNil(DistanceSinceRegen.km([0x03, 0x3C, 0xFC]))
        XCTAssertNil(DistanceSinceRegen.km([0xFF, 0xFF, 0xFF, 0xFF]))
        XCTAssertEqual(DistanceSinceRegen.km([0, 0, 0, 0]), 0)
    }

    func testParsesFromRawReply() {
        let d = OBD.positiveData(lines: ["62043400034A02"], request: [0x22, 0x04, 0x34])
        XCTAssertEqual(d, [0x00, 0x03, 0x4A, 0x02])
    }
}
