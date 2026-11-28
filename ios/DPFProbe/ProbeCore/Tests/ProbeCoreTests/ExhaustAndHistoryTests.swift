import XCTest
@testable import ProbeCore

final class ExhaustTests: XCTestCase {
    /// Реальный ответ машины на 0178 (Codex, 13.11.2026, холостой ход): датчики 1, 3, 4.
    func testRealEGT() {
        let t = ExhaustTemps(data: [0x0D, 0x06, 0x7A, 0x01, 0x90, 0x05, 0xC8, 0x05, 0x9A])!
        XCTAssertEqual(Set(t.celsius.keys), [1, 3, 4])
        XCTAssertEqual(t.celsius[1]!, 125.8, accuracy: 0.01)
        XCTAssertEqual(t.celsius[3]!, 108.0, accuracy: 0.01)
        XCTAssertEqual(t.celsius[4]!, 103.4, accuracy: 0.01)
        XCTAssertEqual(t.maxCelsius!, 125.8, accuracy: 0.01)
    }

    func testEGTRegenLevel() {
        // 600 °C → (600 + 40) · 10 = 6400 = 0x1900
        let t = ExhaustTemps(data: [0x01, 0x19, 0x00, 0, 0, 0, 0, 0, 0])!
        XCTAssertEqual(t.maxCelsius!, 600, accuracy: 0.01)
    }

    /// Реальный ответ на 017A (Codex, 13.11.2026): поддерживается только перепад, 0,9 кПа.
    func testRealDPFPressure() {
        let p = DPFPressure(data: [0x01, 0x00, 0x5A, 0x00, 0x00, 0x00, 0x00])!
        XCTAssertEqual(p.deltaKPa!, 0.9, accuracy: 0.001)
        XCTAssertNil(p.inletKPa)
        XCTAssertNil(p.outletKPa)
    }

    func testNegativeDeltaAndLengths() {
        XCTAssertEqual(DPFPressure(data: [0x01, 0xFF, 0xF6, 0, 0, 0, 0])!.deltaKPa!, -0.1, accuracy: 0.001)
        XCTAssertNil(DPFPressure(data: [0x01, 0x00]))
        XCTAssertNil(ExhaustTemps(data: [0x0D, 0x06]))
    }

    func testMultiFrameEndToEnd() {
        // 0178 — 11 байт с «41 78» → многокадровый ответ ELM.
        let reply = ELMParser.parse(raw: "00B\r0:41780D067A01\r1:9005C8059A0000\r\r", command: "0178")
        let data = OBD.positiveData(lines: reply.lines, request: [0x01, 0x78])!
        XCTAssertEqual(ExhaustTemps(data: data)!.celsius[1]!, 125.8, accuracy: 0.01)
    }
}

final class RegenTrackerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 2_000_000)

    func testFullObservedRegeneration() {
        var tr = RegenTracker()
        tr.begin(at: t0, observed: true, soot: 20.1)
        // 10 минут по 90 км/ч, опрос каждые 3 с → 15 км.
        for k in 1...200 {
            tr.sample(at: t0.addingTimeInterval(Double(k) * 3), speedKmh: 90,
                      tempC: k == 100 ? 612 : 550, soot: 20.1 - Double(k) * 0.08)
        }
        let r = tr.finish(at: t0.addingTimeInterval(600), soot: 4.1)!
        XCTAssertTrue(r.startObserved)
        XCTAssertTrue(r.endObserved)
        XCTAssertEqual(r.durationMin!, 10, accuracy: 0.01)
        XCTAssertEqual(r.distanceKm, 15, accuracy: 0.01)
        XCTAssertEqual(r.maxTempC!, 612, accuracy: 0.01)
        XCTAssertEqual(r.sootStart!, 20.1, accuracy: 0.001)
        XCTAssertEqual(r.sootEnd!, 4.1, accuracy: 0.001)
        XCTAssertEqual(r.sootBurned!, 16.0, accuracy: 0.001)
        XCTAssertNil(tr.current)
    }

    func testGapNotCountedAndEndUnobserved() {
        var tr = RegenTracker()
        tr.begin(at: t0, observed: false, soot: nil)
        tr.sample(at: t0.addingTimeInterval(3), speedKmh: 60, tempC: 580, soot: 15)
        tr.linkLost(at: t0.addingTimeInterval(5))
        // После обрыва первый опрос через 5 минут — этот интервал в пробег не идёт.
        tr.sample(at: t0.addingTimeInterval(305), speedKmh: 60, tempC: 300, soot: 6)
        XCTAssertEqual(tr.current!.distanceKm, 0.05, accuracy: 0.001)   // только 3 с при 60 км/ч
        tr.linkLost(at: t0.addingTimeInterval(310))
        let r = tr.finish(at: t0.addingTimeInterval(900), soot: nil)!
        XCTAssertFalse(r.startObserved)
        XCTAssertFalse(r.endObserved)
        XCTAssertEqual(r.sootStart!, 15, accuracy: 0.001)   // первое известное значение
        XCTAssertEqual(r.sootEnd!, 6, accuracy: 0.001)      // последнее известное
    }

    func testFinishWithoutBeginIsNil() {
        var tr = RegenTracker()
        XCTAssertNil(tr.finish(at: t0, soot: 5))
    }
}

final class DPFPressureNormsTests: XCTestCase {
    func testIdleLevels() {
        XCTAssertEqual(DPFPressureNorms.idleLevel(0.9), .normal)     // реальное значение машины 13.11
        XCTAssertEqual(DPFPressureNorms.idleLevel(1.0), .normal)
        XCTAssertEqual(DPFPressureNorms.idleLevel(1.6), .elevated)
        XCTAssertEqual(DPFPressureNorms.idleLevel(3.0), .elevated)
        XCTAssertEqual(DPFPressureNorms.idleLevel(4.2), .high)
        // Неправдоподобные значения — без оценки (не «норма»).
        XCTAssertNil(DPFPressureNorms.idleLevel(-3.0))
        XCTAssertNil(DPFPressureNorms.idleLevel(327.67))
        XCTAssertEqual(DPFPressureNorms.idleLevel(-0.2), .normal)   // небольшое смещение нуля датчика
    }

    func testIdleDetection() {
        XCTAssertTrue(DPFPressureNorms.isIdle(rpm: 660, speedKmh: 0))
        XCTAssertFalse(DPFPressureNorms.isIdle(rpm: 660, speedKmh: 5))
        XCTAssertFalse(DPFPressureNorms.isIdle(rpm: 1840, speedKmh: 0))
        XCTAssertFalse(DPFPressureNorms.isIdle(rpm: nil, speedKmh: 0))
        XCTAssertFalse(DPFPressureNorms.isIdle(rpm: 0, speedKmh: 0))    // двигатель не работает
    }

    func testMedian() {
        XCTAssertEqual(DPFPressureNorms.median([0.9, 5.0, 1.0]), 1.0)  // выброс не влияет
        XCTAssertEqual(DPFPressureNorms.median([1, 2, 3, 4]), 2.5)
        XCTAssertNil(DPFPressureNorms.median([]))
    }

    func testRecordKeepsIdleDeltaAndDecodesOldHistory() throws {
        var tr = RegenTracker()
        let t0 = Date(timeIntervalSince1970: 3_000_000)
        tr.begin(at: t0, observed: true, soot: 20, idleDeltaKPa: 2.1)
        XCTAssertEqual(tr.current?.idleDeltaBeforeKPa, 2.1)
        // История, сохранённая до появления новых полей, читается без ошибок.
        let old = #"[{"start":"2026-11-16T10:00:00Z","startObserved":true,"endObserved":true,"distanceKm":12}]"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let recs = try dec.decode([RegenRecord].self, from: Data(old.utf8))
        XCTAssertNil(recs[0].idleDeltaBeforeKPa)
        XCTAssertNil(recs[0].idleDeltaAfterKPa)
    }
}

final class RegenHistoryPolicyTests: XCTestCase {
    private func rec(_ iso: String, temp: Double?) -> RegenRecord {
        let f = ISO8601DateFormatter()
        let t = f.date(from: iso)!
        return RegenRecord(start: t, startObserved: true, end: t.addingTimeInterval(30), endObserved: true,
                           sootStart: 9, sootEnd: 8.8, maxTempC: temp, distanceKm: 1)
    }

    /// История с телефона 21.11.2026: пять записей эмулятора 19.11 и настоящая регенерация 18.11.
    func testRemovesOnlyEmulatorRecordsOf19Nov() {
        let h = [rec("2026-11-19T12:25:36Z", temp: 623.3), rec("2026-11-19T12:06:19Z", temp: 623.3),
                 rec("2026-11-19T12:05:06Z", temp: 623.3), rec("2026-11-19T11:58:47Z", temp: 623.3),
                 rec("2026-11-19T11:57:29Z", temp: 623.3), rec("2026-11-18T14:41:09Z", temp: 662.2)]
        let clean = RegenHistoryPolicy.removingKnownEmulatorRecords(h)
        XCTAssertEqual(clean.count, 1)
        XCTAssertEqual(clean.first?.maxTempC, 662.2)
    }

    func testKeepsRealRecordsOutsideWindowOrOtherTemp() {
        XCTAssertFalse(RegenHistoryPolicy.isKnownEmulatorRecord(rec("2026-11-19T12:10:00Z", temp: 640)))
        XCTAssertFalse(RegenHistoryPolicy.isKnownEmulatorRecord(rec("2026-11-25T12:10:00Z", temp: 623.3)))
        XCTAssertFalse(RegenHistoryPolicy.isKnownEmulatorRecord(rec("2026-11-19T12:10:00Z", temp: nil)))
    }

    func testEmulatorAdapterName() {
        XCTAssertTrue(RegenHistoryPolicy.isEmulator(adapterName: "vLinker EMU (Mac)"))
        XCTAssertFalse(RegenHistoryPolicy.isEmulator(adapterName: "vLinker FD-IOS"))
        XCTAssertFalse(RegenHistoryPolicy.isEmulator(adapterName: ""))
    }
}

final class RegenCounterTests: XCTestCase {
    func testKmFromPreviousTakesLargerReading() {
        XCTAssertEqual(RegenCounter.kmFromPrevious(atStart: 712.4, lastBefore: 705.1), 712.4)
        // ЭБУ обнулил счётчик в начале прожига — берём последнее чтение до него.
        XCTAssertEqual(RegenCounter.kmFromPrevious(atStart: 0.2, lastBefore: 705.1), 705.1)
        XCTAssertEqual(RegenCounter.kmFromPrevious(atStart: nil, lastBefore: 705.1), 705.1)
        XCTAssertNil(RegenCounter.kmFromPrevious(atStart: nil, lastBefore: nil))
    }

    func testEcuCounted() {
        XCTAssertEqual(RegenCounter.ecuCounted(startKm: 710, afterEndKm: 1.3), true)
        XCTAssertEqual(RegenCounter.ecuCounted(startKm: 710, afterEndKm: 22), true)    // сброс в начале прожига
        XCTAssertEqual(RegenCounter.ecuCounted(startKm: 710, afterEndKm: 731), false)  // прервана
        XCTAssertNil(RegenCounter.ecuCounted(startKm: nil, afterEndKm: 1))
        XCTAssertNil(RegenCounter.ecuCounted(startKm: 1, afterEndKm: 0.5))
    }

    func testOdometer() {
        XCTAssertEqual(Odometer.km([0x02, 0x83, 0xA7]), 164_775)
        XCTAssertNil(Odometer.km([0x02, 0x83]))
    }

    func testTrackerKeepsStartCountersAndOldRecordsDecode() throws {
        var t = RegenTracker()
        t.begin(at: Date(), observed: true, soot: 20)
        t.setStartCounters(kmFromPrevious: 710, odometerKm: 165_480)
        let r = t.finish(at: Date(), soot: 3)
        XCTAssertEqual(r?.kmFromPrevious, 710)
        XCTAssertEqual(r?.odometerKm, 165_480)
        XCTAssertNil(r?.ecuCounted)
        // Запись с телефона без новых полей читается.
        let old = #"[{"start":"2026-11-18T14:41:09Z","startObserved":true,"endObserved":true,"distanceKm":9.5}]"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let recs = try dec.decode([RegenRecord].self, from: Data(old.utf8))
        XCTAssertNil(recs[0].kmFromPrevious)
    }
}

/// Нуль датчика перепада по методике JLR (23.11.2026).
final class DPFZeroTests: XCTestCase {
    func testVoltsFormulaMatchesProbe() {
        // 21.11 и 23.11 на холостых: 6203DB006E → 0,537 В; в движении 00BD → 0,923 В.
        XCTAssertEqual(DPFZero.volts([0x00, 0x6E])!, 0.537, accuracy: 0.001)
        XCTAssertEqual(DPFZero.volts([0x00, 0xBD])!, 0.923, accuracy: 0.001)
        XCTAssertNil(DPFZero.volts([0x6E]))
    }

    func testCorrectionAndJLRLimits() {
        var s = DPFZero.State()
        XCTAssertEqual(DPFZero.corrected(0.9, state: s), 0.9, "нуля ещё нет — как есть")
        s.offsetKPa = 0.3
        s.volts = 0.55
        XCTAssertFalse(s.outOfSpec)
        XCTAssertEqual(DPFZero.corrected(0.9, state: s), 0.6, accuracy: 1e-9)
        s.volts = 0.85
        XCTAssertTrue(s.outOfSpec, "JLR: при включённом зажигании ниже 800 мВ")
        XCTAssertEqual(DPFZero.corrected(0.9, state: s), 0.9, "датчику вне допуска не верим — без поправки")
        s.volts = 0.55; s.offsetKPa = 6
        XCTAssertTrue(s.outOfSpec, "JLR P2453-28: нуль больше 55 гПа")
    }
}
