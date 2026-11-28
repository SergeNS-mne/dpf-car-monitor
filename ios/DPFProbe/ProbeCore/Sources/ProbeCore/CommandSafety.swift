import Foundation

/// Белый список команд: приложение может только читать.
/// Всё, что не разрешено явно, отклоняется до отправки в адаптер.
public enum CommandSafety {
    public enum Verdict: Equatable, Sendable {
        case allowed(String)
        case rejected(String)
    }

    /// AT-команды только для чтения и настройки формата ответа на время сессии
    /// (сбрасываются при отключении питания адаптера, в память не пишутся).
    public static let allowedAT: Set<String> = [
        "ATI", "AT@1", "ATRV", "ATDP", "ATDPN",
        "ATE0", "ATS0", "ATL0", "ATH0", "ATH1",
        // Чтение ошибок блоков (20.11.2026): приём ответов — снова автоматически; управление потоком
        // длинных ответов — своё / по умолчанию. Только настройки адаптера, в машину не уходят.
        "ATAR", "ATFCSM0", "ATFCSM1",
    ]

    public static func check(_ raw: String) -> Verdict {
        let c = ELMParser.normalize(raw)
        guard !c.isEmpty else { return .rejected("пустая команда") }

        if c.hasPrefix("AT") {
            if allowedAT.contains(c) { return .allowed(c) }
            // ATSH — адрес ЭБУ для следующих запросов (только на время сессии):
            // 3 знака (11 бит), 6 знаков, 8 знаков (29 бит).
            if c.hasPrefix("ATSH") {
                let addr = c.dropFirst(4)
                if [3, 6, 8].contains(addr.count), addr.allSatisfy(\.isHexDigit) {
                    return .allowed(c)
                }
            }
            // Чтение ошибок блоков: принимать ответы только от адреса блока (ATCRA), куда слать кадры
            // управления потоком (ATFCSH) и что в них (ATFCSD, 1–5 байт). Только настройки адаптера на время сессии.
            if c.hasPrefix("ATCRA") || c.hasPrefix("ATFCSH") {
                let addr = c.dropFirst(c.hasPrefix("ATCRA") ? 5 : 6)
                if addr.count == 3, addr.allSatisfy(\.isHexDigit) { return .allowed(c) }
            }
            if c.hasPrefix("ATFCSD") {
                let data = c.dropFirst(6)
                if (2...10).contains(data.count), data.count % 2 == 0, data.allSatisfy(\.isHexDigit) {
                    return .allowed(c)
                }
            }
            return .rejected("\(c): AT-команда не из списка разрешённых")
        }

        guard c.allSatisfy(\.isHexDigit) else {
            return .rejected("\(c): не похоже на OBD-команду")
        }
        switch c.prefix(2) {
        case "03", "07", "0A":
            // Чтение ошибок OBD: сохранённые, ожидающие, постоянные. Без параметров.
            if c.count == 2 { return .allowed(c) }
        case "19":
            // Чтение ошибок блока UDS: только 19 02 <маска состояния> (ReadDTCInformation, reportDTCByStatusMask).
            if c.count == 6, c.hasPrefix("1902") { return .allowed(c) }
        case "01":
            // 01 + PID, необязательно + цифра «сколько ответов ждать».
            if c.count == 4 || c.count == 5 { return .allowed(c) }
        case "09":
            if c.count == 4 { return .allowed(c) }
        case "22":
            // ReadDataByIdentifier: один или несколько DID по 2 байта.
            if c.count >= 6, (c.count - 2) % 4 == 0 { return .allowed(c) }
        default:
            break
        }
        return .rejected("\(c): разрешено только чтение (сервисы 01, 03, 07, 09, 0A, 19 02, 22)")
    }
}

/// Запросы, ответ на которые может содержать VIN или идентификаторы ЭБУ.
/// Содержимое таких ответов не пишется в журнал (только длина).
public enum IdentifierRedaction {
    /// Mode 09 (VIN, calibration ID, имя ЭБУ) и UDS 22 F180–F19F (идентификация ЭБУ, `F190` — VIN).
    public static func isIdentifierRequest(_ command: String) -> Bool {
        guard let req = OBD.requestBytes(command), let service = req.first else { return false }
        if service == 0x09 { return true }
        if service == 0x22 {
            // Несколько DID в одном запросе: достаточно одного идентификационного.
            var i = 1
            while i + 1 < req.count {
                if req[i] == 0xF1 && (0x80...0x9F).contains(req[i + 1]) { return true }
                i += 2
            }
        }
        return false
    }

    /// Похож ли сам ответ на ответ с идентификатором (на случай, если он опоздал и пришёл к другой команде):
    /// строка начинается с `49` (ответ Mode 09) или `62 F18x/F19x` (ответ 22 F18x/F19x).
    public static func looksLikeIdentifierResponse(_ raw: String) -> Bool {
        for line in raw.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
            var s = ELMParser.normalize(String(line))
            if let colon = s.firstIndex(of: ":"), s.distance(from: s.startIndex, to: colon) <= 2 {
                s = String(s[s.index(after: colon)...])   // «0:49…» — первый кадр многокадрового ответа
            }
            if s.hasPrefix("49") || s.hasPrefix("62F18") || s.hasPrefix("62F19") { return true }
        }
        return false
    }

    public static func placeholder(forLength n: Int) -> String { "<скрыто: \(n) симв.>" }
}

/// Правило самого приложения DPF Monitor (строже общего белого списка, который нужен и инструментам Mac):
/// только чтение И никаких запросов VIN/идентификаторов ЭБУ — приложению они не нужны,
/// поэтому такие ответы не могут появиться в журнале.
public enum AppCommandPolicy {
    public static func check(_ raw: String) -> CommandSafety.Verdict {
        let verdict = CommandSafety.check(raw)
        guard case .allowed(let cmd) = verdict else { return verdict }
        if IdentifierRedaction.isIdentifierRequest(cmd) {
            return .rejected("\(cmd): VIN и идентификаторы ЭБУ приложению не нужны и не запрашиваются")
        }
        return verdict
    }
}

/// Правило экрана «Ошибки» (решение владельца 20.11.2026): то же, что `AppCommandPolicy`, но для отчёта можно
/// прочитать VIN (`0902`) и идентификацию блока — номер детали (`F113`, `F111`), версию программы (`F188`) и
/// название системы (`F197`). Серийный номер блока (`F18C`) и прочие идентификаторы — нет. Только из чтения ошибок,
/// не из опроса; VIN — только в отчёт, не в журнал.
public enum ErrorScanPolicy {
    public static let identificationDIDs: Set<String> = ["22F113", "22F111", "22F188", "22F197"]

    public static func check(_ raw: String) -> CommandSafety.Verdict {
        let verdict = CommandSafety.check(raw)
        guard case .allowed(let cmd) = verdict else { return verdict }
        if cmd == "0902" || identificationDIDs.contains(cmd) { return verdict }
        return AppCommandPolicy.check(cmd)
    }
}

/// Стирание ошибок (решение владельца 20.11.2026): отдельный путь только для кнопок «Стереть ошибки блока» и
/// «Стереть все ошибки» экрана «Диагностика». Кроме команд адаптеру и чтения — только стирание:
/// `04` (стандарт OBD, двигатель/коробка), `14FFFFFF` (UDS ClearDiagnosticInformation, все ошибки одного блока)
/// и `14` + номер одной ошибки (3 байта, «Стереть только эту ошибку»; не всякий блок поддерживает — тогда отказ 7F 14).
/// Общий белый список (`CommandSafety`) их по-прежнему отклоняет: из опроса и списка команд стирание невозможно.
/// Условия (двигатель заглушен, зажигание включено, подтверждение) проверяет приложение до вызова.
public enum ClearCodesPolicy {
    public static let clearCommands: Set<String> = ["04", "14FFFFFF"]

    public static func check(_ raw: String) -> CommandSafety.Verdict {
        let c = ELMParser.normalize(raw)
        if clearCommands.contains(c) { return .allowed(c) }
        // Одна ошибка: 14 + 3 байта номера (код и тип неисправности).
        if c.count == 8, c.hasPrefix("14"), c.allSatisfy(\.isHexDigit) { return .allowed(c) }
        return ErrorScanPolicy.check(c)
    }
}
