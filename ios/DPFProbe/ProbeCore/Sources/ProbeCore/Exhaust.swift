import Foundation

/// Температуры выхлопных газов, банк 1 (стандартный PID 0178, J1979).
/// Байт A — какие датчики поддерживаются (биты 0–3 → датчики 1–4), далее по 2 байта на датчик:
/// °C = (X·256 + Y) / 10 − 40. Тот же разбор, что проверен у Codex на машине (`decode_live`).
public struct ExhaustTemps: Equatable, Sendable {
    /// Номер датчика (1–4) → °C, только поддерживаемые.
    public let celsius: [Int: Double]

    /// Готовые значения — из профиля машины.
    public init(celsius: [Int: Double]) { self.celsius = celsius }

    /// `data` — 9 байт после `41 78`.
    public init?(data: [UInt8]) {
        guard data.count == 9 else { return nil }
        var out: [Int: Double] = [:]
        for i in 0..<4 where data[0] & (1 << i) != 0 {
            let raw = Int(data[1 + 2 * i]) << 8 | Int(data[2 + 2 * i])
            out[i + 1] = Double(raw) / 10 - 40
        }
        celsius = out
    }

    /// Самая высокая из температур: во время активной регенерации это температура у фильтра (~600 °C).
    public var maxCelsius: Double? { celsius.values.max() }
}

/// Давление на сажевом фильтре, банк 1 (стандартный PID 017A).
/// Байт A — поддержка (бит 0 — перепад, 1 — на входе, 2 — на выходе), далее по 2 байта, ÷100 кПа;
/// перепад — со знаком.
public struct DPFPressure: Equatable, Sendable {
    public let deltaKPa: Double?
    public let inletKPa: Double?
    public let outletKPa: Double?

    /// Готовые значения — из профиля машины.
    public init(deltaKPa: Double?, inletKPa: Double?, outletKPa: Double?) {
        self.deltaKPa = deltaKPa; self.inletKPa = inletKPa; self.outletKPa = outletKPa
    }

    /// `data` — 7 байт после `41 7A`.
    public init?(data: [UInt8]) {
        guard data.count == 7 else { return nil }
        func word(_ i: Int) -> Int { Int(data[1 + 2 * i]) << 8 | Int(data[2 + 2 * i]) }
        deltaKPa = data[0] & 0x01 != 0 ? Double(Int16(truncatingIfNeeded: word(0))) / 100 : nil
        inletKPa = data[0] & 0x02 != 0 ? Double(word(1)) / 100 : nil
        outletKPa = data[0] & 0x04 != 0 ? Double(word(2)) / 100 : nil
    }
}

/// Оценка перепада давления на фильтре. Нормы JLR для работающего двигателя не публикует, поэтому
/// используются общепринятые ориентиры (Snap-on и др.) и **только на холостом ходу**: в движении
/// перепад зависит от расхода газов и с порогом не сравнивается.
public enum DPFPressureNorms {
    public enum Level: String, Sendable {
        case normal, elevated, high
    }

    /// До 1,0 кПа — норма для чистого фильтра на холостых (2–10 мбар).
    public static let normalMaxKPa = 1.0
    /// 1,0–3,0 кПа — повышен (фильтр набирает сажу; перед регенерацией нормально); выше — высокий.
    public static let elevatedMaxKPa = 3.0
    /// Правдоподобный диапазон перепада: небольшой минус — смещение нуля датчика; больше 100 кПа — сбой.
    public static let plausibleRangeKPa: ClosedRange<Double> = -0.5...100

    public static func isPlausible(_ kPa: Double) -> Bool { plausibleRangeKPa.contains(kPa) }

    /// nil — значение неправдоподобно (сбой датчика или ответа): «норму» в этом случае не показываем.
    public static func idleLevel(_ kPa: Double) -> Level? {
        guard isPlausible(kPa) else { return nil }
        return kPa <= normalMaxKPa ? .normal : (kPa <= elevatedMaxKPa ? .elevated : .high)
    }

    /// Холостой ход: обороты 450–1000, машина стоит.
    public static func isIdle(rpm: Double?, speedKmh: Double?) -> Bool {
        guard let rpm, let speedKmh else { return false }
        return (450...1000).contains(rpm) && speedKmh == 0
    }

    public static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

/// Нуль датчика перепада (решение владельца 23.11.2026) — по методике JLR (руководство TDV6 3.0, 309-00):
/// - блок двигателя сам проверяет датчик после поездки, на заглушённом горячем двигателе («rationality check in afterrun»);
///   больше 55 гПа (5,5 кПа) — датчик вне допуска (P2453-28);
/// - диагност проверяет напряжение датчика `03DB` при включённом зажигании: ниже 800 мВ.
/// У этой машины после каждой остановки 20–22.11 перепад ровно 0,3 кПа (не спадает — это не остаточное давление,
/// а смещение нуля). Его вычитаем из перепада на холостых.
public enum DPFZero {
    public static let maxOffsetKPa = 5.5
    public static let maxIgnitionOnVolts = 0.8
    /// Сколько замеров после остановки нужно для нуля.
    public static let minSamples = 3
    public static let voltsCommand = "2203DB"

    /// `03DB` — напряжение датчика перепада: (A·256+B)·12207/2 500 000 В (10 бит на 5 В; профиль Car Scanner,
    /// проверено 21.11: на холостых 0,55 В — около нуля датчика, у владельца L494 на форуме 0,547 В при 0 кПа).
    public static func volts(_ data: [UInt8]) -> Double? {
        guard data.count == 2 else { return nil }
        return Double(Int(data[0]) << 8 | Int(data[1])) * 12_207 / 2_500_000
    }

    public struct State: Codable, Equatable, Sendable {
        /// Смещение нуля, кПа — медиана замеров `017A` после последней остановки.
        public var offsetKPa: Double?
        /// Напряжение `03DB` при включённом зажигании и заглушённом двигателе, В.
        public var volts: Double?
        public var at: Date?
        public init() {}

        /// Вне допуска JLR: нуль больше 5,5 кПа по модулю или напряжение при включённом зажигании 0,8 В и выше.
        public var outOfSpec: Bool {
            (offsetKPa.map { abs($0) > maxOffsetKPa } ?? false) || (volts.map { $0 >= maxIgnitionOnVolts } ?? false)
        }
    }

    /// Перепад с поправкой на нуль. Нуль вне допуска — не вычитаем (датчику не верим).
    public static func corrected(_ kPa: Double, state: State) -> Double {
        guard let z = state.offsetKPa, !state.outOfSpec else { return kPa }
        return kPa - z
    }
}
