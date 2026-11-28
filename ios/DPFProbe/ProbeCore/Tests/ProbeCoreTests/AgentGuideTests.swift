import XCTest
@testable import ProbeCore

/// Инструкция для ИИ-агента обязана описывать всё, что пишет приложение. Тест падает, если добавили столбец,
/// команду опроса, команду «Состояния» или событие журнала, а в README_FOR_AI.md о них ни слова.
final class AgentGuideTests: XCTestCase {
    private var template: String { AgentGuide.template() ?? "" }

    /// Исходники приложения (ios/DPFProbe/DPFProbe) — рядом с пакетом.
    private func appSources() throws -> String {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()   // Tests/ProbeCoreTests
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DPFProbe")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty, "не нашлись исходники приложения: \(dir.path)")
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }

    private func matches(_ pattern: String, in text: String) -> Set<String> {
        let re = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        return Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })
    }

    func testRenderFillsEveryPlaceholder() {
        XCTAssertFalse(template.isEmpty, "README_FOR_AI.md не попал в ресурсы пакета")
        let text = AgentGuide.render(appVersion: "0.1 (1)")!
        XCTAssertFalse(text.contains("{{"), "остался незаполненный шаблон")
        XCTAssertTrue(text.contains("формат журнала v\(LogFormat.version)"))
        XCTAssertTrue(text.contains("`сажа_г`"))
        XCTAssertTrue(text.contains("| Сажа, г |"))
    }

    func testEveryCSVColumnIsDescribed() {
        for c in LogCSV.pollHeader + LogCSV.healthHeader {
            XCTAssertNotNil(AgentGuide.columnNotes[c], "нет описания столбца «\(c)» в AgentGuide.columnNotes")
        }
    }

    func testEveryHealthCommandIsDescribed() {
        for g in HealthGroup.all {
            for cmd in g.commands {
                XCTAssertTrue(template.contains("`\(cmd)`"), "команда «Состояния» \(cmd) не описана в README_FOR_AI.md")
            }
        }
    }

    func testEveryPollCommandIsDescribed() throws {
        let src = try appSources()
        let line = matches(#"static let defaultCommands = "([^"]+)""#, in: src).first ?? ""
        let cmds = line.components(separatedBy: "\\n").filter { !$0.hasPrefix("AT") && !$0.isEmpty }
        XCTAssertFalse(cmds.isEmpty)
        for c in cmds { XCTAssertTrue(template.contains("`\(c)`"), "команда опроса \(c) не описана в README_FOR_AI.md") }
    }

    func testEveryLogEventIsNamed() throws {
        let src = try appSources()
        let events = matches(#"(?:write|onEvent\??)\("([a-z][a-z0-9_]*)""#, in: src)
        XCTAssertGreaterThan(events.count, 50)
        for e in events.sorted() {
            XCTAssertTrue(template.contains("`\(e)`"), "событие журнала «\(e)» не описано в README_FOR_AI.md (раздел 6)")
        }
    }
}
