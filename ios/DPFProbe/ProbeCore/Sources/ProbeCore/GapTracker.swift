import Foundation

/// Считает пропуски опроса: интервалы между успешными ответами длиннее порога.
public struct GapTracker: Sendable {
    public var threshold: TimeInterval
    public private(set) var lastSuccess: Date?
    public private(set) var gapCount = 0
    public private(set) var maxGap: TimeInterval = 0

    public init(threshold: TimeInterval) {
        self.threshold = threshold
    }

    /// Отмечает успешный ответ. Возвращает длину пропуска, если он превысил порог.
    public mutating func recordSuccess(at t: Date) -> TimeInterval? {
        defer { lastSuccess = t }
        guard let prev = lastSuccess else { return nil }
        let dt = t.timeIntervalSince(prev)
        maxGap = max(maxGap, dt)
        guard dt > threshold else { return nil }
        gapCount += 1
        return dt
    }

    /// Новая сессия связи: первый ответ после переподключения не считается пропуском,
    /// время без связи учитывается отдельно, событиями отключения.
    public mutating func startNewSession() {
        lastSuccess = nil
    }

    public mutating func reset() {
        lastSuccess = nil
        gapCount = 0
        maxGap = 0
    }
}
