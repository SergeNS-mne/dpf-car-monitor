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

/// Сервисный интервал: данные машины 21–22.11.2026 и пробег последнего ТО по документам сервиса (162 671 км).
final class OilServiceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testBaselineMatchesServiceRecord() {
        var s = OilService.State()
        XCTAssertEqual(OilService.update(&s, remainingKm: 10_782, odometerKm: 164_890, now: now), .baseline)
        XCTAssertEqual(s.serviceOdometerKm, 162_672, "по документам сервиса — 162 671 км")
        XCTAssertEqual(OilService.sinceServiceKm(s, remainingKm: 10_782, odometerKm: 164_890), 2_218)
        // Дальше счётчик и одометр идут вместе — сокращения нет.
        XCTAssertEqual(OilService.update(&s, remainingKm: 10_769, odometerKm: 164_903, now: now), .none)
        XCTAssertNil(OilService.shortenedKm(s, remainingKm: 10_769, odometerKm: 164_903))
        XCTAssertEqual(OilService.sinceServiceKm(s, remainingKm: 10_769, odometerKm: 164_903), 2_231)
    }

    func testResetAtServiceIsDetected() {
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 120, odometerKm: 175_550, now: now)
        let later = now.addingTimeInterval(86_400)
        XCTAssertEqual(OilService.update(&s, remainingKm: 12_995, odometerKm: 175_560, now: later), .reset)
        XCTAssertEqual(s.serviceOdometerKm, 175_555)
        XCTAssertEqual(s.serviceDate, later)
        XCTAssertEqual(s.intervalKm, 13_000)
    }

    func testShortenedByCarIsShown() {
        var s = OilService.State()
        _ = OilService.update(&s, remainingKm: 10_782, odometerKm: 164_890, now: now)
        // Проехали 1 000 км, а счётчик ушёл на 1 800 — машина сократила интервал на 800.
        XCTAssertEqual(OilService.shortenedKm(s, remainingKm: 8_982, odometerKm: 165_890), 800)
        XCTAssertEqual(OilService.sinceServiceKm(s, remainingKm: 8_982, odometerKm: 165_890), 3_218, "по одометру — настоящий пробег")
    }

    func testWithoutOdometerUsesCounter() {
        let s = OilService.State()
        XCTAssertEqual(OilService.sinceServiceKm(s, remainingKm: 10_766, odometerKm: nil), 2_234)
        XCTAssertNil(OilService.sinceServiceKm(s, remainingKm: nil, odometerKm: nil))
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
