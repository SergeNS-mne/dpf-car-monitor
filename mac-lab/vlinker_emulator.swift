// Эмулятор адаптера vLinker FD+ по Bluetooth LE — для проверки DPF Car Monitor дома, без машины.
//
// Mac притворяется адаптером: тот же BLE-профиль (сервис 18F0, приём 2AF0, передача 2AF1) и ответы
// ELM327, снятые с журнала поездки 18.11.2026. В автомобиль ничего не отправляется — машина не участвует.
// Главное назначение: включить «активную регенерацию» и проверить, прозвучит ли оповещение,
// когда приложение в фоне и тихого звука нет (вопрос для версии в App Store).
//
// Запуск — из обычного Терминала (нужно разрешение на Bluetooth):
//     swift mac-lab/vlinker_emulator.swift
// Проверка формата ответов без Bluetooth:
//     swift mac-lab/vlinker_emulator.swift --selftest
// Вкладка «Состояние» настоящими ответами машины (проверка профиля без поездки, 28.11.2026):
//     swift mac-lab/vlinker_emulator.swift --health-replay <пары.json>
//   <пары.json> — список [команда, hex] из журналов (`ios/DPFProbe/scripts/profile_replay_pairs.py`); эмулятор
//   отвечает на команды «Состояния» этими ответами по кругу. Файл с данными машины — не в git.
//
// Управление — словами в Терминале (Enter) или строкой в файле $TMPDIR/vlinker-emu.cmd:
//     none | passive | active   — состояние регенерации (байт B ответа 018B: 00 / 01 / 03)
//     soot 12.5                 — масса сажи, г
//     volts 14.2                — напряжение бортсети (ответ на ATRV), В
//     atf 68                    — температура АКПП (ответ коробки 7E1 на 221E69), °C
//     stop | start              — заглушить / завести двигатель: обороты и скорость 0 (адаптер остаётся);
//                                 проверка сна: `stop`, подождать ~5 с, `off` — плашка должна уйти сразу
//     ignoff                    — выключить зажигание: блоки молчат (NO DATA), адаптер на связи, 12,6 В
//                                 (адаптер без автосна): приложение должно убрать плашку и перестать слать запросы
//                                 к блокам — в журнале команд дальше только ATRV; через 5 мин — тишина.
//                                 `start` — завели (14,2 В, блоки отвечают): опрос должен вернуться сам
//     startlow                  — завели при «умной» зарядке: блоки отвечают, но 12,8 В (ниже 13,2): приложение
//                                 должно заметить скачок напряжения, спросить обороты один раз и вернуть опрос
//     volts 12.2                — (при ignoff) скачок без запуска: один запрос оборотов → NO DATA → ждём дальше
//     mute | unmute             — перестать / снова отвечать на команды (как будто ЭБУ молчит)
//     dtc                       — полная проверка удаления: 726 — по одной, 754 — только весь блок, 760, 7A4 — отказ,
//                                 двигатель P2463 — возвращается после удаления
//     fault | fault hard | fault off — двигатель «словил» P2463 (удаляется) / P2463, которая вернётся / убрать: проверка
//                                 оранжевого значка и блока «Текущие ошибки» без диагностики
//   Диагностика (экран «Диагностика» приложения): VIN 0902 — вымышленный SALWA2FK7HA234567; ошибки 03/07/0A —
//   нет; блоки 7E0, 7E1, 760, 726, 737, 720, 754 отвечают на 19 02 (у 726 — 2 кода, у 760 и 754 — по 1),
//   номер детали/программа/название (22 F113/F188/F197); стирание 14FFFFFF/04 очищает коды блока, 14 + номер —
//   одну ошибку (телематика 754 по одной не умеет — отказ, как у многих настоящих блоков).
//     off | on                  — убрать / вернуть адаптер (перестать рекламировать и снять сервис)
//     status                    — показать состояние
//     quit                      — выйти
// Журнал команд — $TMPDIR/vlinker-emu.log.

import CoreBluetooth
import Foundation

let serviceUUID = CBUUID(string: "18F0")
let notifyUUID = CBUUID(string: "2AF0")
let writeUUID = CBUUID(string: "2AF1")
let advertisedName = "vLinker EMU (Mac)"

let tmpDir = FileManager.default.temporaryDirectory
let controlURL = tmpDir.appendingPathComponent("vlinker-emu.cmd")
let logURL = tmpDir.appendingPathComponent("vlinker-emu.log")

enum Regen: String { case none, passive, active }

// MARK: - Ответы ELM327 (без Bluetooth — проверяются в --selftest)

enum ELMReplies {
    static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined() }

    /// Ответ OBD при ATH0 ATS0: до 7 байт — одной строкой, длиннее — кадры ISO-TP, как у vLinker:
    /// «009», «0:418B7301F603», «1:45026C00000000» (последний кадр добит нулями).
    static func obd(_ bytes: [UInt8]) -> String {
        guard bytes.count > 7 else { return hex(bytes) }
        var lines = [String(format: "%03X", bytes.count)]
        var rest = bytes[...]
        var index = 0
        while !rest.isEmpty {
            let take = index == 0 ? 6 : 7
            var chunk = Array(rest.prefix(take))
            rest = rest.dropFirst(take)
            if index > 0 && chunk.count < 7 { chunk += Array(repeating: 0, count: 7 - chunk.count) }
            lines.append(String(format: "%X:", index % 16) + hex(chunk))
            index += 1
        }
        return lines.joined(separator: "\r")
    }

    /// Данные после «41 xx» / «62 xx xx» — с журнала 18.11.2026 (probe-20261118-122741.jsonl).
    static func regenData(_ r: Regen) -> [UInt8] {
        switch r {
        case .none: return [0x73, 0x00, 0xB6, 0x03, 0x45, 0x02, 0x6C]
        case .passive: return [0x73, 0x01, 0xF6, 0x03, 0x45, 0x02, 0x6C]
        case .active: return [0x73, 0x03, 0xFF, 0x03, 0x38, 0x02, 0xC6]
        }
    }
    static func exhaustData(_ r: Regen) -> [UInt8] {
        r == .active ? [0x0D, 0x19, 0xE7, 0x01, 0x90, 0x19, 0xE9, 0x19, 0xCB]
                     : [0x0D, 0x10, 0xD7, 0x01, 0x90, 0x0E, 0xD9, 0x0F, 0x70]
    }
    static func pressureData(_ r: Regen) -> [UInt8] {
        r == .active ? [0x01, 0x02, 0x9E, 0x00, 0x00, 0x00, 0x00] : [0x01, 0x01, 0x18, 0x00, 0x00, 0x00, 0x00]
    }

    /// Ответ на OBD-команду (без эха и без «>»).
    static func reply(to cmd: String, header: String, regen: Regen, sootG: Double, atfC: Double = 68,
                      engineRunning: Bool = true) -> String {
        if header == "7E1" {
            // Коробка: один байт, A − 40 °C — как ответила настоящая ZF 8HP 19.11.2026 («621E692F» = 7 °C).
            guard cmd == "221E69" else { return "NO DATA" }
            return obd([0x62, 0x1E, 0x69, UInt8(clamping: Int((atfC + 40).rounded()))])
        }
        switch cmd {
        case "0100": return obd([0x41, 0x00, 0x98, 0x3B, 0x80, 0x13])
        case "018B": return obd([0x41, 0x8B] + regenData(regen))
        case "22061F":
            let u = UInt16(clamping: Int((sootG * 655.36).rounded()))
            return obd([0x62, 0x06, 0x1F, UInt8(u >> 8), UInt8(u & 0xFF)])
        case "0178": return obd([0x41, 0x78] + exhaustData(regen))
        case "017A": return obd([0x41, 0x7A] + pressureData(regen))
        // Заглушен — как ответил ЭБУ 20.11.2026 после остановки двигателя: «410C0000», «410D00».
        case "010C": return engineRunning ? obd([0x41, 0x0C, 0x1B, 0xCC]) : obd([0x41, 0x0C, 0x00, 0x00])   // ≈ 1779 об/мин
        case "010D": return engineRunning ? obd([0x41, 0x0D, 0x77]) : obd([0x41, 0x0D, 0x00])                // 119 км/ч
        case "0105": return obd([0x41, 0x05, 0x7B])         // ОЖ 83 °C
        case "015C": return obd([0x41, 0x5C, 0x91])         // масло 105 °C
        default: return "NO DATA"
        }
    }
}

func selftest() -> Int32 {
    // Должно совпасть побайтно с ответами настоящего vLinker из журнала 18.11.
    let cases: [(String, String)] = [
        (ELMReplies.obd([0x41, 0x8B, 0x73, 0x01, 0xF6, 0x03, 0x45, 0x02, 0x6C]), "009\r0:418B7301F603\r1:45026C00000000"),
        (ELMReplies.obd([0x41, 0x8B, 0x73, 0x03, 0xFF, 0x03, 0x38, 0x02, 0xC6]), "009\r0:418B7303FF03\r1:3802C600000000"),
        (ELMReplies.obd([0x41, 0x78, 0x0D, 0x19, 0xE7, 0x01, 0x90, 0x19, 0xE9, 0x19, 0xCB]), "00B\r0:41780D19E701\r1:9019E919CB0000"),
        (ELMReplies.obd([0x41, 0x7A, 0x01, 0x02, 0x9E, 0x00, 0x00, 0x00, 0x00]), "009\r0:417A01029E00\r1:00000000000000"),
        (ELMReplies.obd([0x41, 0x0C, 0x1F, 0x6E]), "410C1F6E"),
        (ELMReplies.reply(to: "22061F", header: "7E0", regen: .none, sootG: 2156.0 / 655.36), "62061F086C"),
        (ELMReplies.reply(to: "221E69", header: "7E1", regen: .none, sootG: 1, atfC: 7), "621E692F"),   // поездка 19.11
        (ELMReplies.reply(to: "010C", header: "7E0", regen: .none, sootG: 1, engineRunning: false), "410C0000"),   // заглушен, 20.11
        (ELMReplies.reply(to: "010D", header: "7E0", regen: .none, sootG: 1, engineRunning: false), "410D00"),
    ]
    var failed = 0
    for (got, want) in cases where got != want {
        failed += 1
        print("НЕ СОВПАЛО:\n  получено \(got.debugDescription)\n  ожидалось \(want.debugDescription)")
    }
    print(failed == 0 ? "selftest: все \(cases.count) ответов совпадают с настоящим vLinker" : "selftest: ошибок \(failed)")
    return failed == 0 ? 0 : 1
}

// MARK: - BLE-адаптер

final class Emulator: NSObject, CBPeripheralManagerDelegate {
    private var pm: CBPeripheralManager!
    private var notifyChar: CBMutableCharacteristic?
    private var subscribers: [CBCentral] = []
    private var inbox = ""
    private var outQueue: [Data] = []

    private var echo = true
    private var header = "7E0"
    private var regen: Regen = .none
    private var sootG = 9.0
    private var volts = 14.2
    private var atfC = 68.0
    private var engineRunning = true
    private var ignitionOn = true
    private var ignitionOffRequests = 0   // запросов к блокам после ignoff — должно перестать расти
    private var muted = false
    /// Ошибка двигателя P2463 (сажевый фильтр): 0101 — лампа и 1 ошибка, 03 — код, 19 02 у 7E0 — он же.
    private var engineFault = false
    /// Неисправность двигателя есть сейчас: после удаления P2463 сразу возвращается (проверка «вернулась»).
    private var engineFaultSticky = false
    /// Учебные ошибки блоков (адрес запроса → коды по 4 байта: код3 + состояние). Стирание очищает.
    private var dtcs: [String: [[UInt8]]] = Emulator.sampleDTCs
    static let sampleDTCs: [String: [[UInt8]]] = [
        "7E0": [], "7E1": [], "737": [], "720": [],
        "726": [[0xF0, 0x03, 0x16, 0x08], [0x90, 0x30, 0x01, 0x09]],   // U3003-16 сохранена, B1030-01 активна
        "760": [[0x40, 0x34, 0x1C, 0x08]],                             // C0034-1C
        "754": [[0x9A, 0x01, 0x12, 0x2F], [0x9D, 0x98, 0x01, 0x08]],   // B1A01-12 активна, B1D98-01 — по одной не удаляет
        "7A4": [[0x9D, 0x9F, 0x11, 0x08]],                             // B1D9F-11 — блок отказывает в удалении совсем
    ]
    static let parts: [String: (String, String)] = [
        "7E0": ("HPLA-12A650-AB", "HPLA-14C204-AC"), "7E1": ("HPLA-7J104-AA", "HPLA-14C337-AD"),
        "760": ("HPLA-2C219-BD", "HPLA-14C036-AB"), "726": ("HPLA-14F041-AB", "HPLA-14C184-AE"),
        "737": ("HPLA-14B321-AC", "HPLA-14C028-AB"), "720": ("HPLA-10849-AF", "HPLA-14C026-AC"),
        "754": ("HPLA-14G370-AC", "HPLA-14C381-AB"), "7A4": ("HPLA-18C808-AA", "HPLA-14C010-AA"),
    ]

    /// Ответ на диагностику (чтение ошибок, VIN, идентификация, стирание) или nil — обычный ответ.
    private func diagnosticReply(_ cmd: String) -> String? {
        switch cmd {
        case "0902" where header == "7E0":
            return ELMReplies.obd([0x49, 0x02, 0x01] + Array("SALWA2FK7HA234567".utf8))
        case "0101" where header == "7E0" || header == "7DF":
            let n = UInt8((dtcs["7E0"] ?? []).count)
            return ELMReplies.obd([0x41, 0x01, n > 0 ? 0x80 | n : 0x00, 0x07, 0xE5, 0x00])
        case "03" where header == "7E0" && !(dtcs["7E0"] ?? []).isEmpty:
            let list = dtcs["7E0"] ?? []
            return ELMReplies.obd([0x43, UInt8(list.count)] + list.flatMap { Array($0.prefix(2)) })
        case "03", "07", "0A":
            guard header == "7E0" || header == "7E1" else { return "NO DATA" }
            return ELMReplies.obd([UInt8(0x40 + (cmd == "0A" ? 0x0A : Int(cmd)!)), 0x00])
        case "1902AF", "1902AC":
            guard let list = dtcs[header] else { return "NO DATA" }
            return ELMReplies.obd([0x59, 0x02, 0xFF] + list.flatMap { $0 })
        case "22F113", "22F188", "22F197":
            guard let p = Emulator.parts[header] else { return "NO DATA" }
            let text = cmd == "22F113" ? p.0 : cmd == "22F188" ? p.1 : ""
            if text.isEmpty { return ELMReplies.obd([0x7F, 0x22, 0x31]) }   // название системы JLR не сообщает
            return ELMReplies.obd([0x62, 0xF1, cmd == "22F113" ? 0x13 : 0x88] + Array(text.utf8))
        case "14FFFFFF":
            guard dtcs[header] != nil else { return "NO DATA" }
            // Усилитель звука (7A4) отказывает в удалении совсем — 7F 14 22 (условия не выполнены).
            if header == "7A4" { log("== блок 7A4 отказал в удалении"); return ELMReplies.obd([0x7F, 0x14, 0x22]) }
            if header == "7E0" && engineFaultSticky {
                // P2463 — неисправность есть сейчас: остаётся; остальные коды двигателя удаляются.
                dtcs["7E0"] = (dtcs["7E0"] ?? []).filter { $0[0] == 0x24 && $0[1] == 0x63 }
                log("== двигатель: удалены все, кроме P2463 — блок продолжает её видеть")
                return ELMReplies.obd([0x54])
            }
            dtcs[header] = []
            if header == "7E0" { engineFault = false }
            log("== удалены ошибки блока \(header)")
            return ELMReplies.obd([0x54])
        case let c where c.count == 8 && c.hasPrefix("14") && c != "14FFFFFF":
            // Стереть одну ошибку: 14 + 3 байта. Телематика (754) по одной не умеет — отказ 7F 14 31, как у многих блоков.
            guard var list = dtcs[header] else { return "NO DATA" }
            if header == "754" { return ELMReplies.obd([0x7F, 0x14, 0x31]) }
            if header == "7A4" { return ELMReplies.obd([0x7F, 0x14, 0x22]) }
            let num = stride(from: 2, to: 8, by: 2).map { UInt8(c.dropFirst($0).prefix(2), radix: 16)! }
            if header == "7E0" && engineFaultSticky && num[0] == 0x24 && num[1] == 0x63 {
                log("== двигатель: P2463 удалена, но блок продолжает её видеть")
                return ELMReplies.obd([0x54])
            }
            list.removeAll { Array($0.prefix(2)) == Array(num.prefix(2)) }
            dtcs[header] = list
            log("== удалена одна ошибка в блоке \(header)")
            return ELMReplies.obd([0x54])
        case "04":
            if header == "7E0" {
                dtcs["7E0"] = engineFaultSticky ? (dtcs["7E0"] ?? []).filter { $0[0] == 0x24 && $0[1] == 0x63 } : []
                if (dtcs["7E0"] ?? []).isEmpty { engineFault = false }
            }
            return header == "7E0" || header == "7E1" ? ELMReplies.obd([0x44]) : "NO DATA"
        default:
            return nil
        }
    }
    private var present = true
    private var commandsSeen = 0

    override init() {
        super.init()
        pm = CBPeripheralManager(delegate: self, queue: .main)
    }

    func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        let line = "\(f.string(from: Date())) \(s)"
        print(line)
        if let d = (line + "\n").data(using: .utf8) {
            if let h = try? FileHandle(forWritingTo: logURL) {
                h.seekToEndOfFile(); h.write(d); try? h.close()
            } else {
                try? d.write(to: logURL)
            }
        }
    }

    // MARK: Сервис и реклама

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        switch p.state {
        case .poweredOn:
            log("Bluetooth включён")
            if present { publish() }
        case .unauthorized:
            log("НЕТ РАЗРЕШЕНИЯ на Bluetooth: Системные настройки → Конфиденциальность и безопасность → Bluetooth → разрешить Терминалу")
        case .poweredOff:
            log("Bluetooth на Mac выключен")
        default:
            log("Bluetooth: состояние \(p.state.rawValue)")
        }
    }

    private func publish() {
        let rx = CBMutableCharacteristic(type: notifyUUID, properties: [.notify, .indicate], value: nil, permissions: [.readable])
        let tx = CBMutableCharacteristic(type: writeUUID, properties: [.write, .writeWithoutResponse], value: nil, permissions: [.writeable])
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [rx, tx]
        notifyChar = rx
        pm.removeAllServices()
        pm.add(service)
    }

    func peripheralManager(_ p: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error { log("сервис не добавлен: \(error.localizedDescription)"); return }
        p.startAdvertising([CBAdvertisementDataLocalNameKey: advertizedNameForAd, CBAdvertisementDataServiceUUIDsKey: [serviceUUID]])
    }
    private var advertizedNameForAd: String { advertisedName }

    func peripheralManagerDidStartAdvertising(_ p: CBPeripheralManager, error: Error?) {
        if let error { log("реклама не запустилась: \(error.localizedDescription)"); return }
        log("Адаптер «\(advertisedName)» виден по Bluetooth. Регенерация: \(regen.rawValue), сажа \(fmt(sootG)) г")
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        if !subscribers.contains(where: { $0.identifier == central.identifier }) { subscribers.append(central) }
        log("iPhone подключился и подписался (ответ до \(central.maximumUpdateValueLength) байт за раз)")
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        subscribers.removeAll { $0.identifier == central.identifier }
        log("iPhone отписался (отключился)")
    }

    // MARK: Команды от приложения

    func peripheralManager(_ p: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for r in requests {
            if let v = r.value { inbox += String(decoding: v, as: UTF8.self) }
        }
        if let first = requests.first { p.respond(to: first, withResult: .success) }
        while let i = inbox.firstIndex(where: { $0 == "\r" || $0 == "\n" }) {
            let line = String(inbox[..<i])
            inbox = String(inbox[inbox.index(after: i)...])
            let cmd = line.uppercased().filter { !$0.isWhitespace }
            if !cmd.isEmpty { handle(cmd, original: line) }
        }
    }

    private func handle(_ cmd: String, original: String) {
        commandsSeen += 1
        if muted { log("→ \(cmd)  (mute: без ответа)"); return }
        var body: String
        if cmd.hasPrefix("AT") {
            switch cmd {
            case "ATZ", "ATWS": echo = true; header = "7E0"; body = "ELM327 v2.2"
            case "ATI": body = "ELM327 v2.2"
            case "AT@1": body = "vLinker EMU"
            case "ATRV": body = String(format: "%.1fV", volts)
            case "ATE0": echo = false; body = "OK"
            case "ATE1": echo = true; body = "OK"
            default:
                if cmd.hasPrefix("ATSH") { header = String(cmd.dropFirst(4)) }
                body = "OK"
            }
        } else {
            if cmd == "22061F" && regen == .active { sootG = max(0.5, sootG - 0.01) }   // сажа выгорает
            if !ignitionOn {
                ignitionOffRequests += 1
                body = "NO DATA"
                let full = (echo ? original + "\r" : "") + body + "\r\r>"
                log("→ \(cmd)  (зажигание выключено: NO DATA, запрос к блокам №\(ignitionOffRequests))")
                // Настоящий ELM327 отвечает NO DATA после ожидания ответа блока (~0,1–0,2 с).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.send(full) }
                return
            }
            if let d = diagnosticReply(cmd) {
                body = d
                log("→ \(header) \(cmd)  ← \(cmd == "0902" ? "VIN (вымышленный)" : body.replacingOccurrences(of: "\r", with: " | "))")
            } else if let r = HealthReplay.reply(cmd, header: header) {
                body = r
            } else {
                body = ELMReplies.reply(to: cmd, header: header, regen: regen, sootG: sootG, atfC: atfC,
                                          engineRunning: engineRunning)
            }
        }
        let full = (echo ? original + "\r" : "") + body + "\r\r>"
        let shown = cmd == "018B" ? "  [регенерация: \(regen.rawValue)]" : ""
        if commandsSeen <= 12 || cmd == "018B" { log("→ \(cmd)  ← \(body.replacingOccurrences(of: "\r", with: " | "))\(shown)") }
        // Задержка как у настоящего адаптера (30–200 мс).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.send(full) }
    }

    private func send(_ text: String) {
        guard let ch = notifyChar, let central = subscribers.first else { return }
        let bytes = Array(text.utf8)
        let size = max(20, central.maximumUpdateValueLength)
        var i = 0
        while i < bytes.count {
            outQueue.append(Data(bytes[i..<min(i + size, bytes.count)]))
            i += size
        }
        flush(ch)
    }

    private func flush(_ ch: CBMutableCharacteristic) {
        while let d = outQueue.first {
            guard pm.updateValue(d, for: ch, onSubscribedCentrals: nil) else { return }   // очередь полна — ждём
            outQueue.removeFirst()
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) {
        if let ch = notifyChar { flush(ch) }
    }

    // MARK: Управление

    func control(_ raw: String) {
        let parts = raw.lowercased().split(separator: " ").map(String.init)
        guard let word = parts.first else { return }
        switch word {
        case "none", "passive", "active":
            regen = Regen(rawValue: word)!
            log("== регенерация: \(word) (приложение примет после двух одинаковых ответов, ~2–6 с)")
        case "atf":
            if parts.count > 1, let v = Double(parts[1].replacingOccurrences(of: ",", with: ".")) { atfC = v }
            log("== АКПП: \(Int(atfC)) °C")
        case "volts":
            if parts.count > 1, let v = Double(parts[1].replacingOccurrences(of: ",", with: ".")) { volts = v }
            log("== напряжение: \(String(format: "%.1f", volts)) В")
        case "soot":
            if parts.count > 1, let g = Double(parts[1].replacingOccurrences(of: ",", with: ".")) { sootG = g }
            log("== сажа: \(fmt(sootG)) г")
        case "stop":
            engineRunning = false
            log("== stop: двигатель заглушен (обороты 0, скорость 0); адаптер ещё на связи — дальше `off`")
        case "ignoff":
            engineRunning = false; ignitionOn = false; volts = 12.6; ignitionOffRequests = 0
            log("== ignoff: зажигание выключено — блоки молчат, 12,6 В; адаптер остаётся на связи")
        case "start":
            engineRunning = true; ignitionOn = true; volts = 14.2
            log("== start: двигатель работает (14,2 В)")
        case "startlow":
            engineRunning = true; ignitionOn = true; volts = 12.8
            log("== startlow: двигатель работает, «умная» зарядка — 12,8 В")
        case "fault":
            if parts.count > 1 && parts[1] == "off" {
                engineFault = false; engineFaultSticky = false; dtcs["7E0"] = []
                log("== fault off: ошибка двигателя убрана")
            } else {
                engineFault = true; dtcs["7E0"] = [[0x24, 0x63, 0x00, 0x2F]]
                engineFaultSticky = parts.count > 1 && parts[1] == "hard"
                log(engineFaultSticky ? "== fault hard: P2463, неисправность есть — после удаления вернётся"
                                      : "== fault: двигатель «словил» P2463, горит Check Engine")
            }
        case "dtc":
            // Полная проверка удаления: 726 — по одной удаляется; 754 — только весь блок; 760 — весь блок;
            // 7A4 — отказывает совсем; двигатель — P2463, которая после удаления сразу возвращается.
            dtcs = Emulator.sampleDTCs
            engineFault = true; engineFaultSticky = true
            dtcs["7E0"] = [[0x24, 0x63, 0x00, 0x2F], [0x04, 0x01, 0x00, 0x2F]]   // P2463 — не удаляется, P0401 — удаляется
            log("== учебные ошибки заложены заново: 726 — 2 (по одной), 754 — 2 (только весь блок), 760 — 1, 7A4 — 1 (отказ), двигатель: P2463 (не удаляется) и P0401 (удаляется)")
        case "mute": muted = true; log("== mute: адаптер перестал отвечать")
        case "unmute": muted = false; log("== unmute: адаптер снова отвечает")
        case "off":
            present = false
            pm.stopAdvertising(); pm.removeAllServices(); subscribers.removeAll(); outQueue.removeAll()
            log("== off: адаптер убран (реклама и сервис сняты)")
        case "on":
            present = true; publish(); log("== on: адаптер снова виден")
        case "status":
            log("== двигатель \(engineRunning ? "работает" : "заглушен"), зажигание \(ignitionOn ? "вкл" : "выкл (запросов к блокам: \(ignitionOffRequests))"), регенерация \(regen.rawValue), сажа \(fmt(sootG)) г, mute \(muted), виден \(present), подписчиков \(subscribers.count), команд \(commandsSeen)")
        case "quit", "exit":
            log("== выход"); exit(0)
        default:
            log("== не понял «\(raw)». Команды: none / passive / active / soot 12.5 / volts 14.2 / atf 68 / mute / unmute / off / on / status / quit")
        }
    }

    func pollControlFile() {
        guard let text = try? String(contentsOf: controlURL, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: controlURL)
        for line in text.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { control(s) }
        }
    }
}

func fmt(_ g: Double) -> String { String(format: "%.2f", g) }

// MARK: - Ответы «Состояния» из журналов

/// Настоящие ответы машины на команды «Состояния», по кругу (`--health-replay`).
enum HealthReplay {
    nonisolated(unsafe) static var responses: [String: [[UInt8]]] = [:]
    nonisolated(unsafe) static var cursor: [String: Int] = [:]

    static func load(_ path: String) -> Int {
        guard let data = FileManager.default.contents(atPath: path),
              let pairs = try? JSONSerialization.jsonObject(with: data) as? [[String]] else { return 0 }
        for p in pairs where p.count == 2 {
            let hex = Array(p[1])
            let bytes = stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) }
            responses[p[0], default: []].append(bytes)
        }
        return responses.values.reduce(0) { $0 + $1.count }
    }

    /// Блок, которому адресована команда (как в профиле L494): коробка 7E1, подвеска 710, шины 751, остальное — двигатель.
    static func header(for cmd: String) -> String {
        if cmd.hasPrefix("221E") { return "7E1" }
        if cmd.hasPrefix("223B") { return "710" }
        if cmd.hasPrefix("2220") { return "751" }
        return "7E0"
    }

    /// Ответ ELM327 на команду «Состояния» или nil — такой команды в журналах нет (или не тот блок).
    static func reply(_ cmd: String, header: String) -> String? {
        guard let list = responses[cmd], !list.isEmpty, header == Self.header(for: cmd) else { return nil }
        let i = cursor[cmd, default: 0] % list.count
        cursor[cmd] = i + 1
        let b = Array(cmd.utf8)
        func hexByte(_ k: Int) -> UInt8 { UInt8(String(decoding: b[k..<k + 2], as: UTF8.self), radix: 16) ?? 0 }
        let prefix: [UInt8] = cmd.hasPrefix("22") ? [0x62, hexByte(2), hexByte(4)] : [0x41, hexByte(2)]
        return ELMReplies.obd(prefix + list[i])
    }
}

// MARK: - Запуск

if CommandLine.arguments.contains("--selftest") {
    exit(selftest())
}

if let i = CommandLine.arguments.firstIndex(of: "--health-replay"), i + 1 < CommandLine.arguments.count {
    let n = HealthReplay.load(CommandLine.arguments[i + 1])
    print(n > 0 ? "«Состояние»: \(n) настоящих ответов из журналов, команд: \(HealthReplay.responses.count)"
                : "«Состояние»: файл ответов не прочитан — блоки «Состояния» будут отвечать NO DATA")
}

try? FileManager.default.removeItem(at: controlURL)
let emulator = Emulator()
emulator.log("Эмулятор vLinker запущен. Журнал: \(logURL.path). Управление: \(controlURL.path) или слова в Терминале.")

Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in emulator.pollControlFile() }

// Команды с клавиатуры — в фоне, применяются на главной очереди.
DispatchQueue.global().async {
    while let line = readLine() {
        let s = line.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { continue }
        DispatchQueue.main.async { emulator.control(s) }
    }
}

RunLoop.main.run()
