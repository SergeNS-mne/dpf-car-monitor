import XCTest
@testable import ProbeCore

final class RestartWatchTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    /// Машина стоит, напряжение ровное (шум 0,1 В) — в машину ничего не отправляем.
    func testSteadyVoltageSendsNothing() {
        var w = RestartWatch()
        for (i, v) in [12.7, 12.6, 12.7, 12.6, 12.6, 12.7, 12.5, 12.6].enumerated() {
            XCTAssertEqual(w.noteVoltage(v, at: at(Double(i))), .wait)
        }
        XCTAssertEqual(w.probes, 0)
    }

    /// Запуск: стартер — провал до 10,5 В — один запрос оборотов; потом генератор — 14,4 В — завели.
    func testCrankingDipThenAlternator() {
        var w = RestartWatch()
        XCTAssertEqual(w.noteVoltage(12.6, at: at(0)), .wait)
        XCTAssertEqual(w.noteVoltage(10.5, at: at(1)), .probeRPM)
        XCTAssertEqual(w.noteVoltage(11.2, at: at(1.5)), .wait, "не чаще раза в 2 с, пока крутит стартер")
        XCTAssertEqual(w.noteVoltage(14.4, at: at(3)), .restarted)
        XCTAssertEqual(w.probes, 1)
    }

    /// «Умная» зарядка: после запуска 12,8 В — по напряжению не понять, решают обороты.
    func testSmartChargingLowVoltageCaughtByRPM() {
        var w = RestartWatch()
        _ = w.noteVoltage(12.6, at: at(0))
        XCTAssertEqual(w.noteVoltage(10.8, at: at(5)), .probeRPM)   // стартер
        XCTAssertFalse(RestartWatch.isRestart(rpm: 180))              // ещё крутит стартер
        XCTAssertEqual(w.noteVoltage(12.8, at: at(8)), .probeRPM)   // завёлся, генератор почти не заряжает
        XCTAssertTrue(RestartWatch.isRestart(rpm: 720))
    }

    /// Открыли дверь, включили зажигание без запуска: скачок — один запрос, обороты 0 — ждём дальше.
    func testIgnitionOnWithoutStart() {
        var w = RestartWatch()
        _ = w.noteVoltage(12.6, at: at(0))
        XCTAssertEqual(w.noteVoltage(12.2, at: at(10)), .probeRPM)
        XCTAssertFalse(RestartWatch.isRestart(rpm: 0))
        XCTAssertFalse(RestartWatch.isRestart(rpm: nil))   // блоки молчат
        XCTAssertEqual(w.noteVoltage(12.2, at: at(11)), .wait)
        XCTAssertEqual(w.noteVoltage(12.3, at: at(12)), .wait)
    }

    func testAlternatorWithoutDip() {
        var w = RestartWatch()
        XCTAssertEqual(w.noteVoltage(14.1, at: at(0)), .restarted)
    }
}
