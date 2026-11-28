import Foundation

/// Напряжение бортсети: команда адаптера `ATRV` — vLinker сам меряет напряжение на разъёме OBD
/// (аккумулятор, при работающем двигателе — генератор). К блокам машины ничего не отправляется.
public enum BoardVoltage {
    /// «12.6V», «14.2 V», «12,6V» → вольты. Неправдоподобное (меньше 5 или больше 20 В) — nil.
    public static func parse(_ raw: String) -> Double? {
        for line in raw.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
            var s = line.uppercased().filter { !$0.isWhitespace }
            guard s.hasSuffix("V") else { continue }
            s.removeLast()
            s = s.replacingOccurrences(of: ",", with: ".")
            guard let v = Double(s), v >= 5, v <= 20 else { continue }
            return v
        }
        return nil
    }
}

/// Ориентиры напряжения бортсети L494 (руководство JLR L494 2017, Battery and Charging System):
/// «умная» зарядка — блок BCM/GWM по датчику аккумулятора (BMS) держит напряжение генератора
/// «между 12,6 и 15 В, в зависимости от состояния аккумулятора, температуры и нагрузки»;
/// при сбое датчика — фиксированные 14 В и лампа зарядки; при авто-стопе двигатель заводится сам,
/// если аккумулятор опустился ниже 11,0 В. Без двигателя: 12,6 В — заряжен, 12,2 В — около половины.
/// Пороги ниже — запас вокруг этих цифр; согласованы с владельцем 19.11.2026.
public enum VoltageNorms {
    public enum Level: String, Sendable {
        /// Двигатель работает — генератор не заряжает; заглушен — аккумулятор разряжен.
        case lowCritical
        case lowAttention
        case normal
        case highAttention
        /// Перезаряд — неисправен регулятор генератора.
        case highCritical
    }

    public struct Bands: Sendable, Equatable {
        public let criticalBelow: Double
        public let attentionBelow: Double
        public let attentionAbove: Double
        public let criticalAbove: Double
    }

    /// Двигатель работает (обороты ≥ 400): генератор.
    public static let running = Bands(criticalBelow: 12.0, attentionBelow: 12.4, attentionAbove: 15.2, criticalAbove: 15.5)
    /// Двигатель заглушен, зажигание включено: аккумулятор.
    public static let engineOff = Bands(criticalBelow: 11.8, attentionBelow: 12.3, attentionAbove: 15.2, criticalAbove: 15.5)

    public static func bands(engineRunning: Bool) -> Bands { engineRunning ? running : engineOff }

    public static func isEngineRunning(rpm: Double?) -> Bool { (rpm ?? 0) >= 400 }

    public static func level(_ volts: Double, engineRunning: Bool) -> Level {
        let b = bands(engineRunning: engineRunning)
        if volts < b.criticalBelow { return .lowCritical }
        if volts < b.attentionBelow { return .lowAttention }
        if volts > b.criticalAbove { return .highCritical }
        if volts > b.attentionAbove { return .highAttention }
        return .normal
    }
}
