// swift-tools-version: 6.0
// Логика без зависимостей от iOS: разбор ответов ELM327, защита от опасных команд, учёт пропусков.
// Собирается и тестируется прямо на Mac: `swift test` в этой папке.
import PackageDescription

let package = Package(
    name: "ProbeCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "ProbeCore", targets: ["ProbeCore"])],
    targets: [
        .target(name: "ProbeCore", resources: [.copy("Resources/README_FOR_AI.md"), .copy("Resources/Profiles")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "ProbeCoreTests", dependencies: ["ProbeCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
