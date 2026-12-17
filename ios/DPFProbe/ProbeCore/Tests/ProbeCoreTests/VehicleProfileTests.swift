import XCTest
@testable import ProbeCore

/// Профиль машины владельца обязан давать ровно то же, что встроенные `HealthGroup`/`HealthDecoder`
/// (шаг 1 перехода на профили: ни одно значение «Состояния» не должно измениться).
final class VehicleProfileTests: XCTestCase {
    private var profile: VehicleProfile {
        guard let p = VehicleProfiles.load(VehicleProfiles.l494_2017_306DT) else {
            XCTFail("профиль \(VehicleProfiles.l494_2017_306DT) не попал в ресурсы или не читается"); return VehicleProfile(schema: 0, id: "", name: [:], vehicles: [], engines: [], groups: [])
        }
        return p
    }

    func testProfileLoadsAndAppliesToOwnersCar() {
        let p = profile
        XCTAssertEqual(p.schema, 1)
        XCTAssertTrue(p.applies(model: "L494", year: 2017))
        XCTAssertTrue(p.applies(model: "L494", year: 2020))
        XCTAssertFalse(p.applies(model: "L494", year: 2016))
        XCTAssertFalse(p.applies(model: "L405", year: 2017))
        XCTAssertEqual(p.engines, ["306DT"])
    }

    /// Те же блоки, те же команды, тот же порядок опроса.
    func testGroupsMatchBuiltIn() {
        XCTAssertEqual(profile.healthGroups, HealthGroup.all)
    }

    /// Заслонка второй турбины (06.12.2026): в профиле без отметки «проверено», масштаб по длине ответа.
    func testSecondTurboShutoffIsUnverifiedAndScaledByLength() {
        for cmd in ["2203F0", "2203F1"] {
            guard let c = profile.command(cmd) else { return XCTFail("нет \(cmd) в профиле") }
            XCTAssertNil(c.verified, "\(cmd) не проверена ни на одной машине")
            XCTAssertNotNil(c.source)
        }
        XCTAssertEqual(HealthDecoder.percentByLength([0xFF]), 100)
        XCTAssertEqual(HealthDecoder.percentByLength([0x80]), 50.2)
        XCTAssertEqual(HealthDecoder.percentByLength([0xFF, 0xFF]), 100)
        XCTAssertEqual(HealthDecoder.percentByLength([0x80, 0x00]), 50)
        XCTAssertNil(HealthDecoder.percentByLength([]))
        XCTAssertNil(HealthDecoder.percentByLength([1, 2, 3]))
        var s = HealthSnapshot()
        ProfileDecoder.apply(profile.command("2203F1")!, data: [0xFF], to: &s)
        XCTAssertEqual(s.shutoffActual, 100)
        XCTAssertNil(s.shutoffDesired)
    }

    /// Все команды профиля проходят белый список «только чтение».
    func testEveryCommandIsReadOnlyAllowed() {
        for g in profile.groups {
            for c in g.commands {
                if case .rejected(let why) = CommandSafety.check(c.cmd) { XCTFail("\(c.cmd): \(why)") }
            }
        }
    }

    /// Снимок, где заполнено всё, — чтобы заметить и «сбросил значение», и «оставил как было».
    private func filled() -> HealthSnapshot {
        var s = HealthSnapshot()
        s.oilLevelMM = -1; s.oilVolumeL = -1; s.serviceKm = -1; s.odometerKm = -1; s.headC = -1; s.fuelC = -1; s.ecuVolts = -1
        s.vaneDesired = -1; s.vaneActual = -1; s.boostDesiredKPa = -1; s.boostActualKPa = -1; s.mafGs = -1; s.chargeAirC = -1
        s.shutoffDesired = -1; s.shutoffActual = -1; s.throttleDesired = -1; s.throttleActual = -1
        s.egrDesired = -1; s.egrActual = -1; s.bypassCommand = -1; s.bypassPosition = -1; s.egrGasC = -1
        s.injectorTrimsMg = [-1, -1, -1, -1, -1, -1]; s.railDesiredMPa = -1; s.railActualMPa = -1
        s.overheatsATF = -1; s.overheatsOil = -1; s.overheatsCoolant = -1; s.rideMode = -1; s.heightFront = -1; s.heightRear = -1
        s.springsRaw = [-1, -1, -1, -1]; s.tyresBar = [-1, -1, -1, -1]
        return s
    }

    private func check(_ c: VehicleProfile.Command, _ d: [UInt8], from start: HealthSnapshot, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        var old = start, new = start
        HealthDecoder.apply(c.cmd, data: d, to: &old)
        ProfileDecoder.apply(c, data: d, to: &new)
        let diff = new.differences(from: old)
        if !diff.isEmpty {
            XCTFail("\(c.cmd) \(d.map { String(format: "%02X", $0) }.joined()): различаются \(diff)", file: file, line: line)
            return false
        }
        return true
    }

    /// Каждая команда: все ответы из 0, 1 и 2 байт подряд, плюс по 3000 случайных ответов длиной 3…14 байт —
    /// от пустого и пустого снимка, и от полностью заполненного.
    func testEveryCommandDecodesExactlyLikeBuiltIn() {
        var rng = SplitMix64(seed: 0x306D7)
        for g in profile.groups {
            for c in g.commands {
                for start in [HealthSnapshot(), filled()] {
                    guard check(c, [], from: start) else { return }
                    for a in 0...255 { guard check(c, [UInt8(a)], from: start) else { return } }
                    for a in 0...255 { for b in 0...255 { guard check(c, [UInt8(a), UInt8(b)], from: start) else { return } } }
                    for n in 3...14 {
                        for _ in 0..<250 {
                            let d = (0..<n).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
                            guard check(c, d, from: start) else { return }
                        }
                    }
                }
            }
        }
    }

    // MARK: Главный экран (шаг 2)

    /// Список основного опроса из профиля — ровно тот, что встроен в приложение запасным (`ProbeModel.defaultCommands`).
    func testDPFPollMatchesApp() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("DPFProbe/ProbeModel.swift")
        let src = try String(contentsOf: dir, encoding: .utf8)
        let re = try NSRegularExpression(pattern: #"static let defaultCommands = "([^"]+)""#)
        let ns = src as NSString
        guard let m = re.firstMatch(in: src, range: NSRange(location: 0, length: ns.length)) else { return XCTFail("нет defaultCommands") }
        let builtin = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "\\n", with: "\n")
        XCTAssertEqual(profile.dpfPollText, builtin)
        let re2 = try NSRegularExpression(pattern: #"static let kmSinceRegenInterval: TimeInterval = (\d+)"#)
        guard let m2 = re2.firstMatch(in: src, range: NSRange(location: 0, length: ns.length)) else { return XCTFail("нет kmSinceRegenInterval") }
        XCTAssertEqual(profile.dpfCommand("220434")?.everySeconds, Double(ns.substring(with: m2.range(at: 1))))
    }

    func testDPFCommandsAreReadOnlyAllowed() {
        for g in profile.dpf ?? [] {
            for c in g.commands {
                if case .rejected(let why) = CommandSafety.check(c.cmd) { XCTFail("\(c.cmd): \(why)") }
            }
        }
    }

    private func checkDPF(_ c: VehicleProfile.Command, _ d: [UInt8], file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let old = BuiltinDPFDecoder.decode(c.cmd, data: d)
        let new = ProfileDecoder.decodeDPF(c, data: d)
        var diff = new.differences(from: old)
        // «Ответ годится» (018B, 0178, 017A: иначе экран держит прежние значения) — тоже одинаково.
        if ProfileDecoder.dpfAccepts(c, data: d) != BuiltinDPFDecoder.accepts(c.cmd, data: d), ["018B", "0178", "017A"].contains(c.cmd) {
            diff.append("accepted")
        }
        if !diff.isEmpty {
            XCTFail("\(c.cmd) \(d.map { String(format: "%02X", $0) }.joined()): различаются \(diff)", file: file, line: line)
            return false
        }
        return true
    }

    /// Каждая команда главного экрана: все ответы 0–2 байта и по 3000 случайных длиной 3–14 (с точными длинами 4, 7, 9).
    func testEveryDPFCommandDecodesExactlyLikeBuiltIn() {
        var rng = SplitMix64(seed: 0xD9F)
        let cmds = (profile.dpf ?? []).flatMap(\.commands)
        XCTAssertEqual(cmds.count, 10)
        for c in cmds {
            guard checkDPF(c, []) else { return }
            for a in 0...255 { guard checkDPF(c, [UInt8(a)]) else { return } }
            for a in 0...255 { for b in 0...255 { guard checkDPF(c, [UInt8(a), UInt8(b)]) else { return } } }
            for n in 3...14 {
                for _ in 0..<250 {
                    guard checkDPF(c, (0..<n).map { _ in UInt8(truncatingIfNeeded: rng.next()) }) else { return }
                }
            }
        }
    }

    func testDPFDifferencesCoverEveryField() {
        let labels = Set(Mirror(reflecting: DPFValues()).children.compactMap(\.label))
        XCTAssertEqual(labels, DPFValues.fieldNames)
        var b = DPFValues()
        b.regenState = .active; b.triggerPercent = 1; b.avgIntervalMin = 1; b.avgDistanceKm = 1; b.sootG = 1; b.egt = [1: 1]
        b.dpDeltaKPa = 1; b.dpInletKPa = 1; b.dpOutletKPa = 1; b.rpm = 1; b.speedKmh = 1; b.coolantC = 1; b.oilC = 1
        b.atfC = 1; b.kmSinceRegen = 1
        XCTAssertEqual(Set(b.differences(from: DPFValues())), DPFValues.fieldNames)
    }

    /// Сравнение снимков охватывает каждое поле `HealthSnapshot` (новое поле без сравнения — тест падает).
    func testDifferencesCoverEveryField() {
        let labels = Set(Mirror(reflecting: HealthSnapshot()).children.compactMap(\.label))
        let a = HealthSnapshot(), b = filled()
        XCTAssertEqual(Set(b.differences(from: a)), labels)
    }

    /// Настоящие ответы машины из журналов (локально, файлы не в git): `PROFILE_REPLAY_JSON` — путь к списку
    /// пар `[команда, hex-байты]`, его делает `scripts/profile_replay_pairs.py` из архива журналов.
    func testRealResponsesFromOwnersLogs() throws {
        guard let path = ProcessInfo.processInfo.environment["PROFILE_REPLAY_JSON"] else {
            throw XCTSkip("PROFILE_REPLAY_JSON не задан — сверка на журналах владельца пропущена")
        }
        let pairs = try JSONDecoder().decode([[String]].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        XCTAssertGreaterThan(pairs.count, 100)
        var checked = 0
        for pair in pairs {
            guard pair.count == 2 else { continue }
            if let c = profile.dpfCommand(pair[0]) {
                let hex = pair[1]
                let d = stride(from: 0, to: hex.count, by: 2).compactMap { i -> UInt8? in
                    let a = hex.index(hex.startIndex, offsetBy: i)
                    return UInt8(hex[a..<hex.index(a, offsetBy: 2, limitedBy: hex.endIndex)!], radix: 16)
                }
                guard checkDPF(c, d) else { return }
                checked += 1
                continue
            }
            guard let c = profile.command(pair[0]) else { continue }
            let hex = pair[1]
            let d = stride(from: 0, to: hex.count, by: 2).compactMap { i -> UInt8? in
                let a = hex.index(hex.startIndex, offsetBy: i)
                return UInt8(hex[a..<hex.index(a, offsetBy: 2, limitedBy: hex.endIndex)!], radix: 16)
            }
            guard check(c, d, from: HealthSnapshot()), check(c, d, from: filled()) else { return }
            checked += 1
        }
        print("profile replay: сверено \(checked) настоящих ответов")
        XCTAssertGreaterThan(checked, 100)
    }
}

/// Простой воспроизводимый генератор случайных чисел для тестов.
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
