import XCTest
@testable import ProbeCore

final class EngineStopTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    /// Поездка 20.11.2026 (`probe-20261120-104154.jsonl`): холостые ~660 об/мин, с 12:41:14 ЭБУ отвечает
    /// `410C0000` раз в ~1,2 с, скорость 0; последний ответ 12:41:36, адаптер пропал в 12:41:41.
    func testRealTripEngineOffThenAdapterLost() {
        var d = EngineStopDetector()
        var t = 0.0
        for rpm in [904.0, 682.5, 655.0, 657.5, 659.0] { d.noteRPM(rpm, at: at(t)); d.noteSpeed(0); t += 1.2 }
        XCTAssertFalse(d.engineStoppedBeforeLoss(at: at(t)), "двигатель работает")
        for _ in 0..<19 { d.noteRPM(0, at: at(t)); d.noteSpeed(0); t += 1.2 }
        XCTAssertTrue(d.engineStoppedBeforeLoss(at: at(t + 5)))
        XCTAssertEqual(d.secondsSinceStopped(at: at(t + 5))!, 6.2, accuracy: 0.01)
    }

    /// Связь пропала на ходу — это сбой, не «заглушили»: плашку не убираем.
    func testLossWhileDriving() {
        var d = EngineStopDetector()
        for i in 0..<10 { d.noteRPM(1850, at: at(Double(i))); d.noteSpeed(84) }
        XCTAssertFalse(d.engineStoppedBeforeLoss(at: at(11)))
    }

    /// «Старт-стоп» на светофоре: обороты 0, потом двигатель сам завёлся — счёт сброшен.
    func testStartStopAtTrafficLight() {
        var d = EngineStopDetector()
        for i in 0..<8 { d.noteRPM(0, at: at(Double(i))); d.noteSpeed(0) }
        d.noteRPM(950, at: at(9))
        d.noteSpeed(12)
        XCTAssertFalse(d.engineStoppedBeforeLoss(at: at(20)))
    }

    /// Один-два случайных нуля — мало.
    func testSingleZeroIsNotEnough() {
        var d = EngineStopDetector()
        d.noteRPM(700, at: at(0))
        d.noteRPM(0, at: at(1))
        d.noteRPM(0, at: at(2))
        XCTAssertFalse(d.engineStoppedBeforeLoss(at: at(3)))
        d.noteRPM(0, at: at(3))
        XCTAssertTrue(d.engineStoppedBeforeLoss(at: at(4)))
    }

    /// Обороты 0, но машина катится (скорость > 0) — не «заглушили на стоянке».
    func testRollingWithZeroRPM() {
        var d = EngineStopDetector()
        for i in 0..<5 { d.noteRPM(0, at: at(Double(i))) }
        d.noteSpeed(15)
        XCTAssertFalse(d.engineStoppedBeforeLoss(at: at(6)))
    }

    /// Адаптер засыпает не сразу: ЭБУ молчит минуты, потом адаптер пропал. До 10 мин — «заглушили», дальше — нет.
    func testAgeLimit() {
        var d = EngineStopDetector()
        for i in 0..<3 { d.noteRPM(0, at: at(Double(i))); d.noteSpeed(0) }
        XCTAssertTrue(d.engineStoppedBeforeLoss(at: at(2 + 300)))
        XCTAssertFalse(d.engineStoppedBeforeLoss(at: at(2 + 601)))
    }

    /// Адаптер не засыпает: двигатель заглушили, блоки замолчали (NO DATA), а адаптер на связи — зажигание выключено.
    func testIgnitionOffWhileAdapterStaysConnected() {
        var d = EngineStopDetector()
        for i in 0..<3 { d.noteRPM(0, at: at(Double(i))); d.noteSpeed(0); d.noteECUReply(answered: true) }
        XCTAssertTrue(d.engineStopped)
        XCTAssertFalse(d.ignitionOff, "блоки ещё отвечают — зажигание включено или «старт-стоп»")
        for _ in 0..<5 { d.noteECUReply(answered: false) }
        XCTAssertFalse(d.ignitionOff)
        d.noteECUReply(answered: false)
        XCTAssertTrue(d.ignitionOff)
    }

    /// Двигатель работает, блок не ответил (сбой) — это не «зажигание выключено».
    func testSilenceWhileRunningIsNotIgnitionOff() {
        var d = EngineStopDetector()
        d.noteRPM(820, at: at(0)); d.noteSpeed(0)
        for _ in 0..<20 { d.noteECUReply(answered: false) }
        XCTAssertFalse(d.ignitionOff)
        XCTAssertEqual(d.silentReplies, 0)
    }

    /// Чужая машина не отвечает на заводские запросы (сажа, АКПП), а стандартные отвечают — счёт не набирается.
    func testFactoryRequestsUnansweredOnOtherCar() {
        var d = EngineStopDetector()
        for i in 0..<5 { d.noteRPM(0, at: at(Double(i))); d.noteSpeed(0) }
        for _ in 0..<30 {
            d.noteECUReply(answered: true)    // 018B
            d.noteECUReply(answered: false)   // 22061F — NO DATA
            d.noteECUReply(answered: true)    // 0178, 017A, 010C …
            d.noteECUReply(answered: false)   // 221E69 — NO DATA
        }
        XCTAssertFalse(d.ignitionOff)
    }

    /// Снова завели: обороты > 0 — «заглушен» и счёт молчания сброшены.
    func testRestartClearsIgnitionOff() {
        var d = EngineStopDetector()
        for i in 0..<3 { d.noteRPM(0, at: at(Double(i))); d.noteSpeed(0) }
        for _ in 0..<6 { d.noteECUReply(answered: false) }
        XCTAssertTrue(d.ignitionOff)
        d.noteRPM(900, at: at(10))
        d.noteECUReply(answered: true)
        XCTAssertFalse(d.ignitionOff)
        XCTAssertFalse(d.engineStopped)
    }

    func testReset() {
        var d = EngineStopDetector()
        for i in 0..<5 { d.noteRPM(0, at: at(Double(i))) }
        d.reset()
        XCTAssertFalse(d.engineStoppedBeforeLoss(at: at(6)))
        XCTAssertNil(d.secondsSinceStopped(at: at(6)))
    }
}
