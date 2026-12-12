import XCTest
@testable import ProbeCore

/// Ответы машины 21.11.2026 (проба кодов, прогретый холостой ход — проба 3).
final class HealthDecoderTests: XCTestCase {
    private func hex(_ s: String) -> [UInt8] { HealthDecoder.request(s) }

    func testRealCarSnapshot() {
        var s = HealthSnapshot()
        let replies: [(String, String)] = [
            ("2203E6", "78"), ("2203F2", "39"), ("220396", "2A90"), ("22051D", "7D"), ("220522", "40"),
            ("22F442", "39D0"), ("2203E0", "CCCE"), ("220347", "6643"), ("0170", "030CE60CA9000000000100"),
            ("0166", "0102140000"), ("22051C", "45"), ("2203FB", "0C"), ("22052E", "0A"), ("2203C5", "FE"),
            ("220406", "F2"), ("016B", "0528287528"), ("22061B", "001100580014FFD1FFEAFFC8"),
            ("2203DC", "0AD4"), ("0123", "0B4A"), ("221E65", "00"), ("221E66", "00"), ("221E71", "00"),
            ("223B3C", "01"), ("223B71", "64"), ("223B72", "72"),
            ("223B03", "00BB"), ("223B04", "00D6"), ("223B05", "00D2"), ("223B06", "00C5"),
        ]
        for (c, d) in replies { XCTAssertTrue(HealthDecoder.apply(c, data: hex(d), to: &s), c) }
        XCTAssertEqual(s.oilLevelMM, 120)
        XCTAssertEqual(s.oilVolumeL, 5.7)
        XCTAssertEqual(s.serviceKm, 10_896)
        XCTAssertEqual(s.headC, 85)
        XCTAssertEqual(s.ecuVolts!, 14.8, accuracy: 0.001)
        XCTAssertEqual(s.vaneDesired!, 80.0, accuracy: 0.05)
        XCTAssertEqual(s.vaneActual!, 79.9, accuracy: 0.05)
        XCTAssertEqual(s.boostDesiredKPa!, 103.2, accuracy: 0.1)
        XCTAssertEqual(s.boostActualKPa!, 101.3, accuracy: 0.1)
        XCTAssertEqual(s.mafGs!, 16.6, accuracy: 0.1)
        XCTAssertEqual(s.egrDesired, 4.7)
        XCTAssertEqual(s.egrActual, 3.9)
        XCTAssertEqual(s.bypassCommand, 99.6)
        XCTAssertEqual(s.bypassPosition, 94.9)
        XCTAssertEqual(s.egrGasC, 77)
        XCTAssertEqual(s.injectorTrimsMg!, [0.17, 0.88, 0.20, -0.47, -0.22, -0.56])
        XCTAssertEqual(s.railDesiredMPa!, 27.72, accuracy: 0.01)
        XCTAssertEqual(s.railActualMPa!, 28.90, accuracy: 0.01)
        XCTAssertEqual(s.rideMode, 1)
        XCTAssertEqual(s.springsRaw!, [214, 187, 197, 210])   // сырые числа: перед лев./прав., зад лев./прав.
        XCTAssertNil(s.tyresBar)
    }

    func testWrongLengthIsRejected() {
        var s = HealthSnapshot()
        XCTAssertFalse(HealthDecoder.apply("22061B", data: [0x00, 0x11], to: &s))
        XCTAssertFalse(HealthDecoder.apply("229999", data: [0x00], to: &s))
        XCTAssertNil(s.injectorTrimsMg)
    }
}

final class HealthRulesTests: XCTestCase {
    func testTracking() {
        XCTAssertEqual(HealthRules.tracking(desired: 80, actual: 79.9), .ok)
        // EGR 21.11: факт на 3 выше заданного — норма; одиночный скачок 13 при разгоне — тоже норма.
        XCTAssertEqual(HealthRules.tracking(desired: 19.6, actual: 22.4, previousDeviation: 2.4), .ok)
        XCTAssertEqual(HealthRules.tracking(desired: 25.1, actual: 11.8, previousDeviation: 2.0), .ok)
        XCTAssertEqual(HealthRules.tracking(desired: 60, actual: 50, previousDeviation: 9), .watch)
        XCTAssertEqual(HealthRules.tracking(desired: 60, actual: 40, previousDeviation: 9), .watch)
        XCTAssertEqual(HealthRules.tracking(desired: 60, actual: 40, previousDeviation: 16), .alert)
        XCTAssertEqual(HealthRules.tracking(desired: nil, actual: 45), .noData)
    }

    func testBypassAndInjectors() {
        XCTAssertEqual(HealthRules.injectors([0.17, 0.88, 0.2, -0.47, -0.22, -0.56]), .ok)
        XCTAssertEqual(HealthRules.injectors([0.1, 2.5, 0, 0, 0, 0]), .watch)
        XCTAssertEqual(HealthRules.injectors([0.1, -4.5, 0, 0, 0, 0]), .alert)
    }

    func testSuspensionUsesSideDifference() {
        // Пробы 1–2 на ровном месте — 1–4 %, проба 3 на уклоне — 13 %: всё ещё норма.
        let f = HealthRules.sideDifference(9.7, 8.35)!
        XCTAssertEqual(f, 13.9, accuracy: 0.1)
        XCTAssertEqual(HealthRules.suspension(frontDiffPct: f, rearDiffPct: 6.8), .ok)
        XCTAssertEqual(HealthRules.suspension(frontDiffPct: 18, rearDiffPct: 2), .watch)
        XCTAssertEqual(HealthRules.suspension(frontDiffPct: 30, rearDiffPct: 2), .alert)
        XCTAssertNil(HealthRules.sideDifference(.nan, 8))
    }

    func testOilLevelOnlyAfterStanding() {
        let t0 = Date(timeIntervalSince1970: 1_795_000_000)
        // На ходу и сразу после остановки — нельзя.
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: 110, rpm: 1650, stillSince: nil, engineRunS: 600, now: t0))
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: 0, rpm: 660, stillSince: t0, engineRunS: 600, now: t0.addingTimeInterval(23)))
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: 0, rpm: 660, stillSince: nil, engineRunS: 600, now: t0))
        // Перегазовка на месте — отсчёт заново.
        XCTAssertTrue(OilLevelReading.isMoving(speedKmh: 0, rpm: 2000))
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: 0, rpm: 2000, stillSince: t0, engineRunS: 600, now: t0.addingTimeInterval(600)))
        // 3 минуты на холостых (или машина стояла заглушенной) — можно.
        XCTAssertTrue(OilLevelReading.isSettled(speedKmh: 0, rpm: 660, stillSince: t0, engineRunS: 600, now: t0.addingTimeInterval(180)))
        XCTAssertTrue(OilLevelReading.isSettled(speedKmh: 0, rpm: 655, stillSince: t0, engineRunS: 600, now: t0.addingTimeInterval(5_400)))
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: nil, rpm: 660, stillSince: t0, engineRunS: 600, now: t0.addingTimeInterval(600)))
    }

    func testOilComparedOnlyHotInMillimetres() {
        // Правило 12.12.2026: прогретое масло (от 50 °C), мм, порог 10 мм против своей нормы.
        let d = Date(timeIntervalSince1970: 0)
        let hist = [122, 126, 122].map { OilLevelSample(date: d, levelMM: $0, volumeL: 5.9, oilC: 75) }
        let base = HealthHistory.oilBaselineMM(hist)!
        XCTAssertEqual(base, 122, accuracy: 0.001)
        XCTAssertEqual(HealthRules.oil(levelMM: 127, oilC: 70, baselineMM: base, serviceKm: 10_000), .ok)
        XCTAssertEqual(HealthRules.oil(levelMM: 112, oilC: 70, baselineMM: base, serviceKm: 10_000), .watch)
        XCTAssertEqual(HealthRules.oil(levelMM: 132, oilC: 90, baselineMM: base, serviceKm: 10_000), .watch)
        // Холодный замер 12.12 у тестировщика (115 мм при −1 °C) — не оценивается.
        XCTAssertEqual(HealthRules.oil(levelMM: 115, oilC: -1, baselineMM: base, serviceKm: 10_000), .ok)
        XCTAssertEqual(HealthRules.oil(levelMM: 100, oilC: nil, baselineMM: base, serviceKm: 10_000), .ok)
        // Своей нормы ещё нет — уровень не оценивается.
        XCTAssertEqual(HealthRules.oil(levelMM: 100, oilC: 80, baselineMM: nil, serviceKm: 10_000), .ok)
        XCTAssertNil(HealthHistory.oilBaselineMM(Array(hist.prefix(2))))
    }

    func testOilBaselineIgnoresColdAndOldSamples() {
        // Старые замеры без температуры (до сборки 24) и холодные — не в норме: у тестировщика «обычный объём»
        // из них вышел 6,3 л при настоящих 5,4–5,9.
        let d = Date(timeIntervalSince1970: 0)
        var hist = [OilLevelSample(date: d, levelMM: 126, volumeL: 6.8),
                    OilLevelSample(date: d, levelMM: 109, volumeL: 6.8),
                    OilLevelSample(date: d, levelMM: 115, volumeL: 5.5, oilC: 10)]
        XCTAssertNil(HealthHistory.oilBaselineMM(hist))
        hist += [118, 119, 120].map { OilLevelSample(date: d, levelMM: $0, volumeL: 5.7, oilC: 90) }
        XCTAssertEqual(HealthHistory.oilBaselineMM(hist)!, 119, accuracy: 0.001)
    }

    func testOilTripSampleIsMedianOfHotReadings() {
        let d = Date(timeIntervalSince1970: 0)
        let trip = [(115, 20.0), (121, 45.0), (122, 52.0), (123, 55.0), (126, 60.0)].map {
            OilLevelSample(date: d, levelMM: $0.0, volumeL: 5.8, oilC: $0.1)
        }
        let t = OilLevelRule.tripSample(trip)!
        XCTAssertEqual(t.levelMM, 123)   // 122, 123, 126 — прогретые
        XCTAssertEqual(t.oilC, 60)
        XCTAssertNil(OilLevelRule.tripSample(Array(trip.prefix(2))))
    }

    func testOilSampleDecodesWithoutTemperature() throws {
        // Замеры, сохранённые до сборки 24, читаются (температура — nil).
        let json = #"{"date":0,"levelMM":120,"volumeL":5.7}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(OilLevelSample.self, from: json)
        XCTAssertEqual(s.levelMM, 120)
        XCTAssertNil(s.oilC)
    }

    func testOilCoolingGearboxTyres() {
        XCTAssertEqual(HealthRules.oil(levelMM: 118, oilC: 90, baselineMM: nil, serviceKm: 10_896), .ok)
        XCTAssertEqual(HealthRules.oil(levelMM: 118, oilC: 90, baselineMM: nil, serviceKm: 800), .watch)
        XCTAssertEqual(HealthRules.oil(levelMM: 118, oilC: 90, baselineMM: nil, serviceKm: 0), .alert)
        XCTAssertEqual(HealthRules.cooling(coolantC: 85, volts: 14.8), .ok)
        // Те же нормы, что на главном экране: внимание выше 105, перегрев выше 115 °C.
        XCTAssertEqual(HealthRules.cooling(coolantC: 104, volts: 14.8), .ok)
        XCTAssertEqual(HealthRules.cooling(coolantC: 112, volts: 14.8), .watch)
        XCTAssertEqual(HealthRules.cooling(coolantC: 116, volts: 14.8), .alert)
        XCTAssertEqual(HealthRules.gearbox(atfC: 42, overheats: [0, 0, 0]), .ok)
        XCTAssertEqual(HealthRules.gearbox(atfC: 42, overheats: [1, 0, 0]), .watch)
        XCTAssertEqual(HealthRules.tyres([2.4, 2.4, 2.5, 2.5]), .ok)
        XCTAssertEqual(HealthRules.tyres([2.4, 1.9, 2.5, 2.5]), .watch)
        XCTAssertEqual(HealthRules.tyres(nil), .noData)
    }
}

final class HealthHistoryTests: XCTestCase {
    func testAveragesAndBaseline() {
        let d = Date()
        let s = [
            SuspensionSample(date: d, springs: [201, 193, 200, 196], heightFront: 93, heightRear: 120),
            SuspensionSample(date: d, springs: [195, 191, 197, 198], heightFront: 90, heightRear: 119),
            SuspensionSample(date: d, springs: [214, 187, 197, 210], heightFront: 100, heightRear: 114),
        ]
        let diff = HealthHistory.sideDifferences(s)
        XCTAssertEqual(diff.front!, 6.2, accuracy: 0.1)   // (4,0 + 2,1 + 12,6) / 3
        XCTAssertNotNil(diff.rear)
        let b = HealthHistory.heightBaseline(s)!
        XCTAssertEqual(b.front, 93)
        XCTAssertEqual(b.rear, 119)
        XCTAssertFalse(HealthHistory.heightOff(front: 95, rear: 118, baseline: b))
        XCTAssertTrue(HealthHistory.heightOff(front: 80, rear: 118, baseline: b))
        XCTAssertNil(HealthHistory.heightBaseline(Array(s.prefix(2))))
    }

    /// История до 25.11.2026 хранилась в барах («×5 кПа абс.») — читается и переводится обратно в сырые числа.
    func testOldBarHistoryMigrates() throws {
        let old = #"[{"date":0,"springsBar":[9.05,8.65,9,8.8],"heightFront":93,"heightRear":120}]"#
        let s = try JSONDecoder().decode([SuspensionSample].self, from: Data(old.utf8))
        XCTAssertEqual(s[0].springs, [201, 193, 200, 196])
        XCTAssertEqual(s[0].heightFront, 93)
        let back = try JSONDecoder().decode([SuspensionSample].self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }
}
