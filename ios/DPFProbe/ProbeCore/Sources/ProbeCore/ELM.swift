import Foundation

/// Собирает ответы ELM327 из фрагментов BLE-уведомлений.
/// Ответ считается законченным, когда пришёл символ приглашения `>`.
public struct ELMFrameAssembler {
    public private(set) var pending = ""
    public let maxPendingBytes: Int
    public private(set) var overflowCount = 0

    public init(maxPendingBytes: Int = 8192) {
        self.maxPendingBytes = maxPendingBytes
    }

    /// Добавляет очередной фрагмент и возвращает все ответы, которые теперь закончены.
    public mutating func append(_ data: Data) -> [String] {
        let chunk = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\u{0}", with: "")
        pending += chunk
        var completed: [String] = []
        while let idx = pending.firstIndex(of: ">") {
            completed.append(String(pending[..<idx]))
            pending = String(pending[pending.index(after: idx)...])
        }
        if pending.utf8.count > maxPendingBytes {
            pending = ""
            overflowCount += 1
        }
        return completed
    }

    public mutating func reset() {
        pending = ""
    }
}

public enum ELMStatus: String, Codable, Equatable, Sendable {
    case ok
    case noData = "no_data"
    case stopped
    case unknownCommand = "unknown_command"
    case unableToConnect = "unable_to_connect"
    case busError = "bus_error"
    case canError = "can_error"
    case bufferFull = "buffer_full"
    case busInitError = "bus_init_error"
    case empty
}

public struct ELMReply: Equatable, Sendable {
    public let status: ELMStatus
    /// Полезные строки ответа: без эха команды и служебных строк вроде `SEARCHING...`.
    public let lines: [String]
}

public enum ELMParser {
    /// Верхний регистр, без пробелов: `01 0c` → `010C`.
    public static func normalize(_ s: String) -> String {
        s.uppercased().filter { !$0.isWhitespace }
    }

    public static func parse(raw: String, command: String) -> ELMReply {
        let cmd = normalize(command)
        var lines = raw
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Эхо команды (если адаптер его не отключил).
        if let first = lines.first, normalize(first) == cmd {
            lines.removeFirst()
        }

        let upper = lines.map { $0.uppercased() }
        let joined = upper.joined(separator: "\n")

        let status: ELMStatus
        if upper.contains(where: { $0.hasPrefix("BUS INIT") && $0.contains("ERROR") }) {
            status = .busInitError
        } else if joined.contains("NO DATA") {
            status = .noData
        } else if joined.contains("UNABLE TO CONNECT") {
            status = .unableToConnect
        } else if joined.contains("STOPPED") {
            status = .stopped
        } else if joined.contains("BUS ERROR") {
            status = .busError
        } else if joined.contains("CAN ERROR") {
            status = .canError
        } else if joined.contains("BUFFER FULL") {
            status = .bufferFull
        } else if upper.contains("?") {
            status = .unknownCommand
        } else {
            status = .ok
        }

        let useful = lines.filter {
            let u = $0.uppercased()
            return !u.hasPrefix("SEARCHING") && !u.hasPrefix("BUS INIT")
        }
        if status == .ok && useful.isEmpty {
            return ELMReply(status: .empty, lines: [])
        }
        return ELMReply(status: status, lines: useful)
    }
}
