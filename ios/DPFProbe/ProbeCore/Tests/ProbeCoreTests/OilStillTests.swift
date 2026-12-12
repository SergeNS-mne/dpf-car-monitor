import XCTest
@testable import ProbeCore

/// Отсчёт стоянки для уровня масла по счётчику пробега ЭБУ (22.11.2026: замер в 11:48 не приняли — остановку накануне
/// приложение не видело, хотя машина не ехала).
final class OilStillTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testUnchangedKmMeansStandingSincePreviousRead() {
        let prev = (km: 441.92, at: t0)
        let now = t0.addingTimeInterval(15 * 3600)
        // Приложение увидело «скорость 0» только что — отсчёт переносится на прошлое чтение счётчика.
        let s = OilLevelReading.stillSince(current: now, km: 441.925, previous: prev, speedKmh: 0, rpm: 657, now: now)
        XCTAssertEqual(s, t0)
        XCTAssertTrue(OilLevelReading.isSettled(speedKmh: 0, rpm: 657, stillSince: s, engineRunS: 600, now: now))
        XCTAssertEqual(OilLevelReading.stillSince(current: nil, km: 441.92, previous: prev, speedKmh: 0, rpm: 657, now: now), t0)
    }

    func testMovedWhileNotWatchingRestartsCount() {
        let stop = t0, read = t0.addingTimeInterval(2)   // остановка, сразу чтение счётчика
        let now = t0.addingTimeInterval(1800)             // пауза для Car Scanner, машина ехала
        let s = OilLevelReading.stillSince(current: stop, km: 452.0, previous: (km: 442.0, at: read), speedKmh: 0, rpm: 700, now: now)
        XCTAssertEqual(s, now)
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: 0, rpm: 700, stillSince: s, engineRunS: 600, now: now))
    }

    func testStopAfterLastReadIsKept() {
        // Прочитали на ходу, потом остановились (приложение это видело), утром счётчик больше — доехали до места.
        let read = t0, stop = t0.addingTimeInterval(200), now = t0.addingTimeInterval(40_000)
        XCTAssertEqual(OilLevelReading.stillSince(current: stop, km: 442.43, previous: (km: 441.92, at: read),
                                                  speedKmh: 0, rpm: 650, now: now), stop)
    }

    func testMovingOrNoHistoryKeepsCurrent() {
        XCTAssertNil(OilLevelReading.stillSince(current: nil, km: 10, previous: (km: 10, at: t0), speedKmh: 30, rpm: 1500, now: t0))
        XCTAssertNil(OilLevelReading.stillSince(current: nil, km: 10, previous: nil, speedKmh: 0, rpm: 650, now: t0))
    }

    /// 22.11.2026: через ~2 с после пуска — 142 мм вместо 117–121. Замер — только после 30 с работы двигателя
    /// и только на работающем двигателе.
    func testEngineMustRunBeforeLevelCounts() {
        let stood = t0, now = t0.addingTimeInterval(3600)
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: 0, rpm: 900, stillSince: stood, engineRunS: 2, now: now))
        XCTAssertTrue(OilLevelReading.isTooEarly(speedKmh: 0, rpm: 900, stillSince: stood, engineRunS: 2, now: now))
        XCTAssertTrue(OilLevelReading.isSettled(speedKmh: 0, rpm: 660, stillSince: stood, engineRunS: 30, now: now))
        XCTAssertFalse(OilLevelReading.isTooEarly(speedKmh: 0, rpm: 660, stillSince: stood, engineRunS: 30, now: now))
        // Зажигание включено, двигатель не работает — масло стекло в поддон, уровень не обычный.
        XCTAssertFalse(OilLevelReading.isSettled(speedKmh: 0, rpm: 0, stillSince: stood, engineRunS: nil, now: now))
        XCTAssertFalse(OilLevelReading.isTooEarly(speedKmh: 0, rpm: 0, stillSince: stood, engineRunS: nil, now: now))
    }

    func testStartupArtifactsOf22NovAreRecognised() {
        let a = ISO8601DateFormatter().date(from: "2026-11-22T09:44:02Z")!
        let b = ISO8601DateFormatter().date(from: "2026-11-22T10:29:22Z")!
        let good = ISO8601DateFormatter().date(from: "2026-11-22T10:12:20Z")!
        XCTAssertTrue(OilLevelReading.isStartupArtifact22Nov(levelMM: 142, date: a))
        XCTAssertTrue(OilLevelReading.isStartupArtifact22Nov(levelMM: 142, date: b))
        XCTAssertFalse(OilLevelReading.isStartupArtifact22Nov(levelMM: 120, date: good))
        XCTAssertFalse(OilLevelReading.isStartupArtifact22Nov(levelMM: 142, date: a.addingTimeInterval(86_400)))
    }
}

/// Последнее ТО: рынок машины (по умолчанию Россия, 13 000), расчёт без вопросов, ручной ввод — запасной (12.12.2026).
final class OilServiceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRussiaDefaultMatchesOwnersServiceRecord() {
        // Машина владельца 22.11.2026: счётчик 10 782 при 164 890 км, ТО по документам — 162 671 км.
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 10_782, odometerKm: 164_890, now: now)
        XCTAssertEqual(OilService.intervalKm(s, market: .russia), 13_000)
        XCTAssertEqual(OilService.sinceServiceKm(s, market: .russia, remainingKm: 10_782, odometerKm: 164_890), 2_218)
        XCTAssertEqual(OilService.serviceOdometerKm(s, market: .russia, remainingKm: 10_782, odometerKm: 164_890), 162_672)
    }

    func testFriendsCarOwnInterval() {
        // Знакомый 12.12: до ТО 7 124, свой интервал 7 000; по расчёту — ТО на 65 618 км.
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 7_124, odometerKm: 71_494, now: now)
        XCTAssertEqual(OilService.serviceOdometerKm(s, market: .russia, remainingKm: 7_124, odometerKm: 71_494), 65_618)
        XCTAssertEqual(OilService.ownRemainingKm(s, market: .russia, ownIntervalKm: 7_000, remainingKm: 7_124, odometerKm: 71_494), 1_124)
        XCTAssertNil(OilService.ownRemainingKm(s, market: .russia, ownIntervalKm: nil, remainingKm: 7_124, odometerKm: 71_494))
    }

    func testWestMarketUses26000() {
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 9_000, odometerKm: 71_400, now: now)
        XCTAssertEqual(OilService.sinceServiceKm(s, market: .west, remainingKm: 9_000, odometerKm: 71_400), 17_000)
        XCTAssertEqual(OilService.serviceOdometerKm(s, market: .west, remainingKm: 9_000, odometerKm: 71_400), 54_400)
        XCTAssertFalse(OilService.shouldSwitchToWest(s, market: .west))
    }

    func testCounterAbove13000SwitchesTo26000() {
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 21_400, odometerKm: 71_400, now: now)
        XCTAssertTrue(OilService.shouldSwitchToWest(s, market: .russia))
        XCTAssertEqual(OilService.intervalKm(s, market: .russia), 26_000, "считается по 26 000 и до переключения")
        XCTAssertEqual(OilService.serviceOdometerKm(s, market: .russia, remainingKm: 21_400, odometerKm: 71_400), 66_800)
        // Дальше счётчик ниже 13 000 — интервал остаётся 26 000 (запомнен наибольший).
        _ = OilService.update(&s, remainingKm: 12_000, odometerKm: 80_800, now: now)
        XCTAssertEqual(OilService.intervalKm(s, market: .west), 26_000)
        XCTAssertEqual(OilService.sinceServiceKm(s, market: .west, remainingKm: 12_000, odometerKm: 80_800), 14_000)
    }

    func testAbove26000Uses34000AndAbove34000Unknown() {
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 30_000, odometerKm: 10_000, now: now)
        XCTAssertEqual(OilService.intervalKm(s, market: .west), 34_000)
        var u = OilService.State()
        _ = OilService.update(&u, remainingKm: 40_000, odometerKm: 10_000, now: now)
        XCTAssertNil(OilService.intervalKm(u, market: .west))
        XCTAssertNil(OilService.sinceServiceKm(u, market: .west, remainingKm: 40_000, odometerKm: 10_000))
    }

    func testManualEntryOverridesAndResetReturnsToCounter() {
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 120, odometerKm: 175_550, now: now)
        OilService.enter(&s, odometerKm: 162_000, date: nil, now: now)
        XCTAssertEqual(OilService.sinceServiceKm(s, market: .russia, remainingKm: 120, odometerKm: 175_550), 13_550)
        XCTAssertEqual(OilService.serviceOdometerKm(s, market: .russia, remainingKm: 120, odometerKm: 175_550), 162_000)
        // Новое ТО в сервисе: ручная запись про прошлое ТО — отменяется, снова расчёт по счётчику.
        XCTAssertEqual(OilService.update(&s, remainingKm: 12_995, odometerKm: 175_560, now: now), .reset)
        XCTAssertNil(s.last)
        XCTAssertEqual(OilService.serviceOdometerKm(s, market: .russia, remainingKm: 12_995, odometerKm: 175_560), 175_555)
        OilService.enter(&s, odometerKm: 175_552, date: now, now: now)
        OilService.clearManual(&s)
        XCTAssertNil(s.last)
    }

    func testEntryChecks() {
        XCTAssertEqual(OilService.problem(odometerKm: nil, currentOdometerKm: 71_400), .empty)
        XCTAssertEqual(OilService.problem(odometerKm: 0, currentOdometerKm: 71_400), .empty)
        XCTAssertEqual(OilService.problem(odometerKm: 74_000, currentOdometerKm: 71_400), .aboveOdometer(71_400))
        XCTAssertNil(OilService.problem(odometerKm: 64_980, currentOdometerKm: 71_400))
        XCTAssertNil(OilService.problem(odometerKm: 64_980, currentOdometerKm: nil), "одометр неизвестен — не проверяем")
    }

    func testShortenedByCarFromFirstReading() {
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 10_782, odometerKm: 164_890, now: now)
        XCTAssertNil(OilService.shortenedKm(s, remainingKm: 10_769, odometerKm: 164_903), "идут вместе — сокращения нет")
        // Проехали 1 000 км, а счётчик ушёл на 1 800 — машина сократила интервал на 800.
        XCTAssertEqual(OilService.shortenedKm(s, remainingKm: 8_982, odometerKm: 165_890), 800)
        _ = OilService.update(&s, remainingKm: 12_995, odometerKm: 166_000, now: now)
        XCTAssertNil(OilService.shortenedKm(s, remainingKm: 12_900, odometerKm: 166_095), "после сброса отсчёт заново")
    }

    func testOldSavedStatesDecode() throws {
        let v18 = #"{"intervalKm":13000,"lastRemainingKm":7124,"serviceOdometerKm":65618}"#
        let a = try JSONDecoder().decode(OilService.State.self, from: Data(v18.utf8))
        XCTAssertNil(a.last)
        XCTAssertEqual(a.peakRemainingKm, 7_124)
        let v19 = #"{"lastRemainingKm":7124,"past":[],"last":{"odometerKm":64980,"savedAt":0}}"#
        let b = try JSONDecoder().decode(OilService.State.self, from: Data(v19.utf8))
        XCTAssertEqual(b.last?.odometerKm, 64_980, "ручная запись сборки 19 сохраняется")
    }
}

/// Уровень масла при пуске (24.11.2026).
final class OilStartLevelTests: XCTestCase {
    func testOnlyObservedStartWithinFifteenSeconds() {
        // 24.11 13:31: зажигание включено минуту, пуск — 144 мм через 1 с.
        XCTAssertTrue(OilStartLevel.isStartReading(engineOffSeenBeforeStart: true, engineRunS: 1))
        // 12:25: приложение подключилось к уже работающему двигателю — 120 мм, это не уровень при пуске.
        XCTAssertFalse(OilStartLevel.isStartReading(engineOffSeenBeforeStart: false, engineRunS: 1))
        // Через 31 с масло уже разнесено (122 мм).
        XCTAssertFalse(OilStartLevel.isStartReading(engineOffSeenBeforeStart: true, engineRunS: 31))
        XCTAssertFalse(OilStartLevel.isStartReading(engineOffSeenBeforeStart: true, engineRunS: nil))
    }
}
