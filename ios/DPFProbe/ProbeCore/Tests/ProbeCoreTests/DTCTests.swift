import XCTest
@testable import ProbeCore

final class DTCTests: XCTestCase {
    /// Буква — по двум старшим битам: P, C, B, U (SAE J2012).
    func testCodeLetters() {
        XCTAssertEqual(DTC.code(0x04, 0x01), "P0401")
        XCTAssertEqual(DTC.code(0x24, 0x63), "P2463")
        XCTAssertEqual(DTC.code(0x40, 0x34), "C0034")
        XCTAssertEqual(DTC.code(0x9A, 0x01), "B1A01")
        XCTAssertEqual(DTC.code(0xC0, 0x46), "U0046")
        XCTAssertEqual(DTC.code(0xF0, 0x03), "U3003")
    }

    /// Коды из отчёта ThinkCar этой машины (11.06.2026) в формате UDS: код3 + состояние.
    func testUDSResponseLikeThinkCarReport() {
        let payload: [UInt8] = [0x59, 0x02, 0xFF,
                                0x9A, 0x01, 0x12, 0x2F,   // B1A01-12, активна
                                0x9D, 0x98, 0x01, 0x28,   // B1D98-01, сохранена
                                0xF0, 0x03, 0x16, 0x08]   // U3003-16
        let dtcs = DTC.parseUDS(payload)
        XCTAssertEqual(dtcs?.map(\.display), ["B1A01-12", "B1D98-01", "U3003-16"])
        XCTAssertEqual(dtcs?[0].isActive, true)
        XCTAssertEqual(dtcs?[0].isConfirmed, true)
        XCTAssertEqual(dtcs?[1].isActive, false)
        XCTAssertEqual(dtcs?[1].isConfirmed, true)
    }

    /// Номер ошибки для стирания одной: обратно к тем же 3 байтам, что пришли от блока.
    func testUDSNumberRoundTrip() {
        let p: [UInt8] = [0x59, 0x02, 0xFF, 0x9A, 0x01, 0x12, 0x2F, 0xF0, 0x03, 0x16, 0x08, 0x40, 0x34, 0x1C, 0x08]
        let d = DTC.parseUDS(p)!
        XCTAssertEqual(d[0].udsNumber, [0x9A, 0x01, 0x12])
        XCTAssertEqual(d[1].udsNumber, [0xF0, 0x03, 0x16])
        XCTAssertEqual(d[2].udsNumber, [0x40, 0x34, 0x1C])
        XCTAssertNil(DTC(code: "P2463").udsNumber)   // OBD без типа — по одной не стираем
    }

    func testUDSNoCodesAndGarbage() {
        XCTAssertEqual(DTC.parseUDS([0x59, 0x02, 0xFF]), [])           // ошибок нет
        XCTAssertNil(DTC.parseUDS([0x7F, 0x19, 0x31]))                  // отказ блока
        XCTAssertNil(DTC.parseUDS([0x59, 0x02, 0xFF, 0x9A, 0x01]))      // обрезанный ответ
    }

    /// OBD по CAN: первый байт — число кодов.
    func testOBDWithCount() {
        XCTAssertEqual(DTC.parseOBD([0x02, 0x04, 0x01, 0x24, 0x63]).map(\.code), ["P0401", "P2463"])
        XCTAssertEqual(DTC.parseOBD([0x00]), [])
        XCTAssertEqual(DTC.parseOBD([0x04, 0x01, 0x00, 0x00]).map(\.code), ["P0401"])   // без числа, пустая пара
        XCTAssertNil(DTC.parseOBD([0x04, 0x01]).first?.failureType)
    }

    /// 0101: лампа и число ошибок двигателя.
    func testEngineMILStatus() {
        XCTAssertEqual(EngineMILStatus(data: [0x81, 0x07, 0xE5, 0x00]), EngineMILStatus(data: [0x81]))
        XCTAssertEqual(EngineMILStatus(data: [0x81])?.milOn, true)
        XCTAssertEqual(EngineMILStatus(data: [0x81])?.codeCount, 1)
        XCTAssertEqual(EngineMILStatus(data: [0x02])?.milOn, false)
        XCTAssertEqual(EngineMILStatus(data: [0x02])?.codeCount, 2)
        XCTAssertNil(EngineMILStatus(data: []))
    }

    /// Номер детали JLR — ASCII; VIN в журнал не пишем.
    func testIdentification() {
        let part: [UInt8] = [0x62, 0xF1, 0x13] + Array("HPLA-14F041-AB".utf8) + [0x00, 0x00]
        XCTAssertEqual(ModuleIdentification.text(part, did: 0xF113), "HPLA-14F041-AB")
        XCTAssertNil(ModuleIdentification.text(part, did: 0xF188))                      // не тот DID
        XCTAssertNil(ModuleIdentification.text([0x62, 0xF1, 0x97, 0x01, 0x02], did: 0xF197))   // непечатное
        let vin: [UInt8] = [0x49, 0x02, 0x01] + Array("SALWA2AB1CD234567".utf8)
        XCTAssertEqual(ModuleIdentification.vin(vin), "SALWA2AB1CD234567")
        XCTAssertTrue(ModuleIdentification.looksLikeVIN("SALWA2AB1CD234567"))
        XCTAssertFalse(ModuleIdentification.looksLikeVIN("HPLA-14F041-AB"))
    }

    /// Таблица блоков: адреса из перехвата Car Scanner, без повторов, ответ = запрос + 8.
    func testModuleCatalog() {
        let all = ModuleCatalog.all
        XCTAssertEqual(all.count, 65)
        XCTAssertEqual(Set(all.map(\.request)).count, all.count)
        XCTAssertEqual(all.first?.requestHex, "7E0")
        XCTAssertEqual(ModuleCatalog.module(request: 0x726)?.responseHex, "72E")
        XCTAssertEqual(ModuleCatalog.module(request: 0x737)?.name(russian: true), "Подушки безопасности (RCM)")
        XCTAssertEqual(ModuleCatalog.module(request: 0x795)?.name(russian: false), "Rear differential")
    }

    /// Экран «Ошибки» может прочитать VIN и идентификацию блока; серийный номер и стирание — нет.
    func testErrorScanPolicy() {
        for c in ["0902", "22F113", "22F188", "22F197", "1902AF", "03", "ATCRA72E", "ATFCSD300005"] {
            XCTAssertEqual(ErrorScanPolicy.check(c), .allowed(c), c)
        }
        for c in ["22F18C", "22F190", "04", "14FFFFFF", "3E00", "1003"] {
            if case .allowed = ErrorScanPolicy.check(c) { XCTFail("должна быть отклонена: \(c)") }
        }
        // В опросе VIN и идентификаторы по-прежнему запрещены.
        if case .allowed = AppCommandPolicy.check("0902") { XCTFail("0902 в опросе") }
        if case .allowed = AppCommandPolicy.check("22F113") { } else { XCTFail("F113 — не F18x/F19x, общий список его пропускает") }
    }

    /// Стирание — только отдельным путём и только двумя командами; общий список и экран чтения его не пропускают.
    func testClearCodesPolicy() {
        XCTAssertEqual(ClearCodesPolicy.check("04"), .allowed("04"))
        XCTAssertEqual(ClearCodesPolicy.check("14 FF FF FF"), .allowed("14FFFFFF"))
        XCTAssertEqual(ClearCodesPolicy.check("1902AF"), .allowed("1902AF"))
        XCTAssertEqual(ClearCodesPolicy.check("149A0112"), .allowed("149A0112"))   // одна ошибка B1A01-12
        for c in ["14", "14FF00", "14FFFF", "1401", "149A01", "149A011200", "2E0101", "3101FF00", "1003", "2701"] {
            if case .allowed = ClearCodesPolicy.check(c) { XCTFail("должна быть отклонена: \(c)") }
        }
        for c in ["04", "14FFFFFF"] {
            if case .allowed = CommandSafety.check(c) { XCTFail("общий список пропустил стирание: \(c)") }
            if case .allowed = ErrorScanPolicy.check(c) { XCTFail("чтение пропустило стирание: \(c)") }
        }
    }
}
