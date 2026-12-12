import Foundation

/// Уровень масла по методике JLR (`reports/OIL_LEVEL_JLR_SPEC.md`; редакция 1 — 04.12.2026, кнопка «Замерить»;
/// редакция 2 — 05.12.2026, автозамер: кнопку на машине нажать не успевали, адаптер засыпает через 5–85 с).
///
/// Методика (руководство L494 2017 «Oil Level Check», руководство владельца, WSM 303-01A TDV6 Gen 2): ровное место,
/// P, стояночный тормоз, двигатель заглушен около 10 мин, зажигание включено без пуска. Приборка в обычном меню
/// показывает сохранённое в блоке среднее; `2203E6` — скорее живой («фактический») уровень, как сервисный режим.
/// Поэтому мерить можно и утром на холодном масле: у каждого замера хранится температура масла.
///
/// Автозамер: адаптер подключился, блок ответил «обороты 0» (сразу или позже — `AutoWatch`), с остановки двигателя
/// 15 мин и больше — один раз `2203E6` + `2203F2` + `015C`. Один сохранённый замер на стоянку.
public struct OilJLRSample: Codable, Equatable, Sendable {
    public var date: Date
    /// Уровень, мм (`2203E6`, байт A).
    public var levelMM: Int
    /// Объём по расчёту блока, л (`2203F2`, A ÷ 10). На заглушенном двигателе, вероятно, завышен.
    public var volumeL: Double?
    /// Сколько минут двигатель был заглушен (nil — остановку приложение не видело).
    public var standingMin: Int?
    /// Температура масла `015C` в момент замера, °C.
    public var oilC: Double?
    /// Последний известный одометр, км.
    public var odometerKm: Int?
    /// false — остановку приложение не видело (связь пропала на работающем двигателе), стоянка считана
    /// от последнего момента, когда двигатель был виден работающим, и может быть завышена. nil — замеры сборки 11.
    public var stopExact: Bool?

    public init(date: Date, levelMM: Int, volumeL: Double?, standingMin: Int?, oilC: Double?, odometerKm: Int?,
                stopExact: Bool? = nil) {
        self.date = date; self.levelMM = levelMM; self.volumeL = volumeL
        self.standingMin = standingMin; self.oilC = oilC; self.odometerKm = odometerKm; self.stopExact = stopExact
    }
}

public enum OilJLR {
    /// Что уходит в блок двигателя (7E0) при автозамере: уровень и объём, по одному разу (плюс `015C` — температура).
    public static let commands = ["2203E6", "2203F2"]
    /// Автозамер — только если с остановки прошло столько минут (решение владельца 05.12; по JLR — около 10 мин).
    public static let autoMinStandingMinutes = 15
    /// Сколько последних замеров на экране «Масло по JLR»; остальные — в «Журнале замеров».
    public static let recentCount = 3
    /// Сколько замеров хранится.
    public static let historyLimit = 100
    /// Сколько последних замеров на графике: под каждой точкой — температура масла, больше не помещается.
    public static let chartCount = 10
    /// Шкала графика, мм: постоянная, чтобы 2 мм не выглядели обрывом. Значение вне шкалы — шкала расширяется.
    public static let chartScale: ClosedRange<Double> = 125...155

    /// Итог попытки автозамера — поле `result` события журнала `oil_level_jlr`.
    public enum Result: String, Sendable {
        case saved
        /// Блок ответил 0 — «нет данных» (предположение: блок только проснулся или уровень не успокоился).
        case notReady = "not_ready"
        case noAnswer = "no_answer"
        /// Стоял меньше `autoMinStandingMinutes` — в блок ничего не уходит.
        case tooEarly = "too_early"
    }

    /// Ответ блока на `2203E6`: число больше 0 — замер; 0 — данных нет; нет ответа — блок не ответил.
    public static func result(levelMM: Int?) -> Result {
        guard let l = levelMM else { return .noAnswer }
        return l > 0 ? .saved : .notReady
    }

    /// Сколько минут двигатель заглушен — от последней остановки, которую видело приложение.
    public static func standingMinutes(lastEngineOffAt: Date?, now: Date) -> Int? {
        guard let off = lastEngineOffAt, off <= now else { return nil }
        return Int(now.timeIntervalSince(off) / 60)
    }

    /// Когда заглушили двигатель. Приложение видело, как обороты упали, — `lastEngineOffAt` не раньше последнего момента
    /// работы, время точное. Связь пропала на работающем двигателе — остановкой считается последний момент, когда
    /// двигатель был виден работающим (`exact = false`). Нет ни того ни другого — после установки, до первой поездки.
    public static func stopMoment(lastEngineOffAt off: Date?, lastRunSeenAt run: Date?) -> (date: Date?, exact: Bool) {
        if let off, run.map({ off >= $0 }) ?? true { return (off, true) }
        if let run { return (run, false) }
        return (nil, false)
    }

    /// Что делать при подключении. nil — двигатель работает или обороты не прочитались: обычная поездка, ничего не пишем.
    public enum AutoDecision: Equatable, Sendable {
        case measure
        case tooEarly(minutes: Int)
        /// За эту стоянку замер уже сохранён.
        case alreadySaved
    }

    /// Ожидание блока двигателя в течение подключения (с 12.12.2026). На зажигании без пуска блок первые 4–50 с
    /// отвечает на `010C` «CAN ERROR» / «NO DATA» (журналы 24.11–12.12.2026: 11 таких подключений, «обороты 0» — через
    /// 1–50 с). До сборки 21 решение принималось по первому `010C` и терялось молча. Теперь решение — по первому
    /// ответу «обороты 0» за всё подключение; двигатель работает — замера нет до следующего подключения.
    /// Блок не ответил на сам замер (`no_answer`) — ещё попытка, всего до `maxAttempts`.
    ///
    /// Ожидание датчика масла (с 12.12.2026, сборка 22). Сборка 21, 12.12 в 15:30 и 18:04: блок ответил «обороты 0»,
    /// но `2203E6` = 0 и `015C` = 00 — датчик масла ещё не ожил. По журналам 24.11–12.12 `015C` сразу после пробуждения
    /// блока всегда 00 и становится настоящей позже (03.12 в 13:48 — за 14 с до пуска при оборотах 0). Поэтому после
    /// `not_ready` попытка не тратится: ждём, пока `015C` станет настоящей (`noteOilTemp`), и мерим снова — не раньше
    /// чем через `retryGapSeconds` после прошлой попытки (03.12 в 15:55 уровень пришёл через 4 с после температуры).
    public struct AutoWatch: Equatable, Sendable {
        public enum Step: Equatable, Sendable {
            /// Блок ещё не ответил на обороты или датчик масла не ожил — ждём следующего `010C`.
            case wait
            /// Обороты 0 — принять решение (`autoDecision`).
            case decide
            /// В этом подключении замер больше не нужен.
            case done
        }

        /// Попыток с ответом блока (`no_answer` и `not_ready` на ожившем датчике) за подключение.
        public static let maxAttempts = 3
        /// Не чаще одной попытки за столько секунд, пока датчик ожил, а уровень ещё 0.
        public static let retryGapSeconds: TimeInterval = 5
        public private(set) var finished = false
        public private(set) var attempts = 0
        /// Блок ответил 0, датчик масла ещё не ожил (`015C` = 00) — ждём `noteOilTemp`.
        public private(set) var waitingSensor = false
        /// `015C` стала настоящей температурой при оборотах 0 — датчик ожил.
        public private(set) var sensorAlive = false
        public private(set) var lastAttemptAt: Date?
        /// Отметка «ждём блок» уже записана в журнал (`oil_level_jlr_wait`) — один раз на подключение.
        public var waitLogged = false

        public init() {}

        /// Ответ на `010C`: `answered` — блок ответил, `rpm` — обороты из этого ответа.
        public mutating func noteRPM(answered: Bool, rpm: Double?, now: Date = Date()) -> Step {
            guard !finished else { return .done }
            guard answered, let rpm else { return .wait }
            guard rpm < EngineStopDetector.stoppedBelowRPM else { finished = true; return .done }
            if waitingSensor && !sensorAlive { return .wait }
            if let last = lastAttemptAt, now.timeIntervalSince(last) < Self.retryGapSeconds { return .wait }
            return .decide
        }

        /// Температура масла `015C` из круга опроса (`OilJLR.oilTemperature`: nil — нет ответа или 00).
        /// true — датчик ожил именно сейчас, пока ждали его (для записи в журнал).
        public mutating func noteOilTemp(_ c: Double?) -> Bool {
            guard !finished, !sensorAlive, c != nil else { return false }
            sensorAlive = true
            return waitingSensor
        }

        /// Итог попытки: nil — замер не делался (рано, уже сохранён). `not_ready` до того, как датчик ожил, попытку
        /// не тратит; `no_answer` и `not_ready` на ожившем датчике — ещё попытка, всего до `maxAttempts`.
        public mutating func noteResult(_ r: Result?, now: Date = Date()) {
            lastAttemptAt = now
            if r == .notReady && !sensorAlive { waitingSensor = true; return }
            attempts += 1
            let retry = r == .noAnswer || r == .notReady
            if !retry || attempts >= Self.maxAttempts { finished = true }
        }
    }

    public static func autoDecision(rpm: Double?, stop: Date?, now: Date, savedForStop: Date?) -> AutoDecision? {
        guard let rpm, rpm < EngineStopDetector.stoppedBelowRPM else { return nil }
        guard let stop else { return .measure }
        if let saved = savedForStop, abs(saved.timeIntervalSince(stop)) < 1 { return .alreadySaved }
        let m = standingMinutes(lastEngineOffAt: stop, now: now) ?? 0
        return m < autoMinStandingMinutes ? .tooEarly(minutes: m) : .measure
    }

    /// Температура масла для замера: `015C` = 00 (−40 °C) — блок только проснулся (03.12.2026 15:55), не температура.
    public static func oilTemperature(_ c: Double?) -> Double? {
        guard let c, c > -40 else { return nil }
        return c
    }

    /// История с новым замером: не больше `historyLimit`, старые уходят.
    public static func appending(_ s: OilJLRSample, to h: [OilJLRSample]) -> [OilJLRSample] {
        var out = h
        out.append(s)
        if out.count > historyLimit { out.removeFirst(out.count - historyLimit) }
        return out
    }

    /// Шкала графика: 125–155 мм, расширяется, чтобы крайние точки были видны.
    public static func chartDomain(_ levels: [Int]) -> ClosedRange<Double> {
        var lo = chartScale.lowerBound, hi = chartScale.upperBound
        if let m = levels.min().map(Double.init), m < lo { lo = m - 3 }
        if let m = levels.max().map(Double.init), m > hi { hi = m + 3 }
        return lo...hi
    }

    /// «12 мин» / «2 ч 5 мин» / «9 ч» — сколько двигатель заглушен.
    public static func durationParts(minutes m: Int) -> (hours: Int, minutes: Int) { (m / 60, m % 60) }

    /// Доля шкалы цвета температуры под точкой графика: 0 — 0 °C и ниже (синий), 1 — 80 °C и выше (тёмно-янтарный).
    /// Это только шкала цвета, не норма и не оценка «горячо/холодно».
    public static func temperatureShade(_ c: Double) -> Double { min(max(c / 80, 0), 1) }
}
