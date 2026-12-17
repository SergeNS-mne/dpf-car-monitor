import Foundation

/// Где на машине стоят датчики температуры выхлопа — номера датчиков в стандартном PID `0178` (банк 1, 1–4).
/// Машинозависимо, поэтому берётся из профиля (`exhaustSensors`). Для L494 TDV6 Gen 2 — по названиям кодов
/// руководства JLR: P0544/P2080 — датчик 1 (турбина), P242A/P242B — датчик 3 (выход окислительного катализатора),
/// P246E/P246F — датчик 4 (после сажевого фильтра).
public struct ExhaustSensorPositions: Codable, Equatable, Sendable {
    /// Перед турбиной.
    public var turbineIn: Int
    /// После окислительного катализатора — он же вход в сажевый фильтр.
    public var docOut: Int
    /// После сажевого фильтра.
    public var dpfOut: Int
    /// Откуда известно.
    public var source: String?

    public init(turbineIn: Int, docOut: Int, dpfOut: Int, source: String? = nil) {
        self.turbineIn = turbineIn
        self.docOut = docOut
        self.dpfOut = dpfOut
        self.source = source
    }
}

/// Как окислительный катализатор работал «печкой» в одном активном прожиге — только цифры, без оценки
/// (порогов для этой машины пока нет; см. README_FOR_AI, `regen_record`).
/// Основа: JLR L494 — цель 600 °C на входе в фильтр, ЭБУ проверяет катализатор по температуре на его выходе
/// во время активного прожига (P0420); мастера по дизелям — выход катализатора должен быть самым горячим,
/// после фильтра — не сильно горячее, чем перед ним.
public struct CatalystCheck: Codable, Equatable, Sendable {
    /// Медиана температуры после катализатора (вход в фильтр), °C.
    public var docOutC: Double?
    /// Медиана разницы «после катализатора − перед турбиной», °C. В обычной езде она отрицательная
    /// (газ остывает в турбине), при прожиге — положительная: тепло даёт катализатор.
    public var docRiseC: Double?
    /// Медиана разницы «после фильтра − после катализатора», °C: пока горит сажа — немного выше нуля.
    public var dpfOutMinusInC: Double?
    /// Через сколько секунд от начала прожига после катализатора впервые 600 °C. nil — не дошло
    /// или начало прожига не видели.
    public var reach600S: Double?
    /// Сколько замеров вошло в медианы.
    public var samples: Int

    /// Первые 2 минуты — разогрев (JLR: сначала до 500 °C, потом до 600 °C), в медианы не входят.
    public static let warmupS: TimeInterval = 120
    /// Цель JLR на входе в фильтр.
    public static let targetC: Double = 600
    /// Меньше замеров после разогрева — медиан не считаем.
    public static let minSamples = 5

    public struct Sample: Equatable, Sendable {
        /// Секунды от начала прожига.
        public var t: TimeInterval
        public var temps: [Int: Double]
        public init(t: TimeInterval, temps: [Int: Double]) { self.t = t; self.temps = temps }
    }

    public init(docOutC: Double?, docRiseC: Double?, dpfOutMinusInC: Double?, reach600S: Double?, samples: Int) {
        self.docOutC = docOutC
        self.docRiseC = docRiseC
        self.dpfOutMinusInC = dpfOutMinusInC
        self.reach600S = reach600S
        self.samples = samples
    }

    public static func evaluate(_ all: [Sample], startObserved: Bool, positions p: ExhaustSensorPositions) -> CatalystCheck? {
        guard !all.isEmpty else { return nil }
        let reach = startObserved ? all.first(where: { ($0.temps[p.docOut] ?? 0) >= targetC })?.t : nil
        let steady = startObserved ? all.filter { $0.t >= warmupS } : all
        func median(_ v: [Double]) -> Double? {
            guard v.count >= minSamples else { return nil }
            let s = v.sorted()
            let m = s.count / 2
            let x = s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
            return x.rounded()
        }
        let out = steady.compactMap { $0.temps[p.docOut] }
        let rise = steady.compactMap { s in s.temps[p.docOut].flatMap { o in s.temps[p.turbineIn].map { o - $0 } } }
        let after = steady.compactMap { s in s.temps[p.dpfOut].flatMap { a in s.temps[p.docOut].map { a - $0 } } }
        let r = CatalystCheck(docOutC: median(out), docRiseC: median(rise), dpfOutMinusInC: median(after),
                              reach600S: reach.map { $0.rounded() }, samples: out.count)
        return r.docOutC == nil && r.reach600S == nil ? nil : r
    }
}
