import Foundation
import XCTest
@testable import ProbeCore

/// Тот же набор примеров, что проверяет Python (`mac-lab/test_shared_safety_cases.py`):
/// белые списки Swift и Python не должны расходиться.
final class SharedSafetyCasesTests: XCTestCase {
    private struct Cases: Decodable {
        let allowed: [String]
        let rejected: [String]
    }

    private func loadCases() throws -> Cases {
        // …/ios/DPFProbe/ProbeCore/Tests/ProbeCoreTests/этот_файл → корень проекта на 5 уровней выше.
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // ProbeCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // ProbeCore
            .deletingLastPathComponent()   // DPFProbe
            .deletingLastPathComponent()   // ios
            .deletingLastPathComponent()   // корень проекта
            .appendingPathComponent("shared/command_safety_cases.json")
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
    }

    func testSharedCases() throws {
        let cases = try loadCases()
        XCTAssertGreaterThan(cases.allowed.count, 10)
        XCTAssertGreaterThan(cases.rejected.count, 10)
        for c in cases.allowed {
            if case .rejected(let why) = CommandSafety.check(c) { XCTFail("должна быть разрешена: \(c) — \(why)") }
        }
        for c in cases.rejected {
            if case .allowed = CommandSafety.check(c) { XCTFail("должна быть отклонена: \(c)") }
        }
    }
}
