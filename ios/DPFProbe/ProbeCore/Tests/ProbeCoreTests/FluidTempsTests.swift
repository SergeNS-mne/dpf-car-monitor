import XCTest
@testable import ProbeCore

final class FluidTempsTests: XCTestCase {
    func testStandardTemps() {
        // 0105: 0x86 = 134 → 94 °C (снимок Car Scanner 13.11: ОЖ 94); 015C: 0x93 = 147 → 107 °C (масло 107).
        XCTAssertEqual(FluidTemps.standard([0x86]), 94)
        XCTAssertEqual(FluidTemps.standard([0x93]), 107)
        XCTAssertNil(FluidTemps.standard([]))
        XCTAssertNil(FluidTemps.standard([0x00]), "A = 0 (−40 °C) — блок ещё не готов (24.11: до пуска и в первые секунды)")
        let reply = ELMParser.parse(raw: "41055C\r\r", command: "0105")
        XCTAssertEqual(OBD.positiveData(lines: reply.lines, request: [0x01, 0x05]), [0x5C])
    }

    func testTransmissionOnlyOneByteDecoded() {
        XCTAssertEqual(FluidTemps.transmission([0x6C]), 68)        // 108 − 40
        XCTAssertNil(FluidTemps.transmission([0x01, 0x10]))         // другой длины — не угадываем
        let reply = ELMParser.parse(raw: "621E696C\r\r", command: "221E69")
        XCTAssertEqual(OBD.positiveData(lines: reply.lines, request: [0x22, 0x1E, 0x69]), [0x6C])
    }

    /// Настоящие ответы коробки из поездки 19.11.2026 (probe-20261119-123130.jsonl), сверены с Car Scanner.
    func testTransmissionRealReplies_2026_11_19() {
        for (raw, celsius) in [("621E692F\r\r", 7.0), ("621E6946\r\r", 30.0), ("621E6949\r\r", 33.0)] {
            let reply = ELMParser.parse(raw: raw, command: "221E69")
            let data = OBD.positiveData(lines: reply.lines, request: [0x22, 0x1E, 0x69])
            XCTAssertEqual(data.flatMap(FluidTemps.transmission), celsius, raw)
        }
        XCTAssertTrue(FluidTemps.transmissionFormulaVerified)       // сверено — плитка с цветом и «нормой»
        XCTAssertEqual(FluidNorms.level(.transmission, 7), .cold)    // холодная коробка — голубая
    }

    func testOilLevels() {
        XCTAssertEqual(FluidNorms.level(.oil, 60), .cold)
        XCTAssertEqual(FluidNorms.level(.oil, 110), .normal)       // трасса 150+ км/ч у владельца
        XCTAssertEqual(FluidNorms.level(.oil, 115), .normal)
        XCTAssertEqual(FluidNorms.level(.oil, 122), .attention)
        XCTAssertEqual(FluidNorms.level(.oil, 131), .overheat)
        XCTAssertNil(FluidNorms.level(.oil, 215))                  // 0xFF − 40: сбой датчика
        XCTAssertEqual(FluidNorms.level(.oil, 175), .overheat)      // выше всех порогов — перегрев, а не «нет данных»
    }

    func testCoolantAndTransmissionLevels() {
        XCTAssertEqual(FluidNorms.level(.coolant, 70), .cold)
        XCTAssertEqual(FluidNorms.level(.coolant, 94), .normal)
        XCTAssertEqual(FluidNorms.level(.coolant, 110), .attention)
        XCTAssertEqual(FluidNorms.level(.coolant, 116), .overheat)
        XCTAssertEqual(FluidNorms.level(.transmission, 30), .cold)
        XCTAssertEqual(FluidNorms.level(.transmission, 68), .normal)
        XCTAssertEqual(FluidNorms.level(.transmission, 105), .attention)
        XCTAssertEqual(FluidNorms.level(.transmission, 121), .overheat)
    }
}

final class PollPlanTests: XCTestCase {
    func testEngineAndGearboxInOneCycle() {
        let plan = PollPlan(commands: ["ATSH7E0", "018B", "22061F", "0105", "015C", "ATSH7E1", "221E69", "atrv"])
        XCTAssertEqual(plan.setup, ["ATRV"])
        var header: String? = nil
        XCTAssertEqual(plan.commandsForOneCycle(currentHeader: &header),
                       ["ATSH7E0", "018B", "22061F", "0105", "015C", "ATSH7E1", "221E69"])
        // Следующий круг снова начинается с двигателя.
        XCTAssertEqual(plan.commandsForOneCycle(currentHeader: &header).first, "ATSH7E0")
        XCTAssertEqual(header, "ATSH7E1")
    }

    func testSingleHeaderSentOnce() {
        let plan = PollPlan(commands: ["ATSH7E0", "018B", "010C"])
        var header: String? = nil
        _ = plan.commandsForOneCycle(currentHeader: &header)
        XCTAssertEqual(plan.commandsForOneCycle(currentHeader: &header), ["018B", "010C"])
    }

    func testTrailingHeaderDropped() {
        XCTAssertEqual(PollPlan(commands: ["018B", "ATSH7E1"]).cycle, [.request("018B")])
    }

    func testNewCommandsPassAppPolicy() {
        for c in ["0105", "015C", "ATSH7E1", "221E69"] {
            XCTAssertEqual(AppCommandPolicy.check(c), .allowed(c), c)
        }
    }
}
