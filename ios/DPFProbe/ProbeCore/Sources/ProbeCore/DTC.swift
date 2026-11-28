import Foundation

/// Код неисправности. Стандарт OBD (`P0401`) или заводской формат UDS с типом неисправности (`B1A01-12`).
/// Разбор по стандартам SAE J2012 / ISO 14229; на ответах этой машины ещё не сверен (первое чтение — у машины).
public struct DTC: Equatable, Hashable, Codable, Sendable {
    /// `P2463`, `B1A01`, `U0046`.
    public let code: String
    /// Тип неисправности (третий байт UDS): `12` — замыкание на плюс, `16` — напряжение ниже порога…; у OBD — нет.
    public let failureType: UInt8?
    /// Байт состояния UDS (ISO 14229): активна сейчас, подтверждена, ожидает…; у OBD — нет.
    public let status: UInt8?

    public init(code: String, failureType: UInt8? = nil, status: UInt8? = nil) {
        self.code = code
        self.failureType = failureType
        self.status = status
    }

    /// Как в отчётах ThinkCar / Car Scanner: `B1A01-12`; у OBD — просто `P2463`.
    public var display: String {
        guard let f = failureType else { return code }
        return code + "-" + String(format: "%02X", f)
    }

    /// Номер ошибки UDS (3 байта: код + тип неисправности) — для стирания одной ошибки. У кодов OBD без типа — nil.
    public var udsNumber: [UInt8]? {
        guard let ft = failureType, code.count == 5,
              let letterBits = ["P": 0, "C": 1, "B": 2, "U": 3][String(code.prefix(1))],
              let d1 = Int(String(code[code.index(code.startIndex, offsetBy: 1)])), d1 < 4,
              let rest = UInt16(code.suffix(3), radix: 16) else { return nil }
        let hi = UInt8(letterBits << 6 | d1 << 4) | UInt8(rest >> 8)
        return [hi, UInt8(rest & 0xFF), ft]
    }

    /// Неисправность есть прямо сейчас (бит 0 «testFailed»).
    public var isActive: Bool { (status ?? 0) & 0x01 != 0 }
    /// Ожидает подтверждения (бит 2 «pendingDTC»).
    public var isPending: Bool { (status ?? 0) & 0x04 != 0 }
    /// Подтверждена и сохранена (бит 3 «confirmedDTC»).
    public var isConfirmed: Bool { (status ?? 0) & 0x08 != 0 }
    /// Блок просит зажечь лампу (бит 7 «warningIndicatorRequested»).
    public var lampRequested: Bool { (status ?? 0) & 0x80 != 0 }

    /// Два байта кода → `P0401`: старшие 2 бита — буква (P, C, B, U), дальше 14 бит — четыре знака.
    public static func code(_ hi: UInt8, _ lo: UInt8) -> String {
        let letter = ["P", "C", "B", "U"][Int(hi >> 6)]
        let d1 = (hi >> 4) & 0x03
        return letter + String(d1) + String(format: "%01X%01X%01X", hi & 0x0F, lo >> 4, lo & 0x0F)
    }

    /// Ответ стандартного OBD (`43`/`47`/`4A` — после него байты данных) → коды.
    /// По CAN первый байт — число кодов; без него (старые протоколы) — сразу пары. Пары `00 00` — пустые.
    public static func parseOBD(_ data: [UInt8]) -> [DTC] {
        var body = data
        if let n = body.first, body.count == 1 + 2 * Int(n) { body.removeFirst() }
        guard body.count % 2 == 0 else { return [] }
        var out: [DTC] = []
        var i = 0
        while i + 1 < body.count {
            if body[i] != 0 || body[i + 1] != 0 { out.append(DTC(code: code(body[i], body[i + 1]))) }
            i += 2
        }
        return out
    }

    /// Положительный ответ UDS `59 02 <маска доступности> (код3 состояние)…` → коды. `nil` — это не такой ответ.
    public static func parseUDS(_ payload: [UInt8]) -> [DTC]? {
        guard payload.count >= 3, payload[0] == 0x59, payload[1] == 0x02 else { return nil }
        let records = payload.dropFirst(3)
        guard records.count % 4 == 0 else { return nil }
        var out: [DTC] = []
        var i = records.startIndex
        while i < records.endIndex {
            let hi = records[i], lo = records[i + 1], ft = records[i + 2], st = records[i + 3]
            if hi != 0 || lo != 0 || ft != 0 { out.append(DTC(code: code(hi, lo), failureType: ft, status: st)) }
            i += 4
        }
        return out
    }
}

/// Ответ на чтение идентификатора блока `22 F1xx` → текст (номер детали JLR `HPLA-14F041-AB`, версия программы,
/// название системы). Только печатные ASCII-символы; пустой или непечатный ответ — `nil`.
public enum ModuleIdentification {
    public static func text(_ payload: [UInt8], did: UInt16) -> String? {
        guard payload.count > 3, payload[0] == 0x62,
              payload[1] == UInt8(did >> 8), payload[2] == UInt8(did & 0xFF) else { return nil }
        let bytes = payload.dropFirst(3).filter { $0 != 0x00 && $0 != 0xFF }
        guard !bytes.isEmpty, bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    /// VIN из ответа `49 02 01 …` (стандарт OBD, 17 знаков). Только для отчёта: в журнал не пишется.
    public static func vin(_ payload: [UInt8]) -> String? {
        guard payload.count >= 3, payload[0] == 0x49, payload[1] == 0x02 else { return nil }
        let chars = payload.dropFirst(3).filter { (0x30...0x5A).contains($0) }
        guard chars.count >= 17 else { return nil }
        return String(decoding: chars.suffix(17), as: UTF8.self)
    }

    /// Похоже ли на VIN (17 знаков без I, O, Q) — такое в журнал не пишем, даже если пришло «не туда».
    public static func looksLikeVIN(_ s: String) -> Bool {
        s.range(of: "[A-HJ-NPR-Z0-9]{17}", options: .regularExpression) != nil
    }
}

/// Стандартный `0101` (Monitor status since DTCs cleared): байт A — бит 7 «лампа Check Engine горит»,
/// биты 0–6 — сколько у двигателя подтверждённых ошибок OBD. Один запрос — без чтения самих кодов.
public struct EngineMILStatus: Equatable, Sendable {
    public let milOn: Bool
    public let codeCount: Int

    public init?(data: [UInt8]) {
        guard let a = data.first else { return nil }
        milOn = a & 0x80 != 0
        codeCount = Int(a & 0x7F)
    }
}
