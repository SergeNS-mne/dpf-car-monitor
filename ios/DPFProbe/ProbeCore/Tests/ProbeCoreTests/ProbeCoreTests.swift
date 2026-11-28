import XCTest
@testable import ProbeCore

final class ELMAssemblerTests: XCTestCase {
    func testResponseSplitAcrossNotifications() {
        var a = ELMFrameAssembler()
        XCTAssertEqual(a.append(Data("41 0C".utf8)), [])
        XCTAssertEqual(a.append(Data(" 1A F8\r".utf8)), [])
        XCTAssertEqual(a.append(Data("\r>".utf8)), ["41 0C 1A F8\r\r"])
        XCTAssertEqual(a.pending, "")
    }

    func testTwoResponsesInOneNotification() {
        var a = ELMFrameAssembler()
        XCTAssertEqual(a.append(Data("OK\r>ELM327 v2.2\r>".utf8)), ["OK\r", "ELM327 v2.2\r"])
    }

    func testOverflowIsBounded() {
        var a = ELMFrameAssembler(maxPendingBytes: 10)
        _ = a.append(Data(String(repeating: "A", count: 50).utf8))
        XCTAssertEqual(a.pending, "")
        XCTAssertEqual(a.overflowCount, 1)
    }

    func testNullBytesIgnored() {
        var a = ELMFrameAssembler()
        XCTAssertEqual(a.append(Data([0x4F, 0x4B, 0x00, 0x0D, 0x3E])), ["OK\r"])
    }
}

final class ELMParserTests: XCTestCase {
    func testEchoRemoved() {
        let r = ELMParser.parse(raw: "010C\r41 0C 1A F8\r\r", command: "010C")
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(r.lines, ["41 0C 1A F8"])
    }

    func testSearchingLineDropped() {
        let r = ELMParser.parse(raw: "SEARCHING...\r410C0BB8\r", command: "010C")
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(r.lines, ["410C0BB8"])
    }

    func testStatuses() {
        XCTAssertEqual(ELMParser.parse(raw: "NO DATA\r", command: "010C").status, .noData)
        XCTAssertEqual(ELMParser.parse(raw: "STOPPED\r", command: "010C").status, .stopped)
        XCTAssertEqual(ELMParser.parse(raw: "?\r", command: "ATXX").status, .unknownCommand)
        XCTAssertEqual(ELMParser.parse(raw: "SEARCHING...\rUNABLE TO CONNECT\r", command: "0100").status, .unableToConnect)
        XCTAssertEqual(ELMParser.parse(raw: "BUS INIT: ...ERROR\r", command: "0100").status, .busInitError)
        XCTAssertEqual(ELMParser.parse(raw: "CAN ERROR\r", command: "0100").status, .canError)
        XCTAssertEqual(ELMParser.parse(raw: "\r\r", command: "010C").status, .empty)
    }
}

final class OBDTests: XCTestCase {
    func testRPMDecode() {
        let data = OBD.positiveData(lines: ["41 0C 1A F8"], request: [0x01, 0x0C])
        XCTAssertEqual(data, [0x1A, 0xF8])
        XCTAssertEqual(OBD.rpm(data!), 1726)
    }

    func testWrongPIDNotAccepted() {
        XCTAssertNil(OBD.positiveData(lines: ["41 0D 32"], request: [0x01, 0x0C]))
    }

    func testRequestBytesDropsCountDigit() {
        XCTAssertEqual(OBD.requestBytes("010C1"), [0x01, 0x0C])
        XCTAssertEqual(OBD.requestBytes("22 F1 90"), [0x22, 0xF1, 0x90])
    }

    func testMultiFrameReadByIdentifier() {
        // «00A» = 10 байт всего; три последних «00» во втором кадре — заполнитель и должны быть отрезаны.
        let lines = ["00A", "0: 62 F1 90 41 42 43", "1: 44 45 46 47 00 00 00"]
        let data = OBD.positiveData(lines: lines, request: [0x22, 0xF1, 0x90])
        XCTAssertEqual(data, [0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47])
    }

    func testMultiFrameRejectsBrokenSequences() {
        let good = ["009", "0:418B73006B03", "1:45026C00000000"]
        XCTAssertEqual(OBD.assembleMultiFrame(good), [0x41, 0x8B, 0x73, 0x00, 0x6B, 0x03, 0x45, 0x02, 0x6C])
        // Пропущен кадр, перепутан порядок, повтор «0:», нет строки длины, длина не сходится, лишний кадр, обрезанный кадр.
        let broken: [[String]] = [
            ["011", "0:418B73006B03", "2:45026C00000000"],
            ["00D", "1:45026C00000000", "0:418B73006B03"],
            ["009", "0:418B73006B03", "0:418B73006B03"],
            ["0:418B73006B03", "1:45026C00000000"],
            ["020", "0:418B73006B03", "1:45026C00000000"],
            ["006", "0:418B73006B03", "1:45026C00000000"],
            ["009", "0:418B73006B03", "1:45026C00000000", "2:00000000000000"],
            ["009", "0:418B73006B03", "1:45026C"],
            ["009", "009", "0:418B73006B03", "1:45026C00000000"],
            ["009", "0:418B73006B03", "NO DATA", "1:45026C00000000"],
        ]
        for lines in broken {
            XCTAssertNil(OBD.assembleMultiFrame(lines), "\(lines)")
            XCTAssertNil(OBD.positiveData(lines: lines, request: [0x01, 0x8B]), "\(lines)")
        }
    }

    func testNegativeResponse() {
        XCTAssertEqual(OBD.negativeCode(lines: ["7F 22 31"], service: 0x22), 0x31)
        XCTAssertNil(OBD.positiveData(lines: ["7F 22 31"], request: [0x22, 0x12, 0x34]))
    }

    func testMultipleECUResponders() {
        // Два ЭБУ ответили на 0100: берём первый подходящий, оба видны в payloads.
        let lines = ["41 00 BE 3E B8 11", "41 00 80 00 00 01"]
        XCTAssertEqual(OBD.payloads(lines).count, 2)
        XCTAssertEqual(OBD.positiveData(lines: lines, request: [0x01, 0x00]), [0xBE, 0x3E, 0xB8, 0x11])
    }
}

final class CommandSafetyTests: XCTestCase {
    func testAllowed() {
        for c in ["010C", "01 0c", "010C1", "0100", "0902", "22F190", "22 1234 5678", "ATI", "ATRV", "ate0", "ATSH7E0", "ATSH18DA10F1"] {
            if case .rejected(let why) = CommandSafety.check(c) { XCTFail("должна быть разрешена: \(c) — \(why)") }
        }
    }

    func testRejected() {
        let dangerous = [
            "04",          // сброс ошибок
            "14FFFFFF",    // сброс ошибок UDS
            "2E123401",    // запись по идентификатору
            "3101FF00",    // запуск процедуры (в т.ч. регенерации)
            "2F123403",    // управление исполнительными механизмами
            "1003",        // смена диагностической сессии
            "2701",        // доступ безопасности
            "ATZ", "ATD", "ATSP6", "ATPP0CSV00", "ATWS", "ATLP",
            "STSLEEP", "",
            "22F1", "0", "01",
        ]
        for c in dangerous {
            if case .allowed = CommandSafety.check(c) { XCTFail("должна быть отклонена: \(c)") }
        }
    }
}

final class GapTrackerTests: XCTestCase {
    func testGapCounting() {
        var g = GapTracker(threshold: 6)
        let t0 = Date(timeIntervalSince1970: 0)
        XCTAssertNil(g.recordSuccess(at: t0))
        XCTAssertNil(g.recordSuccess(at: t0.addingTimeInterval(2)))
        XCTAssertEqual(g.recordSuccess(at: t0.addingTimeInterval(32)), 30)
        XCTAssertEqual(g.gapCount, 1)
        XCTAssertEqual(g.maxGap, 30)
    }

    func testNewSessionDoesNotCountDowntime() {
        var g = GapTracker(threshold: 6)
        let t0 = Date(timeIntervalSince1970: 0)
        _ = g.recordSuccess(at: t0)
        g.startNewSession()
        XCTAssertNil(g.recordSuccess(at: t0.addingTimeInterval(120)))
        XCTAssertEqual(g.gapCount, 0)
    }
}

final class IdentifierRedactionTests: XCTestCase {
    func testIdentifierRequests() {
        for c in ["0902", "09 0A", "0904", "22F190", "22 F1 8C", "22F19E", "22061FF190"] {
            XCTAssertTrue(IdentifierRedaction.isIdentifierRequest(c), c)
        }
    }

    func testIdentifierResponses() {
        XCTAssertTrue(IdentifierRedaction.looksLikeIdentifierResponse("014\r0:490201314A34\r1:47..."))
        XCTAssertTrue(IdentifierRedaction.looksLikeIdentifierResponse("62F190314A34"))
        XCTAssertTrue(IdentifierRedaction.looksLikeIdentifierResponse("62 F1 8C 01 02"))
        XCTAssertFalse(IdentifierRedaction.looksLikeIdentifierResponse("410C0BB8"))
        XCTAssertFalse(IdentifierRedaction.looksLikeIdentifierResponse("62061F00F7"))
        XCTAssertFalse(IdentifierRedaction.looksLikeIdentifierResponse("418B730061027301AD"))
    }

    func testOrdinaryRequests() {
        for c in ["010C", "018B", "22061F", "221E69", "22F1A0", "22F17F", "ATI", "ATSH7E0", ""] {
            XCTAssertFalse(IdentifierRedaction.isIdentifierRequest(c), c)
        }
    }
}

final class AppCommandPolicyTests: XCTestCase {
    func testAppRejectsIdentifiers() {
        for c in ["0902", "090A", "0904", "22F190", "22F18C", "22061FF190"] {
            if case .allowed = AppCommandPolicy.check(c) { XCTFail("приложение не должно отправлять: \(c)") }
        }
    }

    func testAppAllowsDPFSet() {
        for c in ["ATSH7E0", "018B", "22061F", "010C", "ATE0", "ATS0", "ATH0", "ATI", "ATRV"] {
            if case .rejected(let why) = AppCommandPolicy.check(c) { XCTFail("\(c): \(why)") }
        }
    }

    func testAppStillRejectsUnsafe() {
        for c in ["04", "3101FF00", "ATZ", "ATSP0"] {
            if case .allowed = AppCommandPolicy.check(c) { XCTFail(c) }
        }
    }
}
