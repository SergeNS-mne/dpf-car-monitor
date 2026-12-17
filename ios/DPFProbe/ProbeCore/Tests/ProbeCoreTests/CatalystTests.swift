import XCTest
@testable import ProbeCore

/// Дроссельная заслонка (`016C`) и окислительный катализатор при активном прожиге (с 15.12.2026).
final class CatalystTests: XCTestCase {
    private let pos = ExhaustSensorPositions(turbineIn: 1, docOut: 3, dpfOut: 4)

    func testThrottleDecodesBySupportBits() {
        var s = HealthSnapshot()
        XCTAssertTrue(HealthDecoder.apply("016C", data: [0x03, 0xFF, 0x80, 0, 0], to: &s))
        XCTAssertEqual(s.throttleDesired!, 100, accuracy: 0.01)
        XCTAssertEqual(s.throttleActual!, 50.2, accuracy: 0.01)
        // Ответ машины при заглушенном двигателе (проба 13.11.2026).
        XCTAssertTrue(HealthDecoder.apply("016C", data: [0x03, 0, 0, 0, 0], to: &s))
        XCTAssertEqual(s.throttleDesired, 0)
        XCTAssertEqual(s.throttleActual, 0)
        // Нет бита поддержки — нет значения.
        XCTAssertTrue(HealthDecoder.apply("016C", data: [0x01, 0x40, 0x40, 0, 0], to: &s))
        XCTAssertNotNil(s.throttleDesired)
        XCTAssertNil(s.throttleActual)
        XCTAssertFalse(HealthDecoder.apply("016C", data: [0x03, 0x10], to: &s))
    }

    func testThrottleIsPolledWithTurbo() {
        XCTAssertTrue(HealthGroup.all.first { $0.id == "turbo" }!.commands.contains("016C"))
        XCTAssertTrue(LogCSV.healthHeader.contains("дроссель_задано"))
        XCTAssertTrue(LogCSV.healthHeader.contains("дроссель_факт"))
    }

    func testProfileKnowsExhaustSensorPositions() {
        let p = VehicleProfiles.load(VehicleProfiles.l494_2017_306DT)!
        XCTAssertEqual(p.exhaustSensors?.turbineIn, 1)
        XCTAssertEqual(p.exhaustSensors?.docOut, 3)
        XCTAssertEqual(p.exhaustSensors?.dpfOut, 4)
    }

    /// Похоже на прожиг 27.11.2026: разогрев за ~2 мин, дальше после катализатора 615–640 °C,
    /// перед турбиной ~575 °C, после фильтра на ~15 °C горячее.
    func testCatalystFromObservedRegeneration() {
        var samples: [CatalystCheck.Sample] = []
        for k in 0..<240 {   // 12 минут, замер раз в 3 с
            let t = Double(k) * 3
            let out = t < 120 ? 480 + t : 625 + Double(k % 5) * 3
            samples.append(.init(t: t, temps: [1: 575, 3: out, 4: out + 15]))
        }
        let c = CatalystCheck.evaluate(samples, startObserved: true, positions: pos)!
        XCTAssertEqual(c.docOutC!, 631, accuracy: 0.5)
        XCTAssertEqual(c.docRiseC!, 56, accuracy: 0.5)
        XCTAssertEqual(c.dpfOutMinusInC!, 15, accuracy: 0.5)
        XCTAssertEqual(c.reach600S!, 120, accuracy: 0.5)
        XCTAssertEqual(c.samples, 200)
    }

    func testUnobservedStartHasNoReachTime() {
        let samples = (0..<20).map { CatalystCheck.Sample(t: Double($0) * 3, temps: [1: 560, 3: 610, 4: 615]) }
        let c = CatalystCheck.evaluate(samples, startObserved: false, positions: pos)!
        XCTAssertNil(c.reach600S)
        XCTAssertEqual(c.docOutC, 610)
        XCTAssertEqual(c.samples, 20)
    }

    func testTooFewSamplesGiveNothing() {
        let samples = (0..<3).map { CatalystCheck.Sample(t: 200 + Double($0) * 3, temps: [1: 500, 3: 550]) }
        XCTAssertNil(CatalystCheck.evaluate(samples, startObserved: true, positions: pos))
    }

    func testTrackerAddsCatalystOnlyWithPositions() {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        for positions in [pos, nil] {
            var tr = RegenTracker(exhaustPositions: positions)
            tr.begin(at: t0, observed: true, soot: 12.9)
            for k in 1...200 {
                tr.sample(at: t0.addingTimeInterval(Double(k) * 3), speedKmh: 110, tempC: 640, soot: 12.9 - Double(k) * 0.05,
                          temps: [1: 570, 3: Double(k) < 40 ? 500 : 620, 4: 635])
            }
            let r = tr.finish(at: t0.addingTimeInterval(600), soot: 3.0)!
            if positions == nil {
                XCTAssertNil(r.catalyst)
            } else {
                XCTAssertEqual(r.catalyst?.docOutC, 620)
                XCTAssertEqual(r.catalyst?.docRiseC, 50)
                XCTAssertEqual(r.catalyst?.dpfOutMinusInC, 15)
                XCTAssertEqual(r.catalyst?.reach600S, 120)
            }
        }
    }

    /// Старая история прожигов (без поля `catalyst`) читается.
    func testOldRegenRecordDecodes() throws {
        let r = RegenRecord(start: Date(timeIntervalSince1970: 1), startObserved: true, end: nil, endObserved: true,
                            sootStart: 9, sootEnd: 3, maxTempC: 640, distanceKm: 20)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
        json.removeValue(forKey: "catalyst")
        let back = try JSONDecoder().decode(RegenRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.catalyst)
        XCTAssertEqual(back.maxTempC, 640)
    }
}
