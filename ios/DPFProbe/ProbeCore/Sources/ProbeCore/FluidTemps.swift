import Foundation

/// Температуры жидкостей: ОЖ (стандартный `0105`), масло двигателя (стандартный `015C`),
/// масло АКПП (заводской запрос Car Scanner `22 1E69` к блоку коробки 7E1, плитка «[AT] Температура АКПП»).
public enum FluidTemps {
    /// `0105` и `015C` (J1979): A − 40 °C.
    /// A = 0 (−40 °C, нижний предел шкалы J1979) — значение ещё не готово: так блок отвечает при включённом зажигании
    /// до пуска и в первые секунды после него (24.11.2026, `415C00`), а не реальная температура.
    public static func standard(_ data: [UInt8]) -> Double? {
        guard let a = data.first, a > 0 else { return nil }
        return Double(a) - 40
    }

    /// `22 1E69`: один байт, A − 40 °C. Сверено владельцем с Car Scanner 19.11.2026 в поездке:
    /// 491 ответ вида `621E69xx`, от `2F` (7 °C на холодную) до `49` (33 °C), значения совпали.
    /// Ответ другой длины — nil: сырые байты пишутся в журнал, на плитке «формула сверяется».
    public static func transmission(_ data: [UInt8]) -> Double? {
        guard data.count == 1 else { return nil }
        return Double(data[0]) - 40
    }

    /// Формула АКПП сверена с Car Scanner (19.11.2026) — плитка и плашка показывают цвет и «норму»,
    /// как у масла и ОЖ.
    public static let transmissionFormulaVerified = true
}

/// Ориентиры по температурам: «прогрев», «норма», «внимание», «перегрев».
/// Согласованы с владельцем 19.11.2026 по открытым источникам (заводских порогов для показа нет):
/// - масло: тот же V6 3.0 дизель у Peugeot 607 / Citroën C6 — в езде 100–110 °C, красная зона штатного
///   указателя с 140 °C; у владельца на трассе 150+ км/ч — 109–110 °C;
/// - ОЖ: термостат L494 открывается ~82 °C, полностью ~96 °C; шкала TDV6 «норма 75–115, горячо от 120»;
/// - АКПП ZF 8HP: рабочая ~80–100 °C, выше 100 °C масло стареет быстрее, коробка прекращает самообучение.
public enum FluidNorms {
    public enum Kind: String, CaseIterable, Sendable {
        case oil, coolant, transmission
    }

    public enum Level: String, Sendable {
        case cold, normal, attention, overheat
    }

    public struct Bands: Sendable, Equatable {
        /// Ниже — «прогрев» («холодная» для АКПП).
        public let warmFrom: Double
        /// До этого значения включительно — «норма».
        public let normalTo: Double
        /// До этого значения включительно — «внимание», выше — «перегрев».
        public let attentionTo: Double
    }

    public static func bands(_ kind: Kind) -> Bands {
        switch kind {
        case .oil: return Bands(warmFrom: 70, normalTo: 115, attentionTo: 130)
        case .coolant: return Bands(warmFrom: 75, normalTo: 105, attentionTo: 115)
        case .transmission: return Bands(warmFrom: 40, normalTo: 100, attentionTo: 120)
        }
    }

    /// Код сбоя датчика: байт 0xFF → 215 °C (и выше) — оценку не показываем.
    /// Всё правдоподобное выше порога «внимание» — «перегрев», без верхней отсечки.
    public static let sensorFaultFrom: Double = 215

    public static func level(_ kind: Kind, _ c: Double) -> Level? {
        guard c >= -40, c < sensorFaultFrom else { return nil }
        let b = bands(kind)
        if c < b.warmFrom { return .cold }
        if c <= b.normalTo { return .normal }
        if c <= b.attentionTo { return .attention }
        return .overheat
    }
}

/// Порядок опроса. AT-команды формата (кроме ATSH) выполняются один раз в начале сессии;
/// `ATSH…` (адрес блока) остаются в круге: так в одном круге можно спросить и двигатель (7E0),
/// и коробку (7E1). Адрес отправляется, только если он отличается от текущего.
public struct PollPlan: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case header(String)
        case request(String)
    }

    public let setup: [String]
    public let cycle: [Step]

    public init(commands: [String]) {
        var setup: [String] = []
        var cycle: [Step] = []
        for raw in commands {
            let c = ELMParser.normalize(raw)
            guard !c.isEmpty else { continue }
            if c.hasPrefix("ATSH") {
                cycle.append(.header(c))
            } else if c.hasPrefix("AT") {
                setup.append(c)
            } else {
                cycle.append(.request(c))
            }
        }
        // Адрес в конце круга без запросов после него ничего не даёт.
        while case .header = cycle.last { cycle.removeLast() }
        self.setup = setup
        self.cycle = cycle
    }

    /// Что реально уйдёт в адаптер за один круг (если все команды успешны).
    public func commandsForOneCycle(currentHeader: inout String?) -> [String] {
        var out: [String] = []
        for step in cycle {
            switch step {
            case .header(let h):
                if h != currentHeader { out.append(h); currentHeader = h }
            case .request(let r):
                out.append(r)
            }
        }
        return out
    }
}
