import Foundation

// MARK: - Состояние регенерации

public enum RegenState: String, Codable, Equatable, Sendable {
    case unknown, inactive, passive, active

    /// Код как в Car Scanner: 0 — нет, 1 — пассивная, 2 — активная; nil — неизвестно.
    public var code: Int? {
        switch self {
        case .inactive: return 0
        case .passive: return 1
        case .active: return 2
        case .unknown: return nil
        }
    }
}

/// Расшифровка стандартного PID 018B (J1979, «Diesel Aftertreatment Status»).
/// Те же правила, что у проверенного на машине разбора Codex (`mac-lab/collect_engine.py::decode_regen`).
public struct RegenReport: Equatable, Sendable {
    public let supportFlags: UInt8
    public let statusByte: UInt8
    public let state: RegenState
    /// Нормализованный порог запуска регенерации, % («заполненность до регенерации» в Car Scanner).
    public let triggerPercent: Double?
    /// Средний интервал между регенерациями, мин.
    public let averageIntervalMin: Int?
    /// Средняя дистанция между регенерациями, км.
    public let averageDistanceKm: Int?

    /// `data` — 7 байт после `41 8B`.
    public init?(data: [UInt8]) {
        guard data.count == 7 else { return nil }
        let flags = data[0], status = data[1]
        supportFlags = flags
        statusByte = status
        if flags & 0x01 != 0 {
            if status & 0x01 == 0 {
                state = .inactive
            } else if flags & 0x02 != 0 {
                state = status & 0x02 != 0 ? .active : .passive
            } else {
                state = .unknown   // регенерация идёт, но тип не сообщается
            }
        } else {
            state = .unknown
        }
        triggerPercent = flags & 0x10 != 0 ? Double(data[2]) * 100 / 255 : nil
        averageIntervalMin = flags & 0x20 != 0 ? Int(data[3]) << 8 | Int(data[4]) : nil
        averageDistanceKm = flags & 0x40 != 0 ? Int(data[5]) << 8 | Int(data[6]) : nil
    }
}

// MARK: - Масса сажи (22061F)

/// Ответ на `22061F` (масса сажи, ЭБУ двигателя). Формула граммов ещё не установлена:
/// пока она `nil`, показываем сырые байты. Когда Codex выведет формулу у машины — задать `gramsFormula`.
public struct SootReading: Equatable, Sendable {
    public let raw: [UInt8]

    /// Граммы по встроенной формуле `gramsFormula`.
    public init(raw: [UInt8]) { self.raw = raw; grams = Self.gramsFormula?(raw) }

    /// Граммы посчитаны профилем машины (с 1.0 (10)); сырые байты — для журнала и экрана.
    public init(raw: [UInt8], grams: Double?) { self.raw = raw; self.grams = grams }

    public var hex: String { raw.map { String(format: "%02X", $0) }.joined() }

    /// Беззнаковое целое из первых двух байт (big-endian) — самый вероятный формат.
    public var u16: Int? { raw.count >= 2 ? Int(raw[0]) << 8 | Int(raw[1]) : nil }

    /// DID 0x061F — «Exhaust Particulate Filter Soot Mass» по руководству JLR для L494 2017 (TDV6 Gen 2, раздел
    /// «Exhaust System», параметры datalogger). Пороги оттуда же: 23 г — ещё возможна регенерация в движении,
    /// 27 г — жёлтое предупреждение, 30,5 г — красное («к дилеру»), 31,5 г — регенерация невозможна.
    /// Формула граммов: 16-битное значение, 65 536 единиц = 100 г (1 г = 655,36) — тот же масштаб, что у Ford
    /// для массы сажи (×100/65535).
    /// Сверка 17.11.2026 на холостых: сырые 6016 → 9,180 г, Car Scanner ≈ 9,18 г (график «[ECM] DPF Soot»),
    /// ступенька ЭБУ ≈ 7 единиц ≈ 0,0105 г — как на графике Car Scanner.
    /// ПОДТВЕРЖДЕНО владельцем 18.11.2026 на основании: официальное назначение DID 0x061F (руководство JLR),
    /// совпадение с Car Scanner (9,180 г против ≈9,18 г) и его ступенькой, масштаб Ford ×100/65535.
    /// Сверка была при одном уровне сажи (~9 г); при регенерации (~20 г у этой машины) значения стоит сравнить.
    /// Ответ 0x061F — ровно 2 байта. Любая другая длина — не масса сажи: граммы не считаем
    /// (на экране останутся сырые байты). Результат всегда в 0…100 г по построению.
    public static let gramsFormula: (([UInt8]) -> Double?)? = { raw in
        guard raw.count == 2 else { return nil }
        return Double(Int(raw[0]) << 8 | Int(raw[1])) / 655.36
    }
    public static let gramsFormulaVerified = true

    public let grams: Double?
}

// MARK: - Конечный автомат регенерации

public enum RegenEvent: String, Equatable, Sendable {
    /// Наблюдали переход 0/1 → 2.
    case activeStarted
    /// Наблюдали переход 2 → 0/1 (в том числе через короткий обрыв связи).
    case activeEnded
    /// Сразу после запуска или долгого обрыва увидели 2 — начало не наблюдали.
    case activeDiscovered
}

/// Подтверждённое состояние регенерации с защитой от дребезга и правильной обработкой обрывов.
/// Правила: новое состояние принимается после `confirmCount` одинаковых чтений подряд;
/// обрыв связи переводит в `unknown` без события «завершена»;
/// одиночное «шумовое» чтение не меняет состояние.
public struct RegenStateMachine: Sendable {
    public private(set) var state: RegenState = .unknown
    public let confirmCount: Int
    /// Обрыв короче этого считается продолжением: «2 → обрыв → 2» без повторного объявления.
    public let shortGap: TimeInterval

    private var candidate: RegenState?
    private var candidateCount = 0
    private var stateBeforeLoss: RegenState?
    private var lostAt: Date?

    public init(confirmCount: Int = 2, shortGap: TimeInterval = 300) {
        self.confirmCount = max(1, confirmCount)
        self.shortGap = shortGap
    }

    /// Свежее чтение. Возвращает событие, если подтверждён значимый переход.
    public mutating func observe(_ s: RegenState, at t: Date = Date()) -> RegenEvent? {
        guard s != .unknown else { return nil }          // нет данных о типе — не меняем ничего
        if s == state {
            candidate = nil
            candidateCount = 0
            return nil
        }
        if candidate == s {
            candidateCount += 1
        } else {
            candidate = s
            candidateCount = 1
        }
        guard candidateCount >= confirmCount else { return nil }

        let previous = state
        state = s
        candidate = nil
        candidateCount = 0

        // Первое подтверждённое состояние после запуска или обрыва.
        if previous == .unknown {
            let before = stateBeforeLoss
            let gap = lostAt.map { t.timeIntervalSince($0) }
            stateBeforeLoss = nil
            lostAt = nil
            if s == .active {
                if before == .active, let gap, gap <= shortGap { return nil }   // продолжается
                return .activeDiscovered
            }
            if before == .active { return .activeEnded }   // закончилась, пока не было связи
            return nil
        }
        if s == .active { return .activeStarted }
        if previous == .active { return .activeEnded }
        return nil
    }

    /// Обрыв связи или устаревшие данные: состояние неизвестно, событий нет.
    public mutating func linkLost(at t: Date = Date()) {
        if state != .unknown {
            stateBeforeLoss = state
            lostAt = t
        }
        state = .unknown
        candidate = nil
        candidateCount = 0
    }

    /// Было ли подтверждённое состояние активным непосредственно перед обрывом (или сейчас).
    public var wasActiveBeforeLoss: Bool { state == .active || stateBeforeLoss == .active }
}

// MARK: - Пробег после регенерации (220434)

/// DID 0x0434 ЭБУ двигателя — пробег с последней регенерации.
/// Проверено в машине 21.11.2026: 4 байта, км = значение ÷ 655,35. Между пробами счётчик вырос на 2690 и 644
/// единиц, по скорости проехали 4,03 и 0,96 км, одометр +4 и +1 км. Пассивная регенерация (018B = 1) счётчик
/// не сбрасывает: в 11:51–11:58 она шла, а счётчик продолжал расти.
public enum DistanceSinceRegen {
    public static let command = "220434"

    /// `data` — байты после `62 04 34`. Ровно 4 байта; иначе (и при неправдоподобных > 100 000 км) — nil.
    public static func km(_ data: [UInt8]) -> Double? {
        guard data.count == 4 else { return nil }
        let v = data.reduce(0) { $0 << 8 | Int($1) }
        let km = Double(v) / 655.35
        return km <= 100_000 ? km : nil
    }
}
