import XCTest
@testable import ProbeCore

final class TripsTests: XCTestCase {
    /// Строка опроса: время — секунды от 10:00:00, поля — как в журнале телефона.
    private func poll(_ t: Double, _ fields: [String: Any]) -> [String: Any] {
        var o = fields
        o["event"] = "poll"
        o["mono"] = 1000 + t
        let h = Int(t) / 3600, m = Int(t) / 60 % 60, s = Int(t) % 60
        o["ts"] = String(format: "2026-11-21T%02d:%02d:%02d.000+03:00", 10 + h, m, s)
        return o
    }

    /// Поездка 10 мин со скоростью 60 км/ч: сажа 7,0 → 6,5, масло 20 → 90, ОЖ 50 → 92.
    private func steadyTrip(minutes: Int = 10, speed: Double = 60, soot: (Double, Double) = (7.0, 6.5)) -> [[String: Any]] {
        var l: [[String: Any]] = []
        let n = minutes * 60 / 2
        for i in 0...n {
            let t = Double(i * 2), f = Double(i) / Double(n)
            l.append(poll(t - 0.1, ["cmd": "010C", "rpm": 1500]))
            l.append(poll(t, ["cmd": "010D", "speed_kmh": speed]))
            l.append(poll(t + 0.3, ["cmd": "22061F", "soot_g": soot.0 + (soot.1 - soot.0) * f]))
            l.append(poll(t + 0.6, ["cmd": "015C", "oil_c": 20 + 70 * f]))
            l.append(poll(t + 0.9, ["cmd": "0105", "coolant_c": 50 + 42 * f]))
        }
        return l
    }

    func testAccumulatorRangesSpeedAndSoot() {
        let s = TripSummary.from(steadyTrip())
        XCTAssertEqual(s.distanceKm, 10, accuracy: 0.1)
        XCTAssertEqual(s.avgSpeedKmh!, 60, accuracy: 0.5)
        XCTAssertEqual(s.oilStartC, 20)
        XCTAssertEqual(s.oilMinC, 20)
        XCTAssertEqual(s.oilMaxC!, 90, accuracy: 0.01)
        XCTAssertEqual(s.coolantMinC, 50)
        XCTAssertEqual(s.coolantMaxC!, 92, accuracy: 0.01)
        XCTAssertEqual(s.accumSootG!, -0.5, accuracy: 0.001)
        XCTAssertEqual(s.accumKm!, 10, accuracy: 0.1)
        XCTAssertEqual(s.accumMin!, 10, accuracy: 0.05)
    }

    /// До пуска (зажигание включено) блок отвечает на `015C` нулём — «−40 °C» не должно попасть в диапазон.
    func testTemperaturesOnlyWithEngineRunning() {
        var l: [[String: Any]] = [poll(0, ["cmd": "010C", "rpm": 0]), poll(0.5, ["cmd": "015C", "oil_c": -40]),
                                  poll(1, ["cmd": "0105", "coolant_c": -40])]
        l += steadyTrip().map { j -> [String: Any] in var o = j; o["mono"] = (o["mono"] as! Double) + 5; return o }
        l.insert(poll(4, ["cmd": "010C", "rpm": 700]), at: 3)
        let s = TripSummary.from(l)
        XCTAssertEqual(s.oilMinC, 20)
        XCTAssertEqual(s.oilStartC, 20)
        XCTAssertEqual(s.coolantMinC, 50)
    }

    /// Стоянка (перерыв в опросе больше 10 мин) в длительность не входит: средняя скорость честная.
    func testParkingGapNotCounted() {
        var l = steadyTrip(minutes: 10)
        let second = steadyTrip(minutes: 10).map { j -> [String: Any] in
            var o = j; o["mono"] = (o["mono"] as! Double) + 7200; return o
        }
        l += second
        let s = TripSummary.from(l)
        XCTAssertEqual(s.durationSeconds / 60, 20, accuracy: 0.1)
        XCTAssertEqual(s.avgSpeedKmh!, 60, accuracy: 0.5)
    }

    /// Участок для сравнения заканчивается в начале активной регенерации.
    func testAccumFreezesAtActiveRegen() {
        var l = steadyTrip(minutes: 10, soot: (20, 21))
        l.append(poll(601, ["cmd": "018B", "regen_read": "active", "regen_confirmed": "active"]))
        for i in 1...300 {
            l.append(poll(601 + Double(i) * 2, ["cmd": "010D", "speed_kmh": 60]))
            l.append(poll(601.3 + Double(i) * 2, ["cmd": "22061F", "soot_g": 21 - Double(i) * 0.05]))
        }
        let s = TripSummary.from(l)
        XCTAssertTrue(s.activeRegen)
        XCTAssertEqual(s.accumSootG!, 1, accuracy: 0.001)
        XCTAssertEqual(s.accumKm!, 10, accuracy: 0.1)
        XCTAssertEqual(s.accumMin!, 10, accuracy: 0.1)
        XCTAssertEqual(s.sootEnd!, 6, accuracy: 0.001)
    }

    func testSummaryLineRoundTrip() throws {
        let s = TripSummary.from(steadyTrip())
        let data = try JSONSerialization.data(withJSONObject: s.jsonLine)
        let j = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let back = try XCTUnwrap(TripSummary(summaryLine: j))
        XCTAssertEqual(back.distanceKm, s.distanceKm)
        XCTAssertEqual(back.oilMaxC!, s.oilMaxC!, accuracy: 0.05)
        XCTAssertEqual(back.coolantMinC, s.coolantMinC)
        XCTAssertEqual(back.accumSootG!, s.accumSootG!, accuracy: 0.001)
        XCTAssertEqual(back.avgSpeedKmh!, s.avgSpeedKmh!, accuracy: 0.5)
        // Сводка старого формата (без duration_s) — не годится, файл пересчитывается из журнала.
        XCTAssertNil(TripSummary(summaryLine: ["event": "trip_summary", "distance_km": 5]))
        XCTAssertNil(TripSummary(summaryLine: ["event": "trip_summary", "duration_s": 60, "trip_fields": 1]))
    }

    private func record(_ id: String, km: Double, minutes: Double, soot: Double, oilStart: Double, active: Bool = false) -> TripRecord {
        var s = TripSummary()
        s.polls = 10
        s.start = "2026-11-21T10:00:00.000+03:00"
        s.end = "2026-11-21T11:00:00.000+03:00"
        s.distanceKm = km
        s.durationSeconds = minutes * 60
        s.accumKm = km
        s.accumMin = minutes
        s.accumSootG = soot
        s.oilStartC = oilStart
        s.activeRegen = active
        return TripRecord(id: id, summary: s)!
    }

    /// Числа 20–21.11: две поездки по трассе и две городские.
    func testCompareGroupsWeighted() {
        let trips = [record("a", km: 51.6, minutes: 41, soot: -0.70, oilStart: 20),
                     record("b", km: 50.1, minutes: 51, soot: -0.40, oilStart: 43),
                     record("c", km: 13.9, minutes: 88, soot: 1.27, oilStart: 4),
                     record("d", km: 15.3, minutes: 119, soot: 1.63, oilStart: 4)]
        let r = TripCompare.compare(trips)
        XCTAssertEqual(r.trips, 4)
        // Средняя: a 75,5 (от 60), b 58,9 (48–60), c 9,5 и d 7,7 км/ч (до 20).
        XCTAssertEqual(r.bySpeed[0].trips, 2)
        XCTAssertEqual(r.bySpeed[0].per100km!, 9.93, accuracy: 0.01)
        XCTAssertEqual(r.bySpeed[2].trips, 1)
        XCTAssertEqual(r.bySpeed[3].trips, 1)
        XCTAssertNil(r.bySpeed[1].per100km)
        XCTAssertNil(r.exhaust, "без времени горячего выхлопа скорости по выхлопу не считаются")
    }

    func testCompareSkipsShortPartBeforeActiveAndTinyGroups() {
        let r = TripCompare.compare([record("a", km: 5, minutes: 6, soot: 0.2, oilStart: 80, active: true),
                                     record("b", km: 0.5, minutes: 20, soot: 0.3, oilStart: 80)])
        XCTAssertEqual(r.activeRegens, 1)
        XCTAssertEqual(r.trips, 1)
        XCTAssertNil(r.bySpeed[0].per100km, "меньше 1 км — сажа на 100 км не считается")
    }

    /// Холостой ход и скорости по выхлопу: сажа задана точно как 0,9 г/ч при холодном и −2,9 г/ч при горячем.
    func testIdleGroupsAndExhaustRates() {
        var trips: [TripRecord] = []
        for i in 0..<12 {
            let run = Double(20 + i * 5), hot = i.isMultiple(of: 2) ? run * 0.6 : run * 0.05
            let soot = 0.9 * (run - hot) / 60 - 2.9 * hot / 60
            var t = record("t\(i)", km: run * (i.isMultiple(of: 2) ? 1.1 : 0.2), minutes: run, soot: soot, oilStart: 50)
            t.runMin = run; t.hotExhaustMin = hot; t.idleMin = i.isMultiple(of: 2) ? run * 0.05 : run * 0.5
            trips.append(t)
        }
        let r = TripCompare.compare(trips)
        let e = try! XCTUnwrap(r.exhaust)
        XCTAssertEqual(e.coolGramsPerHour, 0.9, accuracy: 1e-6)
        XCTAssertEqual(e.hotGramsPerHour, -2.9, accuracy: 1e-6)
        XCTAssertEqual(e.trips, 12)
        XCTAssertEqual(r.byIdle[0].trips, 6)
        XCTAssertEqual(r.byIdle[2].trips, 6)
        XCTAssertLessThan(r.byIdle[0].per100km!, 0)
        XCTAssertGreaterThan(r.byIdle[2].per100km!, 0)
        // Меньше 10 поездок — не считается.
        XCTAssertNil(TripCompare.compare(Array(trips.prefix(9))).exhaust)
    }

    /// Сводка копит время работы, холостого хода и горячего выхлопа (первый датчик от 350 °C), до активной регенерации.
    func testAccumulatorIdleAndHotExhaust() {
        var acc = TripAccumulator()
        func poll(_ mono: Double, _ extra: [String: Any]) {
            acc.add(["event": "poll", "mono": mono, "ts": "2026-12-06T10:00:00.000+03:00"].merging(extra) { a, _ in a })
        }
        poll(0, ["rpm": 800.0])
        poll(2, ["speed_kmh": 0.0])               // 2 с: на месте
        poll(4, ["egt_c": ["1": 360.0, "3": 300.0]]) // 2 с: на месте, уже горячий
        poll(6, ["speed_kmh": 50.0])              // 2 с: едем, горячий
        poll(30, ["rpm": 900.0])                  // перерыв 24 с — не считается
        poll(32, ["regen_confirmed": "active"])   // 2 с: едем, горячий; дальше прожиг — не считается
        poll(34, ["speed_kmh": 0.0])
        let s = acc.summary
        XCTAssertEqual(s.runSeconds, 8)
        XCTAssertEqual(s.idleSeconds, 2 + 2 - 0, "на месте — пока последняя скорость 0")
        XCTAssertEqual(s.hotExhaustSeconds, 6)
        let line = s.jsonLine
        XCTAssertEqual(line["hot_exhaust_s"] as? Double, 6)
        XCTAssertEqual(TripSummary(summaryLine: line)?.idleSeconds, 4)
    }

    func testSeriesBucketsBandsAndSegments() {
        var l = steadyTrip(minutes: 4)
        for i in 0..<30 { l.append(poll(60 + Double(i) * 2, ["cmd": "018B", "regen_read": "passive", "regen_confirmed": "passive"])) }
        let later = steadyTrip(minutes: 2).map { j -> [String: Any] in
            var o = j; o["mono"] = (o["mono"] as! Double) + 3600; return o
        }
        let s = TripSeries.build(l + later)
        XCTAssertEqual(s.points.first?.segment, 0)
        XCTAssertEqual(s.points.last?.segment, 1, "после стоянки — новый участок линии")
        XCTAssertEqual(s.bands.count, 1)
        XCTAssertEqual(s.bands[0].active, false)
        XCTAssertEqual(s.bands[0].end.timeIntervalSince(s.bands[0].start), 60, accuracy: 0.1)
        XCTAssertNotNil(s.points[0].soot)
        XCTAssertNotNil(s.points[0].oil)
    }

    /// Проверки дома с эмулятором на Mac — не поездки: узнаются по службе Apple в `gatt_profile`.
    func testEmulatorSessionIsNotATrip() throws {
        var l = steadyTrip()
        l.insert(["event": "gatt_profile", "mono": 999.0, "ts": "2026-11-21T09:59:59.000+03:00",
                  "services": [["service": "180A"], ["service": "D0611E78-BBB4-4591-A5F8-487910AE4366"]]], at: 0)
        let s = TripSummary.from(l)
        XCTAssertTrue(s.emulator)
        XCTAssertNil(TripRecord(id: "e", summary: s))
        let j = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: s.jsonLine)) as! [String: Any]
        XCTAssertEqual(TripSummary(summaryLine: j)?.emulator, true)
        XCTAssertFalse(TripSummary.from(steadyTrip()).emulator)
    }

    func testStoreAndIDs() {
        XCTAssertEqual(TripStore.tripID(fileName: "probe-20261121-192208-regen.jsonl.gz"), "probe-20261121-192208")
        XCTAssertEqual(TripStore.tripID(fileName: "probe-20261121-192208.jsonl"), "probe-20261121-192208")
        var f = TripStore.File()
        TripStore.upsert(record("x", km: 1, minutes: 5, soot: 0, oilStart: 10), in: &f)
        TripStore.upsert(record("x", km: 2, minutes: 5, soot: 0, oilStart: 10), in: &f)
        f.skipped = ["y"]
        let back = TripStore.decode(TripStore.encode(f))
        XCTAssertEqual(back.trips.count, 1)
        XCTAssertEqual(back.trips[0].distanceKm, 2)
        XCTAssertTrue(TripStore.known("y", in: back))
        XCTAssertEqual(TripStore.decode(Data("мусор".utf8)), TripStore.File())
        var old = back; old.version = 1
        XCTAssertEqual(TripStore.decode(TripStore.encode(old)).trips.count, 0, "старая версия списка — пересобрать")
    }
}
