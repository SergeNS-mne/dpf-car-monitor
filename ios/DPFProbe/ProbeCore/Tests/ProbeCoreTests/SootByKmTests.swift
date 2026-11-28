import XCTest
@testable import ProbeCore

final class SootByKmTests: XCTestCase {
    private func ts(_ t: Double, day: Int = 27) -> String {
        let h = Int(t) / 3600, m = Int(t) / 60 % 60, s = Int(t) % 60
        return String(format: "2026-11-%02dT%02d:%02d:%02d.000+03:00", day, 10 + h, m, s)
    }
    private func soot(_ t: Double, _ g: Double, day: Int = 27) -> [String: Any] {
        ["event": "poll", "cmd": "22061F", "soot_g": g, "ts": ts(t, day: day)]
    }
    private func km(_ t: Double, _ v: Double, day: Int = 27) -> [String: Any] {
        ["event": "km_since_regen", "km": v, "ts": ts(t, day: day)]
    }
    private func regen(_ t: Double, _ s: String, day: Int = 27) -> [String: Any] {
        ["event": "poll", "cmd": "018B", "regen_confirmed": s, "ts": ts(t, day: day)]
    }

    func testAppendResetsOnCounterDropAndSkipsRepeats() {
        var p: [SootByKm.Point] = []
        let d = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(SootByKm.append(&p, km: 790, grams: 12.8, at: d))
        XCTAssertFalse(SootByKm.append(&p, km: 790, grams: 12.8, at: d.addingTimeInterval(30)))
        SootByKm.append(&p, km: 800, grams: 13.0, at: d.addingTimeInterval(60))
        SootByKm.append(&p, km: 0.4, grams: 3.0, at: d.addingTimeInterval(900))   // после прожига
        XCTAssertEqual(p.map(\.km), [0.4])
    }

    func testBuilderPairsKmWithRecentSoot() {
        var b = SootByKm.Builder()
        b.addTrip([soot(0, 4.5), km(10, 100), soot(20, 4.6), km(40, 101.5),
                   km(300, 103)])   // сажа старше 90 с — точки нет
        XCTAssertEqual(b.points.map(\.km), [100, 101.5])
        XCTAssertEqual(b.points.map(\.grams), [4.5, 4.6])
    }

    /// 27.11: во время активной счётчик падал 801 → 317 → 0 — эти чтения не точки; после прожига — новый цикл.
    func testBuilderKeepsOnlyCycleAfterRegen() {
        var b = SootByKm.Builder()
        b.addTrip([soot(0, 12.9), km(5, 800), regen(10, "active"), soot(20, 7.3), km(25, 317), km(30, 0),
                   regen(40, "inactive"), soot(50, 3.0), km(55, 0.4), soot(80, 3.1), km(85, 2.4)])
        b.addTrip([soot(0, 3.4, day: 28), km(5, 20, day: 28)])
        XCTAssertEqual(b.points.map(\.km), [0.4, 2.4, 20])
    }

    func testBuilderIgnoresEmulatorSession() {
        var b = SootByKm.Builder()
        b.addTrip([soot(0, 5.0), km(5, 10)])
        b.addTrip([["event": "ble_connected", "adapter": RegenHistoryPolicy.emulatorAdapterName, "mono": 1.0, "ts": ts(0, day: 28)],
                   soot(1, 9.0, day: 28), km(2, 0, day: 28)])
        XCTAssertEqual(b.points.map(\.km), [10])
    }

    func testMergeBackfillWithStored() {
        let d = Date(timeIntervalSince1970: 1000)
        let old = [SootByKm.Point(date: d, km: 1, grams: 3.0), SootByKm.Point(date: d + 60, km: 5, grams: 3.2)]
        let stored = [SootByKm.Point(date: d + 60, km: 5, grams: 3.2), SootByKm.Point(date: d + 90, km: 6, grams: 3.3)]
        XCTAssertEqual(SootByKm.merge(backfill: old, stored: stored).map(\.km), [1, 5, 6])
        XCTAssertEqual(SootByKm.merge(backfill: old, stored: []).map(\.km), [1, 5])
        // Журнал из прошлого цикла (счётчик больше) к новому циклу не пристраивается.
        let other = [SootByKm.Point(date: d - 600, km: 790, grams: 12.8)]
        XCTAssertEqual(SootByKm.merge(backfill: other, stored: stored).map(\.km), [5, 6])
    }

    func testRelevantLinesFilterBeforeParsing() {
        let text = """
        {"event":"poll","cmd":"010C","rpm":800}
        {"event":"poll","cmd":"22061F","soot_g":4.5}
        {"event":"km_since_regen","km":12}

        """
        XCTAssertEqual(SootByKm.relevantLines(Data(text.utf8)).count, 2)
    }
}
