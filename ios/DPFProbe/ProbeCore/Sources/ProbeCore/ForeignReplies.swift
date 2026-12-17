import Foundation

/// Чужие ответы адаптера: iOS делит одно BLE-соединение между приложениями, и ответы на запросы другого
/// приложения (Car Scanner) приходят и нам — без нашего запроса (`elm_unsolicited`). Поток таких ответов —
/// признак, что с адаптером сейчас говорит другое приложение; дальше опрашивать — мешать друг другу
/// (решение владельца 12.12.2026: в этом случае самому уходить на паузу, как по кнопке).
///
/// Порог по журналам 12.12.2026: в обычной работе чужих ответов не больше 4 за 30 с (31 файл, обе машины);
/// при открытом Car Scanner — 13, 125 и 286 за 30 с.
public struct ForeignReplyDetector {
    public static let defaultThreshold = 10
    public static let defaultWindow: TimeInterval = 30

    public let threshold: Int
    public let window: TimeInterval
    private var times: [TimeInterval] = []

    public init(threshold: Int = defaultThreshold, window: TimeInterval = defaultWindow) {
        self.threshold = threshold
        self.window = window
    }

    /// Сколько чужих ответов за последнее окно.
    public var count: Int { times.count }

    /// Отметить чужой ответ (`t` — монотонное время, с). true — порог достигнут (окно после этого очищается).
    public mutating func note(at t: TimeInterval) -> Bool {
        times.append(t)
        times.removeAll { t - $0 > window }
        guard times.count >= threshold else { return false }
        times.removeAll()
        return true
    }

    public mutating func reset() { times.removeAll() }
}

/// Свои опоздавшие ответы: команду оборвали (пауза опроса, тайм-аут), а адаптер всё равно договорил —
/// ответ приходит без нашего запроса, как чужой. На каждую оборванную команду — не больше одного такого
/// ответа и в первые секунды. Их нельзя считать признаком Car Scanner: у тестировщика 17.12.2026 приложение
/// каждую секунду обрывало свою команду (круг чтения VIN), получало на неё ответ и через 10 с ставило себя
/// на паузу «работает другое приложение», хотя Car Scanner был закрыт.
public struct OwnLateReplies {
    /// Сколько ждать опоздавший ответ после обрыва, с. По журналу 17.12 он приходил через 5–50 мс.
    public static let defaultTTL: TimeInterval = 3

    public let ttl: TimeInterval
    private var deadlines: [TimeInterval] = []

    public init(ttl: TimeInterval = defaultTTL) { self.ttl = ttl }

    /// Сколько опоздавших ответов ещё ждём (без учёта срока).
    public var pending: Int { deadlines.count }

    /// Команду оборвали в момент `t` — может прийти один опоздавший ответ.
    public mutating func expect(at t: TimeInterval) { deadlines.append(t + ttl) }

    /// Пришёл ответ без запроса в момент `t`. true — это ждавшийся свой ответ (засчитан и снят).
    public mutating func claim(at t: TimeInterval) -> Bool {
        deadlines.removeAll { $0 < t }
        guard !deadlines.isEmpty else { return false }
        deadlines.removeFirst()
        return true
    }

    public mutating func reset() { deadlines.removeAll() }
}
