import XCTest
@testable import ProbeCore

final class SuspensionStartTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func point(_ min: Double, _ p: [Double], _ hf: Int, _ hr: Int, still: Bool = true) -> SuspensionPoint {
        SuspensionPoint(date: t0.addingTimeInterval(min * 60), springs: p, heightFront: hf, heightRear: hr, rideMode: 1, still: still)
    }

    func testChangesOverParking() {
        let before = point(0, [204, 197, 203, 197], 93, 118)
        let start = point(14 * 60, [196, 197, 199, 197], 90, 121)
        let s = SuspensionStartSample(date: start.date, before: before, atStart: start,
                                      standingMin: SuspensionStart.standingMinutes(before: before, start: start.date),
                                      engineRunS: nil, settleS: 30)
        XCTAssertEqual(s.standingMin, 840)
        XCTAssertEqual(s.heightChange.front, -3)
        XCTAssertEqual(s.heightChange.rear, 3)
        XCTAssertEqual(s.springChange!, [-8, 0, -4, 0])
        let f = SuspensionStart.logFields(s)
        XCTAssertEqual(f["springs_change"] as? [Int], [-8, 0, -4, 0])
        XCTAssertEqual(f["engine_run_s"] as? Int, -1)
        XCTAssertEqual(f["before_still"] as? Bool, true)
    }

    func testNoBeforeOrStale() {
        let start = point(0, [200, 200, 200, 200], 92, 118)
        XCTAssertNil(SuspensionStart.standingMinutes(before: nil, start: start.date))
        XCTAssertNil(SuspensionStart.standingMinutes(before: point(10, [1, 1, 1, 1], 1, 1), start: start.date), "замер позже пуска")
        XCTAssertNil(SuspensionStart.standingMinutes(before: point(-8 * 24 * 60, [1, 1, 1, 1], 1, 1), start: start.date), "старше недели")
        let s = SuspensionStartSample(date: start.date, before: nil, atStart: start, standingMin: nil, engineRunS: 5, settleS: nil)
        XCTAssertNil(s.springChange)
        XCTAssertNil(s.heightChange.front)
        XCTAssertNil(SuspensionStart.logFields(s)["height_front_change"])
    }

    func testSettleSeconds() {
        // Кузов поднимается: 85 → 89 → 92 → 92 (перед), зад стоит.
        let rising: [(s: Double, front: Int, rear: Int)] = [(8, 85, 121), (18, 89, 120), (28, 92, 118), (38, 92, 118)]
        XCTAssertEqual(SuspensionStart.settleSeconds(rising), 28)
        // Просадки не было: высота с первого замера на месте.
        XCTAssertEqual(SuspensionStart.settleSeconds([(9, 92, 118), (19, 93, 118)]), 9)
        // Так и не успокоилась или замер один.
        XCTAssertNil(SuspensionStart.settleSeconds([(9, 80, 125), (19, 84, 122), (29, 88, 120)]))
        XCTAssertNil(SuspensionStart.settleSeconds([(9, 92, 118)]))
    }

    /// 26.11: iOS разбудила приложение на уже заведённой машине — замер после стоянки всё равно засчитывается,
    /// а переподключение в дороге — нет.
    func testRunningConnect() {
        let connected = t0.addingTimeInterval(3600)
        let parkedLong = point(0, [200, 200, 200, 200], 93, 118)
        let justNow = SuspensionPoint(date: connected.addingTimeInterval(-60), springs: [200, 200, 200, 200],
                                      heightFront: 93, heightRear: 118, rideMode: 1, still: false)
        XCTAssertTrue(SuspensionStart.acceptsRunningConnect(before: parkedLong, connectedAt: connected, now: connected.addingTimeInterval(5)))
        XCTAssertFalse(SuspensionStart.acceptsRunningConnect(before: parkedLong, connectedAt: connected, now: connected.addingTimeInterval(45)),
                       "позже 30 с от подключения")
        XCTAssertFalse(SuspensionStart.acceptsRunningConnect(before: justNow, connectedAt: connected, now: connected.addingTimeInterval(5)),
                       "минуту назад ехали — переподключение в дороге")
        XCTAssertFalse(SuspensionStart.acceptsRunningConnect(before: nil, connectedAt: connected, now: connected))
        var s = SuspensionStartSample(date: connected, before: parkedLong, atStart: parkedLong, standingMin: 60, engineRunS: nil, settleS: 9)
        s.runningAtConnect = true
        XCTAssertEqual(SuspensionStart.logFields(s)["running_at_connect"] as? Bool, true)
        let back = try! JSONDecoder().decode(SuspensionStartSample.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    func testPointFromSnapshot() {
        var h = HealthSnapshot()
        XCTAssertNil(SuspensionPoint(snapshot: h, date: t0, speedKmh: 0))
        h.springsRaw = [214, 187, .nan, 210]
        XCTAssertNil(SuspensionPoint(snapshot: h, date: t0, speedKmh: 0), "не все стойки прочитаны")
        h.springsRaw = [214, 187, 197, 210]; h.heightFront = 100; h.heightRear = 114; h.rideMode = 1
        let p = SuspensionPoint(snapshot: h, date: t0, speedKmh: 40)!
        XCTAssertFalse(p.still)
        XCTAssertEqual(p.heightFront, 100)
        let back = try! JSONDecoder().decode(SuspensionPoint.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }
}
