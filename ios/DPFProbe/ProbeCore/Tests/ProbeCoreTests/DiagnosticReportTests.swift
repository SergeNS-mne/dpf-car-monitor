import XCTest
@testable import ProbeCore

final class DiagnosticReportTests: XCTestCase {
    private func module(_ r: UInt16, _ codes: [DTC], answered: Bool = true) -> DiagnosticReport.Module {
        DiagnosticReport.Module(info: ModuleCatalog.module(request: r)!, answered: answered, dtcs: codes)
    }

    /// Расшифровки типа неисправности совпадают со смыслом отчёта ThinkCar этой машины (11.06.2026).
    func testFailureTypesLikeThinkCar() {
        XCTAssertEqual(FailureType.text(0x12, russian: true), "замыкание на плюс АКБ")
        XCTAssertEqual(FailureType.text(0x01, russian: true), "общая электрическая неисправность")
        XCTAssertEqual(FailureType.text(0x11, russian: true), "замыкание на массу")
        XCTAssertEqual(FailureType.text(0x81, russian: true), "получены недостоверные данные по шине")
        XCTAssertEqual(FailureType.text(0x16, russian: true), "напряжение ниже порога")
        XCTAssertEqual(FailureType.text(0x88, russian: false), "bus off")
        XCTAssertNil(FailureType.text(0xEE, russian: true))
    }

    func testCountsAndComparison() {
        let bcm1 = DTC(code: "B1030", failureType: 0x01, status: 0x09)
        let bcm2 = DTC(code: "U3003", failureType: 0x16, status: 0x08)
        let abs1 = DTC(code: "C0034", failureType: 0x1C, status: 0x08)
        let before = DiagnosticReport(modules: [module(0x726, [bcm2]), module(0x760, [abs1]), module(0x795, [], answered: false)])
        let now = DiagnosticReport(modules: [module(0x726, [bcm1, bcm2]), module(0x760, []), module(0x720, [])])
        XCTAssertEqual(now.codeCount, 2)
        XCTAssertEqual(now.modulesWithCodes.count, 1)
        XCTAssertEqual(now.answeredModules.count, 3)
        XCTAssertEqual(now.cleanModules.count, 2)
        let c = now.changes(since: before)
        XCTAssertEqual(c?.new, 1)    // B1030-01
        XCTAssertEqual(c?.gone, 1)   // C0034-1C
        XCTAssertNil(now.changes(since: nil))
    }

    /// Коды OBD двигателя, которые блок уже показал своим чтением, второй раз не считаются.
    func testOBDNotDoubleCounted() {
        var r = DiagnosticReport(modules: [module(0x7E0, [DTC(code: "P2463", failureType: 0x00, status: 0x08)])])
        r.engineOBD.answered = true
        r.engineOBD.stored = [DTC(code: "P2463"), DTC(code: "P0401")]
        XCTAssertEqual(r.extraOBD.map(\.code), ["P0401"])
        XCTAssertEqual(r.codeCount, 2)
    }

    /// После стирания значок показывает только то, что осталось: вернувшиеся коды.
    func testCurrentCountAfterClearing() {
        var r = DiagnosticReport(modules: [module(0x726, [DTC(code: "U3003", failureType: 0x16), DTC(code: "B1030", failureType: 0x01)]),
                                           module(0x760, [DTC(code: "C0034", failureType: 0x1C)])])
        XCTAssertEqual(r.currentCodeCount, 3)
        r.modules[0].clearedAt = Date(); r.modules[0].returnedAfterClear = []
        XCTAssertEqual(r.currentCodeCount, 1)
        r.modules[1].clearedAt = Date(); r.modules[1].returnedAfterClear = [DTC(code: "C0034", failureType: 0x1C)]
        XCTAssertEqual(r.currentCodeCount, 1)
        XCTAssertEqual(r.codeCount, 3)   // в истории — сколько было до стирания
        XCTAssertTrue(r.wasCleared)
    }

    /// Стирание по одной: стёртый код не вернулся — считается стёртым; остальные — «осталось».
    func testSingleClearCounts() {
        let a = DTC(code: "B1030", failureType: 0x01), b = DTC(code: "B1034", failureType: 0x01)
        var r = DiagnosticReport(modules: [module(0x726, [a, b])])
        r.modules[0].clearedAt = Date()
        r.modules[0].clearTargets = [b.display]
        r.modules[0].returnedAfterClear = [a]          // при повторном чтении остался только a
        XCTAssertTrue(r.modules[0].wasErased(b))
        XCTAssertFalse(r.modules[0].wasErased(a))
        XCTAssertEqual(r.erasedCount, 1)
        XCTAssertEqual(r.currentCodeCount, 1)
        XCTAssertNil(r.modules[0].singleClearUnsupported)
    }

    /// Текущая ошибка двигателя (OBD, без типа) после удаления вернулась с типом (UDS) — это «вернулась», не «удалена».
    func testLiveFaultReturnedWithFailureType() {
        var m = DiagnosticReport.Module(info: ModuleCatalog.module(request: 0x7E0)!, answered: true, dtcs: [DTC(code: "P2463")])
        m.clearedAt = Date()
        m.returnedAfterClear = [DTC(code: "P2463", failureType: 0x00, status: 0x2F)]
        XCTAssertEqual(m.clearOutcome(DTC(code: "P2463")), .failed(.stillPresent))
    }

    /// Код удалили в прошлом отчёте, а новая диагностика снова его нашла — «появилась снова» с датой удаления.
    func testReappearedOnNextScan() {
        let a = DTC(code: "B1030", failureType: 0x01)
        var old = DiagnosticReport(date: Date(timeIntervalSinceNow: -86400), modules: [module(0x726, [a])])
        let at = Date(timeIntervalSinceNow: -86000)
        old.modules[0].clearedAt = at
        old.modules[0].returnedAfterClear = []
        var new = DiagnosticReport(modules: [module(0x726, [a]), module(0x760, [DTC(code: "C0034", failureType: 0x1C)])])
        new.markReappeared(history: [old])
        XCTAssertEqual(new.modules[0].clearOutcome(a), .reappeared(at))
        XCTAssertNil(new.modules[1].reappearedAfter)
        XCTAssertEqual(new.reappearedCount, 1)
        XCTAssertFalse(new.clearAttempted)
    }

    /// Три исхода в одном блоке: удалён, вернулся, не удалён (блок отказал по одной).
    func testClearOutcomes() {
        let a = DTC(code: "B1A01", failureType: 0x12), b = DTC(code: "B1D98", failureType: 0x01), c = DTC(code: "B1D9F", failureType: 0x11)
        var r = DiagnosticReport(modules: [module(0x754, [a, b, c])])
        r.modules[0].clearedAt = Date()
        r.modules[0].clearTargets = [a.display, b.display]
        r.modules[0].returnedAfterClear = [a, c]       // a вернулся, b удалён, c не трогали успешно
        r.modules[0].clearFailures = [c.display: .singleUnsupported]
        XCTAssertEqual(r.modules[0].clearOutcome(b), .erased)
        XCTAssertEqual(r.modules[0].clearOutcome(a), .failed(.stillPresent))
        XCTAssertEqual(r.modules[0].clearOutcome(c), .failed(.singleUnsupported))
        XCTAssertTrue(r.modules[0].outcomeCounts == (1, 2, 0))
        XCTAssertEqual(r.erasedCount, 1)
        XCTAssertEqual(r.failedCount, 2)
        XCTAssertTrue(r.clearAttempted)
        // Старый отчёт без новых полей читается.
        // Поле убирается из разобранного JSON (порядок ключей в тексте JSON не постоянный — замена строки была хрупкой).
        var obj = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
        var mods = obj["modules"] as! [[String: Any]]
        XCTAssertNotNil(mods[0].removeValue(forKey: "clearFailures"))
        obj["modules"] = mods
        let old = try! JSONSerialization.data(withJSONObject: obj)
        XCTAssertNil(try? JSONDecoder().decode(DiagnosticReport.self, from: old).modules[0].clearFailures?.count)
    }

    /// Игнорируемые коды не входят в красное число; старый отчёт без поля express читается.
    func testIgnoringAndOldReports() throws {
        let r = DiagnosticReport(modules: [module(0x726, [DTC(code: "U3003", failureType: 0x16), DTC(code: "B1030", failureType: 0x01)])])
        XCTAssertEqual(r.currentCodeCount(ignoring: ["B1030"]), 1)
        XCTAssertEqual(r.currentCodeCount(ignoring: []), 2)
        var json = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        json = json.replacingOccurrences(of: ",\"express\":null", with: "")
        XCTAssertNil(try JSONDecoder().decode(DiagnosticReport.self, from: Data(json.utf8)).express)
    }

    func testVehicleNameFromVIN() {
        XCTAssertEqual(DiagnosticReport.vehicleName(vin: "SALWA2AB1CD234567"), "Range Rover Sport")
        XCTAssertEqual(DiagnosticReport.vehicleName(vin: "SALGA2AB1CD234567"), "Range Rover")
        XCTAssertNil(DiagnosticReport.vehicleName(vin: "WVWZZZ1KZ6W000001"))
        XCTAssertNil(DiagnosticReport.vehicleName(vin: nil))
    }

    func testRoundTripStorage() throws {
        var r = DiagnosticReport(vin: "SALWA2AB1CD234567",
                                 modules: [module(0x726, [DTC(code: "B1A01", failureType: 0x12, status: 0x2F)])])
        r.snapshot.sootGrams = 9.2
        r.note = "после замены датчика"
        let data = try JSONEncoder().encode([r])
        let back = try JSONDecoder().decode([DiagnosticReport].self, from: data)
        XCTAssertEqual(back, [r])
    }
}

final class VINDecoderTests: XCTestCase {
    private let today = Date(timeIntervalSince1970: 1_795_000_000)   // ноябрь 2026

    /// Формат как у этой машины (VIN вымышленный): SALW… + 10-й знак H — Range Rover Sport L494 2017, как в ThinkCar.
    func testRangeRoverSport() {
        let i = VINDecoder.decode("SALWA2AB1HA234567", now: today)
        XCTAssertEqual(i?.make, "Land Rover")
        XCTAssertEqual(i?.modelLine, "Range Rover Sport (L494)")
        XCTAssertEqual(i?.modelYear, 2017)
        XCTAssertEqual(i?.countryRU, "Великобритания")
        XCTAssertEqual(i?.serial, "234567")
    }

    /// 2017: двигатель — 8-й знак (K — 3.0 V6 дизель, как у этой машины), коробка — 7-й (F — ZF 8HP); VIN вымышленный.
    func testEngineAndGearbox2017() {
        let i = VINDecoder.decode("SALWA2FK7HA234567", now: today)
        XCTAssertEqual(i?.engineRU, "3.0 V6 турбодизель (TDV6/SDV6, 306DT)")
        XCTAssertEqual(i?.transmissionRU, "автомат ZF 8HP, 8 ступеней")
        XCTAssertEqual(i?.bodyRU, "5-дверный универсал")
        XCTAssertEqual(i?.plantRU, "Солихалл, Великобритания")
    }

    /// 2014–2016: двигатель — 7-й знак, коробка — 8-й. 2018+ и неизвестные знаки — не расшифровываем.
    func testEngineEarlyAndLate() {
        XCTAssertEqual(VINDecoder.decode("SALWA2KF7GA234567", now: today)?.engineRU, "3.0 V6 турбодизель (TDV6/SDV6, 306DT)")
        XCTAssertEqual(VINDecoder.decode("SALWA2KF7GA234567", now: today)?.transmissionRU, "автомат ZF 8HP, 8 ступеней")
        XCTAssertEqual(VINDecoder.decode("SALWA2EF7FA234567", now: today)?.engineRU, "5.0 V8 бензин с компрессором (AJ133)")
        XCTAssertNil(VINDecoder.decode("SALWA2RY7LA234567", now: today)?.engineRU)   // 2020 — другая схема
        XCTAssertNil(VINDecoder.decode("SALWA2AB1HA234567", now: today)?.engineRU)   // неизвестный знак
    }

    /// Раскрывающийся список «каждый знак»: 2017 — коробка в 7-м, двигатель в 8-м; все 17 знаков покрыты.
    func testPartsBreakdown() {
        let p = VINDecoder.decode("SALWA2FK7HA234567", now: today)!.parts
        XCTAssertEqual(p.map(\.chars).joined(), "SALWA2FK7HA234567")
        XCTAssertEqual(p.first { $0.positions == "8" }?.labelRU, "Двигатель")
        XCTAssertEqual(p.first { $0.positions == "7" }?.labelRU, "Коробка")
        XCTAssertEqual(p.first { $0.positions == "10" }?.valueRU, "2017")
        XCTAssertEqual(p.first { $0.positions == "1–3" }?.labelRU, "Марка")
        XCTAssertNil(p.first { $0.positions == "5" }?.valueRU)
        let early = VINDecoder.decode("SALWA2KF7GA234567", now: today)!.parts
        XCTAssertEqual(early.map(\.positions), ["1–3", "4", "5", "6", "7", "8", "9", "10", "11", "12–17"])
        XCTAssertEqual(early.first { $0.positions == "7" }?.labelRU, "Двигатель")
    }

    func testRangeRoverAndUnknown() {
        XCTAssertEqual(VINDecoder.decode("SALGA2AB1FA234567", now: today)?.modelLine, "Range Rover (L405)")
        let other = VINDecoder.decode("WVWZZZ1KZ6W000001", now: today)
        XCTAssertNil(other?.make)
        XCTAssertNil(other?.model)
        XCTAssertEqual(other?.countryRU, "Германия")
        XCTAssertNil(VINDecoder.decode("SALWA2AB1", now: today))
        XCTAssertNil(VINDecoder.decode(nil, now: today))
    }

    /// Буквы года повторяются через 30 лет: «будущий» год переносится в прошлый цикл.
    func testYearCycle() {
        XCTAssertEqual(VINDecoder.decode("SALWA2AB1TA234567", now: today)?.modelYear, 2026)
        XCTAssertEqual(VINDecoder.decode("SALWA2AB1YA234567", now: today)?.modelYear, 2000)
    }
}

final class DTCDescriptionsTests: XCTestCase {
    func testKnownAndUnknown() {
        XCTAssertEqual(DTCDescriptions.text("P2463", russian: true), "Сажевый фильтр: избыточное накопление сажи")
        XCTAssertEqual(DTCDescriptions.text("p0401", russian: false), "Exhaust gas recirculation flow insufficient detected")
        XCTAssertEqual(DTCDescriptions.text("U3003", russian: true), "Напряжение аккумуляторной батареи")
        XCTAssertNil(DTCDescriptions.text("B1A01", russian: true))   // заводской JLR — нет в таблице
    }
}
