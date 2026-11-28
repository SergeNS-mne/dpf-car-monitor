import Foundation

/// «Машину заглушили»: перед тем как адаптер пропал, ЭБУ несколько раз подряд ответил «обороты 0, скорость 0».
///
/// Зачем: без тихого звука (с 19.11.2026) iOS приостанавливает приложение, как только адаптер пропал, —
/// трёхминутный таймер сна стоит, и плашка висит со старыми цифрами, пока телефон не возьмут в руки
/// (поездка 20.11: двигатель заглушен в 12:41:14, адаптер пропал в 12:41:41, плашка ушла только в 12:54).
/// Последние ответы до пропажи приходят, пока приложение ещё работает, — по ним и решаем сразу.
///
/// «Старт-стоп» на светофоре тоже даёт обороты 0, но адаптер при этом не пропадает; как только двигатель
/// снова заведётся, счёт сбрасывается. Пропажа адаптера на ходу (сбой связи) — не «заглушили»: там обороты > 0.
///
/// «Зажигание выключено» (`ignitionOff`): после «обороты 0» адаптер отвечает за блоки NO DATA / ошибкой шины, а сам
/// на связи (тайм-аут — сбой адаптера, его не считаем) — бывает с адаптерами, которые засыпают не сразу или не засыпают вовсе. Тогда запросы к блокам
/// пора прекратить, чтобы не мешать машине уснуть. При «старт-стопе» и включённом зажигании блоки отвечают.
public struct EngineStopDetector: Sendable {
    /// Сколько ответов «обороты 0» подряд нужно (один ответ может быть случайным).
    public static let confirmReadings = 3
    /// Ответ «обороты 0» должен быть не старше этого к моменту пропажи адаптера. С запасом на адаптеры,
    /// которые засыпают не сразу: ЭБУ уже молчит (NO DATA), а адаптер ещё на связи.
    public static let maxAge: TimeInterval = 600
    /// Ниже — двигатель стоит (ЭБУ отвечает ровно 0; прокрутка стартером — сотни оборотов).
    public static let stoppedBelowRPM: Double = 50
    /// Сколько запросов к блокам подряд без ответа после «обороты 0» — зажигание выключено
    /// (меньше одного круга опроса; заводской запрос, на который чужая машина не отвечает, счёт не наберёт —
    /// между ними стандартные запросы отвечают и сбрасывают счёт).
    public static let silentRepliesForIgnitionOff = 6

    public private(set) var stoppedReadings = 0
    public private(set) var lastStoppedAt: Date?
    public private(set) var lastSpeedKmh: Double?
    public private(set) var silentReplies = 0

    public init() {}

    public mutating func noteRPM(_ rpm: Double, at t: Date) {
        if rpm < Self.stoppedBelowRPM {
            stoppedReadings += 1
            lastStoppedAt = t
        } else {
            stoppedReadings = 0
            lastStoppedAt = nil
        }
    }

    public mutating func noteSpeed(_ kmh: Double) {
        lastSpeedKmh = kmh
        if kmh >= 1 {
            stoppedReadings = 0
            lastStoppedAt = nil
        }
    }

    /// Ответ адаптера на запрос к блоку (двигатель, коробка): данные (`answered`) или NO DATA / ошибка CAN.
    /// Тайм-ауты сюда не передаются: это сбой адаптера, а не выключенное зажигание.
    public mutating func noteECUReply(answered: Bool) {
        if answered {
            silentReplies = 0
        } else if engineStopped {
            silentReplies += 1
        }
    }

    /// Двигатель стоит: несколько ответов «обороты 0» подряд, машина не едет.
    public var engineStopped: Bool {
        stoppedReadings >= Self.confirmReadings && (lastSpeedKmh ?? 0) < 1
    }

    /// Двигатель заглушили, и блоки замолчали — зажигание выключено, адаптер ещё на связи.
    public var ignitionOff: Bool {
        engineStopped && silentReplies >= Self.silentRepliesForIgnitionOff
    }

    /// Адаптер пропал в момент `t`: заглушили ли перед этим двигатель.
    public func engineStoppedBeforeLoss(at t: Date) -> Bool {
        guard stoppedReadings >= Self.confirmReadings, let s = lastStoppedAt else { return false }
        guard t.timeIntervalSince(s) <= Self.maxAge else { return false }
        return (lastSpeedKmh ?? 0) < 1
    }

    /// Сколько секунд прошло от последнего «обороты 0» до `t` (для журнала).
    public func secondsSinceStopped(at t: Date) -> Double? {
        lastStoppedAt.map { t.timeIntervalSince($0) }
    }

    public mutating func reset() {
        stoppedReadings = 0
        lastStoppedAt = nil
        lastSpeedKmh = nil
        silentReplies = 0
    }
}

/// Ожидание повторного запуска после выключения зажигания (адаптер не уснул). В машину ничего не отправляем,
/// пока напряжение на разъёме (`ATRV` меряет сам адаптер) стоит ровно. Изменилось заметно — что-то произошло
/// (стартер даёт провал, зажигание — скачок): один запрос оборотов. Обороты ≥ 400 — завели, при любом напряжении
/// (после запуска «умная» зарядка JLR может держать и 12,7 В). Выше `runningVolts` — завели, без запроса.
public struct RestartWatch: Sendable {
    /// Насколько должно измениться напряжение, чтобы спросить обороты (шум `ATRV` — 0,1 В).
    public static let changeVolts = 0.3
    /// Выше — генератор заряжает, двигатель работает (заглушен — 12,x В).
    public static let runningVolts = 13.2
    /// Не чаще одного запроса оборотов за столько секунд (пока крутит стартер, напряжение скачет).
    public static let minProbeInterval: TimeInterval = 2

    public enum Action: Equatable, Sendable {
        case wait       // ничего не произошло — в машину ничего не отправляем
        case probeRPM   // напряжение изменилось — один запрос оборотов
        case restarted  // генератор заряжает — завели
    }

    public private(set) var baseline: Double?
    public private(set) var lastProbeAt: Date?
    public private(set) var probes = 0

    public init() {}

    public mutating func noteVoltage(_ v: Double, at t: Date) -> Action {
        if v >= Self.runningVolts { return .restarted }
        guard let b = baseline else {
            baseline = v
            return .wait
        }
        guard abs(v - b) >= Self.changeVolts - 1e-9 else { return .wait }
        if let p = lastProbeAt, t.timeIntervalSince(p) < Self.minProbeInterval { return .wait }
        lastProbeAt = t
        probes += 1
        baseline = v   // следующий запрос — только при новом изменении
        return .probeRPM
    }

    /// Ответ на запрос оборотов: завели ли.
    public static func isRestart(rpm: Double?) -> Bool { VoltageNorms.isEngineRunning(rpm: rpm) }
}
