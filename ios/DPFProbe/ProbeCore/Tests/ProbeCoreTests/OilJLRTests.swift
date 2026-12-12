import XCTest
@testable import ProbeCore

/// Уровень масла по методике JLR (спецификация 04.12.2026, редакция 2 — автозамер 05.12.2026) и исправление «уровня при пуске» (0 и двойные записи 03.12).
final class OilJLRTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testResultFromLevel() {
        XCTAssertEqual(OilJLR.result(levelMM: 141), .saved)
        XCTAssertEqual(OilJLR.result(levelMM: 0), .notReady)
        XCTAssertEqual(OilJLR.result(levelMM: nil), .noAnswer)
        XCTAssertEqual(OilJLR.Result.notReady.rawValue, "not_ready")
        XCTAssertEqual(OilJLR.Result.tooEarly.rawValue, "too_early")
    }

    func testStandingMinutes() {
        XCTAssertEqual(OilJLR.standingMinutes(lastEngineOffAt: t0, now: t0.addingTimeInterval(12 * 60 + 30)), 12)
        XCTAssertNil(OilJLR.standingMinutes(lastEngineOffAt: nil, now: t0))
        XCTAssertNil(OilJLR.standingMinutes(lastEngineOffAt: t0.addingTimeInterval(60), now: t0))
    }

    /// Остановку видели — время точное; связь пропала на ходу — от последнего момента работы; нет данных — nil.
    func testStopMoment() {
        let run = t0, off = t0.addingTimeInterval(3)
        XCTAssertEqual(OilJLR.stopMoment(lastEngineOffAt: off, lastRunSeenAt: run).date, off)
        XCTAssertTrue(OilJLR.stopMoment(lastEngineOffAt: off, lastRunSeenAt: run).exact)
        // Старая остановка, потом поездка, связь пропала на ходу.
        let later = t0.addingTimeInterval(3_600)
        XCTAssertEqual(OilJLR.stopMoment(lastEngineOffAt: off, lastRunSeenAt: later).date, later)
        XCTAssertFalse(OilJLR.stopMoment(lastEngineOffAt: off, lastRunSeenAt: later).exact)
        XCTAssertEqual(OilJLR.stopMoment(lastEngineOffAt: off, lastRunSeenAt: nil).date, off)
        XCTAssertNil(OilJLR.stopMoment(lastEngineOffAt: nil, lastRunSeenAt: nil).date)
    }

    func testAutoDecision() {
        let now = t0.addingTimeInterval(20 * 60)
        XCTAssertNil(OilJLR.autoDecision(rpm: 700, stop: t0, now: now, savedForStop: nil))
        XCTAssertNil(OilJLR.autoDecision(rpm: nil, stop: t0, now: now, savedForStop: nil))
        XCTAssertEqual(OilJLR.autoDecision(rpm: 0, stop: t0, now: now, savedForStop: nil), .measure)
        XCTAssertEqual(OilJLR.autoDecision(rpm: 0, stop: t0, now: t0.addingTimeInterval(14 * 60 + 59), savedForStop: nil),
                       .tooEarly(minutes: 14))
        XCTAssertEqual(OilJLR.autoDecision(rpm: 0, stop: t0, now: t0.addingTimeInterval(15 * 60), savedForStop: nil), .measure)
        XCTAssertEqual(OilJLR.autoDecision(rpm: 0, stop: t0, now: now, savedForStop: t0), .alreadySaved)
        XCTAssertEqual(OilJLR.autoDecision(rpm: 0, stop: t0, now: now, savedForStop: t0.addingTimeInterval(-86_400)), .measure)
        XCTAssertEqual(OilJLR.autoDecision(rpm: 0, stop: nil, now: now, savedForStop: nil), .measure)
    }

    func testOilTemperatureSkipsWakeZero() {
        XCTAssertNil(OilJLR.oilTemperature(-40))
        XCTAssertNil(OilJLR.oilTemperature(nil))
        XCTAssertEqual(OilJLR.oilTemperature(-2), -2)
        XCTAssertEqual(OilJLR.oilTemperature(84), 84)
    }

    func testHistoryLimit() {
        var h: [OilJLRSample] = []
        for i in 0..<105 {
            h = OilJLR.appending(OilJLRSample(date: t0.addingTimeInterval(Double(i)), levelMM: 140, volumeL: 7.1,
                                              standingMin: 12, oilC: 90, odometerKm: 152_000), to: h)
        }
        XCTAssertEqual(h.count, OilJLR.historyLimit)
        XCTAssertEqual(h.first?.date, t0.addingTimeInterval(5))
    }

    func testChartDomainWidensOnlyWhenNeeded() {
        XCTAssertEqual(OilJLR.chartDomain([135, 141, 143]), 125...155)
        XCTAssertEqual(OilJLR.chartDomain([120, 141]), 117...155)
        XCTAssertEqual(OilJLR.chartDomain([]), 125...155)
    }

    func testSampleRoundTrip() throws {
        let s = OilJLRSample(date: t0, levelMM: 137, volumeL: 6.9, standingMin: nil, oilC: -2, odometerKm: nil, stopExact: false)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dec.decode(OilJLRSample.self, from: enc.encode(s)), s)
        // Замеры сборки 11 — без stopExact.
        let old = #"{"date":"2026-12-04T10:00:00Z","levelMM":141,"volumeL":7.1,"standingMin":12,"oilC":92}"#
        XCTAssertNil(try dec.decode(OilJLRSample.self, from: Data(old.utf8)).stopExact)
    }

    func testTemperatureShade() {
        XCTAssertEqual(OilJLR.temperatureShade(-2), 0)
        XCTAssertEqual(OilJLR.temperatureShade(40), 0.5)
        XCTAssertEqual(OilJLR.temperatureShade(92), 1)
    }

    /// 03.12.2026: 15:55 записался 0 мм (блок только проснулся), 13:48 — два замера за 4 с.
    func testStartLevelSkipsZeroAndDuplicates() {
        XCTAssertFalse(OilStartLevel.shouldRecord(levelMM: 0, lastRecordAt: nil, now: t0))
        XCTAssertTrue(OilStartLevel.shouldRecord(levelMM: 137, lastRecordAt: nil, now: t0))
        XCTAssertFalse(OilStartLevel.shouldRecord(levelMM: 136, lastRecordAt: t0, now: t0.addingTimeInterval(4)))
        XCTAssertTrue(OilStartLevel.shouldRecord(levelMM: 140, lastRecordAt: t0, now: t0.addingTimeInterval(7 * 60)))
    }

    /// 12.12.2026 12:35: адаптер на зажигании, первый `010C` — CAN ERROR, «обороты 0» — через 18 с.
    /// До сборки 21 попытка тратилась на первый ответ и пропадала молча.
    func testAutoWatchWaitsForECUToWake() {
        var w = OilJLR.AutoWatch()
        XCTAssertEqual(w.noteRPM(answered: false, rpm: nil), .wait)
        XCTAssertEqual(w.noteRPM(answered: false, rpm: nil), .wait)
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0), .decide)
        w.noteResult(.saved)
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0), .done)
    }

    /// Двигатель уже работает при подключении (обычная поездка) — замера нет до следующего подключения.
    func testAutoWatchStopsWhenEngineRuns() {
        var w = OilJLR.AutoWatch()
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 770), .done)
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0), .done)
    }

    /// Блок ответил «обороты 0», а на сам замер промолчал (на просыпании ответы чередуются с NO DATA) —
    /// ещё попытки, всего три, не чаще раза в 5 с. «Рано» и «уже сохранён» — без повтора.
    func testAutoWatchRetriesNoAnswer() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var w = OilJLR.AutoWatch()
        var t = t0
        for _ in 0..<OilJLR.AutoWatch.maxAttempts {
            XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t), .decide)
            w.noteResult(.noAnswer, now: t)
            XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t.addingTimeInterval(1)), w.finished ? .done : .wait)
            t = t.addingTimeInterval(OilJLR.AutoWatch.retryGapSeconds)
        }
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t), .done)

        for r in [OilJLR.Result.tooEarly, .saved, nil] {
            var v = OilJLR.AutoWatch()
            XCTAssertEqual(v.noteRPM(answered: true, rpm: 0, now: t0), .decide)
            v.noteResult(r, now: t0)
            XCTAssertEqual(v.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(60)), .done)
        }
    }

    /// 12.12.2026 15:30 и 18:04 (сборка 21): обороты 0, `2203E6` = 0, `015C` = 00 — датчик масла не ожил.
    /// Попытка не тратится: ждём настоящую `015C` и мерим снова; пока ждём — сколько угодно кругов.
    func testAutoWatchWaitsForOilSensorAfterZero() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var w = OilJLR.AutoWatch()
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0), .decide)
        XCTAssertFalse(w.noteOilTemp(nil))          // 015C = 00 в самом замере
        w.noteResult(.notReady, now: t0)
        XCTAssertTrue(w.waitingSensor)
        XCTAssertEqual(w.attempts, 0)
        for i in 1...60 {                            // минута с зажиганием, датчик молчит
            XCTAssertFalse(w.noteOilTemp(nil))
            XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(Double(i))), .wait)
        }
        XCTAssertTrue(w.noteOilTemp(42))             // ожил — запись в журнал
        XCTAssertFalse(w.noteOilTemp(42))            // второй раз не пишем
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(61)), .decide)
        w.noteResult(.saved, now: t0.addingTimeInterval(61))
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(70)), .done)
    }

    /// Датчик ожил, а уровень ещё 0 (03.12.2026 15:55: уровень пришёл через 4 с после температуры) —
    /// повтор через 5 с, всего до трёх попыток.
    func testAutoWatchRetriesZeroOnLiveSensor() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var w = OilJLR.AutoWatch()
        _ = w.noteOilTemp(80)                        // короткая стоянка: температура настоящая сразу
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0), .decide)
        w.noteResult(.notReady, now: t0)
        XCTAssertEqual(w.attempts, 1)
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(2)), .wait)
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(5)), .decide)
        w.noteResult(.notReady, now: t0.addingTimeInterval(5))
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(10)), .decide)
        w.noteResult(.notReady, now: t0.addingTimeInterval(10))
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(15)), .done)
    }

    /// Завели, пока ждали датчик, — замера нет (на работающем двигателе уровень по JLR не мерят).
    func testAutoWatchStopsWaitingSensorOnStart() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var w = OilJLR.AutoWatch()
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0), .decide)
        w.noteResult(.notReady, now: t0)
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 780, now: t0.addingTimeInterval(7)), .done)
        XCTAssertFalse(w.noteOilTemp(66))
        XCTAssertEqual(w.noteRPM(answered: true, rpm: 0, now: t0.addingTimeInterval(20)), .done)
    }
}
