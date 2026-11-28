import XCTest
@testable import ProbeCore

final class BoardVoltageTests: XCTestCase {
    func testParseRealAdapterReplies() {
        // Настоящие ответы vLinker на ATRV из журналов 18.11 и 19.11.2026.
        XCTAssertEqual(BoardVoltage.parse("12.6V\r\r"), 12.6)
        XCTAssertEqual(BoardVoltage.parse("12.8V\r\r"), 12.8)
        XCTAssertEqual(BoardVoltage.parse("ATRV\r14.2V\r\r"), 14.2)   // с эхом команды
        XCTAssertEqual(BoardVoltage.parse("14,1 V"), 14.1)
        XCTAssertNil(BoardVoltage.parse("?\r\r"))
        XCTAssertNil(BoardVoltage.parse("0.3V"))                     // неправдоподобно
        XCTAssertNil(BoardVoltage.parse("NO DATA"))
    }

    func testEngineRunningLevels() {
        XCTAssertEqual(VoltageNorms.level(11.5, engineRunning: true), .lowCritical)   // генератор не заряжает
        XCTAssertEqual(VoltageNorms.level(12.2, engineRunning: true), .lowAttention)
        XCTAssertEqual(VoltageNorms.level(12.6, engineRunning: true), .normal)         // «умная» зарядка: нижняя граница JLR
        XCTAssertEqual(VoltageNorms.level(14.0, engineRunning: true), .normal)         // аварийный режим JLR — фиксированные 14 В
        XCTAssertEqual(VoltageNorms.level(15.0, engineRunning: true), .normal)
        XCTAssertEqual(VoltageNorms.level(15.3, engineRunning: true), .highAttention)
        XCTAssertEqual(VoltageNorms.level(15.8, engineRunning: true), .highCritical)
    }

    func testEngineOffLevels() {
        XCTAssertEqual(VoltageNorms.level(12.6, engineRunning: false), .normal)        // заряжен
        XCTAssertEqual(VoltageNorms.level(12.1, engineRunning: false), .lowAttention)
        XCTAssertEqual(VoltageNorms.level(11.5, engineRunning: false), .lowCritical)
        XCTAssertTrue(VoltageNorms.isEngineRunning(rpm: 750))
        XCTAssertFalse(VoltageNorms.isEngineRunning(rpm: 0))
        XCTAssertFalse(VoltageNorms.isEngineRunning(rpm: nil))
    }
}
