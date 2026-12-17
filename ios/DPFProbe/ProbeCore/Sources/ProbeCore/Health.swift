import Foundation

// MARK: - Вкладка «Состояние» (21.11.2026)
//
// Коды и формулы — из пробы в машине 21.11.2026 (`reports/CODE_PROBE_2026-11-21.md`) и руководства JLR L494.
// Только чтение (`22`, `01`). У этой машины одна турбина и один клапан EGR: «банк 2» турбины — единственная турбина,
// второй клапан EGR и EGR низкого давления не опрашиваются.

/// Последние прочитанные показатели. nil — ещё не читали или блок не ответил.
public struct HealthSnapshot: Codable, Equatable, Sendable {
    // Масло
    public var oilLevelMM: Int?
    public var oilVolumeL: Double?
    public var serviceKm: Int?
    /// Одометр `DD01`, км — для «С момента ТО» и сокращения интервала машиной.
    public var odometerKm: Int?
    // Охлаждение и питание
    public var headC: Double?
    public var fuelC: Double?
    public var ecuVolts: Double?
    // Турбина и наддув
    public var vaneDesired: Double?
    public var vaneActual: Double?
    public var boostDesiredKPa: Double?
    public var boostActualKPa: Double?
    public var mafGs: Double?
    public var chargeAirC: Double?
    /// Заслонка отключения второй турбины (только двухтурбинные 306DT/448DT): открытие задано / измерено, %.
    /// DID `03F0` / `03F1` — руководство JLR (выдержка: P22D2-77, «Turbo Shut Off Valve Opening Position»);
    /// на машине не проверены, масштаб — предположение (см. `HealthDecoder.percentByLength`). У одной турбины — nil.
    public var shutoffDesired: Double?
    public var shutoffActual: Double?
    /// Дроссельная заслонка на впуске: задано / фактическое (относительное) положение, %. Стандартный PID `016C`
    /// (SAE J1979 0x6C, заслонка A). Машина отвечает (проба 13.11.2026, двигатель заглушен: 03 00 00 00 00);
    /// на ходу ещё не проверено — пока только в журнал, без оценки.
    public var throttleDesired: Double?
    public var throttleActual: Double?
    // EGR
    public var egrDesired: Double?
    public var egrActual: Double?
    public var bypassCommand: Double?
    public var bypassPosition: Double?
    public var egrGasC: Double?
    // Форсунки и рампа
    public var injectorTrimsMg: [Double]?
    public var railDesiredMPa: Double?
    public var railActualMPa: Double?
    // Коробка
    public var overheatsATF: Int?
    public var overheatsOil: Int?
    public var overheatsCoolant: Int?
    // Пневмоподвеска (блок 710): режим 1 стандартный, 2 внедорожный, 4 посадочный, 60 скоростной, 13 транспортный
    public var rideMode: Int?
    public var heightFront: Int?
    public var heightRear: Int?
    /// Давление в опорах, условные единицы блока (сырое число ответа): перед лев., перед прав., зад лев., зад прав.
    /// В бары не переводится: формулу JLR не публикует, формула OBDb («÷5 psi», 2,8 бар) не проверена и физически
    /// не подходит (решение владельца 25.11.2026). Перевод линейный, поэтому сравнивать стороны и прошлые стоянки можно.
    public var springsRaw: [Double]?
    // Шины (блок 751) — только если у машины есть датчики
    /// Перед лев., перед прав., зад лев., зад прав., бар.
    public var tyresBar: [Double]?

    public init() {}
}

/// Группа запросов к одному блоку: читается за один круг опроса, чтобы не задерживать опрос сажи.
public struct HealthGroup: Equatable, Sendable {
    public let id: String
    public let header: String
    public let commands: [String]

    public static let all: [HealthGroup] = [
        HealthGroup(id: "oil", header: "7E0", commands: ["2203E6", "2203F2", "220396", "22DD01", "22051D", "220522", "22F442"]),
        HealthGroup(id: "turbo", header: "7E0", commands: ["2203E0", "220347", "0170", "0166", "22051C", "2203F0", "2203F1", "016C"]),
        HealthGroup(id: "egr", header: "7E0", commands: ["2203FB", "22052E", "2203C5", "016B"]),
        HealthGroup(id: "fuel", header: "7E0", commands: ["22061B", "2203DC", "0123"]),
        HealthGroup(id: "gearbox", header: "7E1", commands: ["221E65", "221E66", "221E71"]),
        HealthGroup(id: "suspension", header: "710", commands: ["223B3C", "223B71", "223B72", "223B03", "223B04", "223B05", "223B06"]),
        HealthGroup(id: "tyres", header: "751", commands: ["222076", "222077", "222078", "222079"]),
    ]
}

public enum HealthDecoder {
    /// Ответ на одну команду группы → поле снимка. `data` — байты после `62 xx xx` / `41 xx`.
    /// Возвращает false, если команда не известна или длина ответа не та.
    @discardableResult
    public static func apply(_ cmd: String, data d: [UInt8], to s: inout HealthSnapshot) -> Bool {
        func u16(_ i: Int = 0) -> Int? { d.count >= i + 2 ? Int(d[i]) << 8 | Int(d[i + 1]) : nil }
        func s16(_ i: Int) -> Int? { u16(i).map { $0 >= 0x8000 ? $0 - 0x10000 : $0 } }
        func pct(_ i: Int = 0) -> Double? { d.count > i ? (Double(d[i]) * 100 / 255 * 10).rounded() / 10 : nil }
        func temp() -> Double? { d.first.map { Double(Int($0) - 40) } }
        switch cmd {
        case "2203E6": s.oilLevelMM = d.first.map(Int.init)
        case "2203F2": s.oilVolumeL = d.first.map { Double($0) / 10 }
        case "220396": s.serviceKm = u16()
        case "22DD01": s.odometerKm = Odometer.km(d)
        case "22051D": s.headC = temp()
        case "220522": s.fuelC = temp()
        case "22F442": s.ecuVolts = u16().map { Double($0) / 1000 }
        // Положение привода турбины: задано 0…65535 = 0…100 %, измерено — знаковое, 32767 = 100 %
        // (совпадение во всех трёх пробах; руководство JLR: «задано и измерено должны совпадать», 20–80 %).
        case "2203E0": s.vaneDesired = u16().map { (Double($0) / 655.35 * 10).rounded() / 10 }
        case "220347": s.vaneActual = s16(0).map { (Double($0) / 327.675 * 10).rounded() / 10 }
        case "0170":   // J1979: A — поддержка, B C — задано A, D E — факт A; 1/32 кПа
            guard d.count >= 5 else { return false }
            s.boostDesiredKPa = Double(Int(d[1]) << 8 | Int(d[2])) / 32
            s.boostActualKPa = Double(Int(d[3]) << 8 | Int(d[4])) / 32
        case "0166":   // J1979: A — поддержка, B C — ДМРВ A, 1/32 г/с
            guard d.count >= 3 else { return false }
            s.mafGs = Double(Int(d[1]) << 8 | Int(d[2])) / 32
        case "22051C": s.chargeAirC = temp()
        // Заслонка второй турбины — не проверено ни на одной машине (у машины владельца одна турбина, ответ 7F 22 31).
        case "2203F0": s.shutoffDesired = percentByLength(d)
        case "2203F1": s.shutoffActual = percentByLength(d)
        case "016C":   // J1979 0x6C: A — поддержка (бит 0 — задано A, бит 1 — положение A), B — задано A, C — положение A
            guard d.count >= 3 else { return false }
            s.throttleDesired = d[0] & 0x01 != 0 ? pct(1) : nil
            s.throttleActual = d[0] & 0x02 != 0 ? pct(2) : nil
        case "2203FB": s.egrDesired = pct()
        case "22052E": s.egrActual = pct()
        case "2203C5": s.bypassCommand = pct()
        case "220406": s.bypassPosition = pct()
        case "016B":   // J1979: A — поддержка, B — датчик A банк 1, D — датчик A банк 2 (у этой машины работает D)
            guard d.count >= 4 else { return false }
            let i = d[0] & 0x04 != 0 ? 3 : 1
            s.egrGasC = Double(Int(d[i]) - 40)
        case "22061B":
            guard d.count >= 12 else { return false }
            s.injectorTrimsMg = (0..<6).map { Double(s16($0 * 2)!) / 100 }
        case "2203DC": s.railDesiredMPa = u16().map { Double($0) / 100 }
        case "0123":   s.railActualMPa = u16().map { Double($0) / 100 }
        case "221E65": s.overheatsATF = d.first.map(Int.init)
        case "221E66": s.overheatsOil = d.first.map(Int.init)
        case "221E71": s.overheatsCoolant = d.first.map(Int.init)
        case "223B3C": s.rideMode = d.first.map(Int.init)
        case "223B71": s.heightFront = d.first.map(Int.init)
        case "223B72": s.heightRear = d.first.map(Int.init)
        case "223B03", "223B04", "223B05", "223B06":
            // Давление в опоре — сырое число ответа (условные единицы, см. `springsRaw`).
            // 3B03 перед прав., 3B04 перед лев., 3B05 зад прав., 3B06 зад лев. → порядок лев./прав.
            guard let raw = u16() else { return false }
            var a = s.springsRaw ?? [.nan, .nan, .nan, .nan]
            let index = ["223B04": 0, "223B03": 1, "223B06": 2, "223B05": 3][cmd]!
            a[index] = Double(raw)
            s.springsRaw = a
        case "222076", "222077", "222078", "222079":
            guard let raw = u16() else { return false }
            var a = s.tyresBar ?? [.nan, .nan, .nan, .nan]
            let index = ["222076": 0, "222077": 1, "222079": 2, "222078": 3][cmd]!
            a[index] = (Double(raw) * 0.01373 * 100).rounded() / 100
            s.tyresBar = a
        default: return false
        }
        return true
    }

    /// Запрос и байты ответа для `OBD.positiveData`.
    /// Процент открытия, масштаб по длине ответа — как у соседних DID этого ЭБУ: 1 байт — A·100/255 (клапан EGR
    /// `03FB`, байпас `03C5`), 2 байта — (A·256+B)/655,35 (привод турбины `03E0`). Иная длина — нет данных.
    /// Предположение до первого журнала с двухтурбинной машины (решение владельца 06.12.2026).
    public static func percentByLength(_ d: [UInt8]) -> Double? {
        switch d.count {
        case 1: return (Double(d[0]) * 100 / 255 * 10).rounded() / 10
        case 2: return (Double(Int(d[0]) << 8 | Int(d[1])) / 655.35 * 10).rounded() / 10
        default: return nil
        }
    }

    public static func request(_ cmd: String) -> [UInt8] {
        stride(from: 0, to: cmd.count, by: 2).compactMap {
            let a = cmd.index(cmd.startIndex, offsetBy: $0)
            return UInt8(cmd[a..<cmd.index(a, offsetBy: 2)], radix: 16)
        }
    }
}

// MARK: - Оценка

public enum HealthStatus: String, Codable, Sendable, Comparable {
    case noData, ok, watch, alert
    private var rank: Int { [.noData: 0, .ok: 1, .watch: 2, .alert: 3][self]! }
    public static func < (a: HealthStatus, b: HealthStatus) -> Bool { a.rank < b.rank }
}

/// Последнее ТО и сервисный интервал (решения владельца 12.12.2026).
///
/// Машина отдаёт только счётчик «Пробег до ТО» (`0396`) и одометр (`DD01`); пробега и даты ТО среди известных
/// параметров нет (OBDb, руководство L494 2017, 413-09). При ТО сервис сбрасывает счётчик на интервал рынка машины:
/// Россия — 13 000 км (российские сервисы JLR; совпало с машиной владельца до 1 км), Европа, Великобритания, США —
/// 26 000 км (L494 дизель, 16 000 миль), у части машин США после обновления блока (бюллетень JLR N289) — 34 000 км.
///
/// Поэтому: рынок выбирает владелец (по умолчанию Россия), «пройдено с ТО» = интервал − счётчик, без вопросов.
/// Счётчик показал больше интервала — интервал больше: берётся следующий по документации (13 000 → 26 000 → 34 000),
/// выбор «Россия» сам переключается на «Европу». Больше 34 000 — интервал неизвестен, пробег ТО не считается.
/// Владелец может указать пробег ТО вручную (из книжки) — тогда «пройдено» = одометр − указанный пробег. Сброс счётчика
/// в сервисе (новое ТО) отменяет ручную запись: дальше снова расчёт по счётчику.
/// Счётчик проверен 22.11.2026: убывает ровно на пройденные км. Машина может сократить остаток (топливо в масле,
/// JLR SSM72769) — тогда «пройдено» по счётчику больше настоящего, «до замены масла» — с запасом.
public enum OilService {
    /// Рост счётчика больше чем на столько — сброс при ТО (сам по себе счётчик только убывает; запас — на сбой чтения).
    public static let resetJumpKm = 1_000
    /// Сокращение интервала машиной показываем от 100 км: счётчик и одометр расходятся на 1–2 км из-за округления.
    public static let shortenedShowKm = 100
    /// Свой интервал замены масла: меньше или больше — скорее опечатка (750 вместо 7500).
    public static let ownIntervalRange = 1_000...30_000
    /// Интервалы ТО по документации, по возрастанию.
    public static let documentedIntervalsKm = [13_000, 26_000, 34_000]

    /// Для какого рынка выпущена машина (где куплена новой). По умолчанию — Россия.
    public enum Market: String, Codable, CaseIterable, Sendable {
        case russia
        /// Европа, Великобритания, США.
        case west
        public var intervalKm: Int { self == .russia ? 13_000 : 26_000 }
    }

    /// ТО, указанное владельцем вручную: пробег обязателен, дата — по желанию.
    public struct Record: Codable, Equatable, Sendable {
        public var odometerKm: Int
        public var date: Date?
        /// Когда владелец сохранил запись.
        public var savedAt: Date
        public init(odometerKm: Int, date: Date?, savedAt: Date) {
            self.odometerKm = odometerKm; self.date = date; self.savedAt = savedAt
        }
    }

    public struct State: Codable, Equatable, Sendable {
        /// Пробег ТО, указанный вручную; nil — расчёт по счётчику.
        public var last: Record?
        /// Последнее прочитанное значение счётчика — чтобы заметить сброс.
        public var lastRemainingKm: Int?
        /// Наибольшее значение счётчика с последнего сброса (или с установки) — по нему видно, что интервал больше.
        public var peakRemainingKm: Int?
        /// Когда приложение заметило сброс счётчика (новое ТО).
        public var resetSeenAt: Date?
        /// Точка отсчёта для «машина сократила интервал»: счётчик и одометр с первого чтения (или со сброса).
        public var refRemainingKm: Int?
        public var refOdometerKm: Int?
        public init() {}

        enum CodingKeys: String, CodingKey {
            case last, lastRemainingKm, peakRemainingKm, resetSeenAt, refRemainingKm, refOdometerKm
        }
        /// Ключи прошлых сборок (`serviceOdometerKm`, `intervalKm`, `past`, `resetSeenOdometerKm`) игнорируются.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            last = try c.decodeIfPresent(Record.self, forKey: .last)
            lastRemainingKm = try c.decodeIfPresent(Int.self, forKey: .lastRemainingKm)
            peakRemainingKm = try c.decodeIfPresent(Int.self, forKey: .peakRemainingKm) ?? lastRemainingKm
            resetSeenAt = try c.decodeIfPresent(Date.self, forKey: .resetSeenAt)
            refRemainingKm = try c.decodeIfPresent(Int.self, forKey: .refRemainingKm)
            refOdometerKm = try c.decodeIfPresent(Int.self, forKey: .refOdometerKm)
        }
    }

    public enum Event: String, Equatable, Sendable { case none, reset }

    /// Новое чтение группы «Масло». `reset` — счётчик вырос больше чем на 1 000 км: в сервисе его сбросили;
    /// ручная запись ТО отменяется (она про прошлое ТО), дальше — расчёт по счётчику.
    public static func update(_ s: inout State, remainingKm r: Int?, odometerKm o: Int?, now: Date) -> Event {
        guard let r else { return .none }
        var ev = Event.none
        if let p = s.lastRemainingKm, r > p + resetJumpKm {
            s.resetSeenAt = now
            s.last = nil
            s.peakRemainingKm = r
            s.refRemainingKm = o == nil ? nil : r
            s.refOdometerKm = o
            ev = .reset
        } else {
            s.peakRemainingKm = max(s.peakRemainingKm ?? r, r)
            if s.refRemainingKm == nil, let o {
                s.refRemainingKm = r
                s.refOdometerKm = o
            }
        }
        s.lastRemainingKm = r
        return ev
    }

    /// Интервал машины для расчёта: интервал выбранного рынка, а если счётчик показывал больше — следующий
    /// по документации. nil — счётчик больше 34 000, интервал неизвестен.
    public static func intervalKm(_ s: State, market: Market) -> Int? {
        let need = max(market.intervalKm, s.peakRemainingKm ?? 0)
        return documentedIntervalsKm.first { $0 >= need }
    }

    /// Выбран рынок «Россия», а счётчик показал больше 13 000 — машина не российская, переключить на «Европу».
    public static func shouldSwitchToWest(_ s: State, market: Market) -> Bool {
        market == .russia && (s.peakRemainingKm ?? 0) > Market.russia.intervalKm
    }

    /// Пройдено с последнего ТО: от пробега, указанного вручную (по одометру), иначе интервал − счётчик.
    public static func sinceServiceKm(_ s: State, market: Market, remainingKm r: Int?, odometerKm o: Int?) -> Int? {
        if let last = s.last {
            guard let o else { return nil }
            return max(0, o - last.odometerKm)
        }
        guard let r, let interval = intervalKm(s, market: market) else { return nil }
        return max(0, interval - r)
    }

    /// Пробег последнего ТО: указанный вручную или одометр − пройдено с ТО.
    public static func serviceOdometerKm(_ s: State, market: Market, remainingKm r: Int?, odometerKm o: Int?) -> Int? {
        if let last = s.last { return last.odometerKm }
        guard let o, let since = sinceServiceKm(s, market: market, remainingKm: r, odometerKm: o) else { return nil }
        return o - since
    }

    /// Осталось до замены масла по своему интервалу (меньше нуля — просрочено).
    public static func ownRemainingKm(_ s: State, market: Market, ownIntervalKm: Int?, remainingKm r: Int?, odometerKm o: Int?) -> Int? {
        guard let own = ownIntervalKm,
              let since = sinceServiceKm(s, market: market, remainingKm: r, odometerKm: o) else { return nil }
        return own - since
    }

    /// На сколько машина сократила интервал с точки отсчёта (счётчик убыл больше, чем проехали); nil — не сокращала.
    public static func shortenedKm(_ s: State, remainingKm r: Int?, odometerKm o: Int?) -> Int? {
        guard let r, let o, let r0 = s.refRemainingKm, let o0 = s.refOdometerKm else { return nil }
        let d = (r0 - r) - (o - o0)
        return d >= shortenedShowKm ? d : nil
    }

    public enum EntryProblem: Equatable, Sendable {
        case empty
        /// Больше, чем сейчас на одометре.
        case aboveOdometer(Int)
    }

    /// Проверка пробега ТО, введённого вручную.
    public static func problem(odometerKm km: Int?, currentOdometerKm o: Int?) -> EntryProblem? {
        guard let km, km > 0 else { return .empty }
        if let o, km > o { return .aboveOdometer(o) }
        return nil
    }

    /// Сохранить пробег ТО, указанный вручную (новый или исправленный).
    public static func enter(_ s: inout State, odometerKm km: Int, date: Date?, now: Date) {
        s.last = Record(odometerKm: km, date: date, savedAt: now)
    }

    /// Вернуть расчёт по счётчику.
    public static func clearManual(_ s: inout State) { s.last = nil }
}

/// Пороги вкладки «Состояние». Предварительные: по руководству JLR, порогам Ford и одной поездке 21.11.2026;
/// уточняются по журналам.
public enum HealthRules {
    /// «Задано → факт» (турбина, EGR), процентные пункты. Пороги по поездкам 21.11.2026 (87 чтений каждого):
    /// EGR факт стабильно на 2–4 выше заданного, турбина ±0,4; одиночные скачки до 13 — при разгоне
    /// (задано и факт читаются по очереди, клапан в движении), два подряд не было ни разу.
    /// Норма — пока нет двух чтений подряд больше 8; «внимание» — два подряд больше 8; «проверить» — два подряд больше 15.
    public static let trackingWatch = 8.0
    public static let trackingAlert = 15.0

    public static func tracking(desired: Double?, actual: Double?, previousDeviation: Double? = nil) -> HealthStatus {
        guard let d = desired, let a = actual else { return .noData }
        let dev = abs(d - a), prev = previousDeviation ?? 0
        if dev > trackingAlert, prev > trackingAlert { return .alert }
        if dev > trackingWatch, prev > trackingWatch { return .watch }
        return .ok
    }

    // Байпас охладителя EGR в оценку не входит: `0406` во всех 87 чтениях 21.11 — одно и то же 94,9 %,
    // а команда `03C5` менялась 0 ↔ 100 и температура газов EGR шла за командой. Это не живое положение заслонки.

    /// Поправки форсунок, мг/ход: до 2 — норма, до 4 — внимание, больше — проверить (предварительно).
    public static let injectorWatchMg = 2.0
    public static let injectorAlertMg = 4.0
    public static func injectors(_ trims: [Double]?) -> HealthStatus {
        guard let t = trims, let m = t.map(abs).max() else { return .noData }
        return m > injectorAlertMg ? .alert : (m > injectorWatchMg ? .watch : .ok)
    }

    /// До ТО меньше — «внимание».
    public static let serviceWatchKm = 1000

    /// Масло (решение владельца 12.12.2026): уровень оценивается только в одинаковом режиме — прогретое масло
    /// на холостых (`OilLevelRule`), в миллиметрах, против своей нормы (медиана прогретых замеров прошлых поездок):
    /// на 10 мм ниже или выше — «внимание» (ниже — расход или течь, выше — возможно, топливо в масле).
    /// Холоднее 50 °C или своей нормы ещё нет — уровень не оценивается. До ТО ≤ 0 — «проверить», < 1000 км — «внимание».
    public static func oil(levelMM: Int?, oilC: Double?, baselineMM: Double?, serviceKm: Int?) -> HealthStatus {
        guard levelMM != nil || serviceKm != nil else { return .noData }
        if let km = serviceKm, km <= 0 { return .alert }
        if let mm = levelMM, OilLevelRule.isComparable(oilC: oilC), let b = baselineMM,
           abs(Double(mm) - b) >= Double(OilLevelRule.driftMM) - 1e-9 {
            return .watch
        }
        if let km = serviceKm, km < serviceWatchKm { return .watch }
        return .ok
    }

    // Байпас охладителя EGR в оценку не входит (решение владельца 23.11.2026). Сравнение медиан температуры газов
    // при «открыт» и «закрыт» давало ложное «внимание»: температура газов EGR зависит от нагрузки сильнее, чем от
    // байпаса, а в 40 последних чтениях смешивались холостые, трасса и разные поездки (23.11: 15:54 «внимание»,
    // 16:03 «норма», 16:21 «внимание»). Чтения `BypassSample` копятся для будущей проверки — по реакции
    // температуры на переключение при одинаковой нагрузке.

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    /// Охлаждение: температура ОЖ — по тем же нормам, что на главном экране (`FluidNorms`, согласованы 19.11.2026:
    /// термостат L494 ~82/96 °C, шкала TDV6 «норма 75–115»), чтобы плитка и карточка не расходились.
    public static func cooling(coolantC: Double?, volts: Double?) -> HealthStatus {
        guard coolantC != nil || volts != nil else { return .noData }
        switch coolantC.flatMap({ FluidNorms.level(.coolant, $0) }) {
        case .overheat?: return .alert
        case .attention?: return .watch
        default: break
        }
        if let v = volts, v < 12.5 || v > 15.3 { return .watch }
        return .ok
    }

    public static let gearboxWatchC = 120.0
    public static let gearboxAlertC = 130.0
    public static func gearbox(atfC: Double?, overheats: [Int?]) -> HealthStatus {
        let counts = overheats.compactMap { $0 }
        guard atfC != nil || !counts.isEmpty else { return .noData }
        if let t = atfC, t >= gearboxAlertC { return .alert }
        if let t = atfC, t >= gearboxWatchC { return .watch }
        return counts.contains { $0 > 0 } ? .watch : .ok
    }

    /// Разница левой и правой опоры одной оси, % от большей.
    public static func sideDifference(_ left: Double, _ right: Double) -> Double? {
        guard left.isFinite, right.isFinite, max(left, right) > 0.5 else { return nil }
        return abs(left - right) / max(left, right) * 100
    }

    /// Пневмоподвеска: разница сторон по средним за несколько поездок (одно чтение может прийтись на уклон).
    /// Меньше 15 % — норма, 15–25 % — внимание, больше — проверить.
    public static let suspensionWatchPct = 15.0
    public static let suspensionAlertPct = 25.0
    public static func suspension(frontDiffPct: Double?, rearDiffPct: Double?, heightOff: Bool = false) -> HealthStatus {
        let diffs = [frontDiffPct, rearDiffPct].compactMap { $0 }
        guard !diffs.isEmpty else { return .noData }
        let m = diffs.max()!
        if m > suspensionAlertPct { return .alert }
        if m > suspensionWatchPct || heightOff { return .watch }
        return .ok
    }

    /// Шины: ниже 1,8 бар или разница больше 0,4 бар между колёсами — внимание.
    public static let tyreWatchBar = 1.8
    public static let tyreAlertBar = 1.5
    public static let tyreSpreadBar = 0.4
    public static func tyres(_ bars: [Double]?) -> HealthStatus {
        guard let b = bars?.filter(\.isFinite), !b.isEmpty else { return .noData }
        if b.min()! < tyreAlertBar { return .alert }
        return (b.min()! < tyreWatchBar || b.max()! - b.min()! > tyreSpreadBar) ? .watch : .ok
    }
}

// MARK: - История для оценки

/// Замер подвески на стоянке, обычная высота. Давление — условные единицы блока (`HealthSnapshot.springsRaw`).
public struct SuspensionSample: Codable, Equatable, Sendable {
    public var date: Date
    public var springs: [Double]
    public var heightFront: Int?
    public var heightRear: Int?
    public init(date: Date, springs: [Double], heightFront: Int?, heightRear: Int?) {
        self.date = date; self.springs = springs; self.heightFront = heightFront; self.heightRear = heightRear
    }

    private enum CodingKeys: String, CodingKey { case date, springs, springsBar, heightFront, heightRear }

    /// До 25.11.2026 история хранилась в барах по формуле «×5 кПа абс.» — пересчёт обратно в сырое число точный.
    public static func rawFromOldBar(_ bar: Double) -> Double { (bar * 20 + 20).rounded() }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        if let raw = try c.decodeIfPresent([Double].self, forKey: .springs) {
            springs = raw
        } else {
            springs = try c.decode([Double].self, forKey: .springsBar).map(Self.rawFromOldBar)
        }
        heightFront = try c.decodeIfPresent(Int.self, forKey: .heightFront)
        heightRear = try c.decodeIfPresent(Int.self, forKey: .heightRear)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(date, forKey: .date)
        try c.encode(springs, forKey: .springs)
        try c.encodeIfPresent(heightFront, forKey: .heightFront)
        try c.encodeIfPresent(heightRear, forKey: .heightRear)
    }
}

/// Уровень масла, замеренный на стоянке (см. `OilLevelReading`). `oilC` — температура масла в момент замера
/// (с 12.12.2026, сборка 24; в старых замерах её нет — такие в свою норму не идут).
public struct OilLevelSample: Codable, Equatable, Sendable {
    public var date: Date
    public var levelMM: Int
    public var volumeL: Double?
    public var oilC: Double?
    public init(date: Date, levelMM: Int, volumeL: Double?, oilC: Double? = nil) {
        self.date = date; self.levelMM = levelMM; self.volumeL = volumeL; self.oilC = oilC
    }
}

/// С чем сравнивать уровень масла (решение владельца 12.12.2026). Сравнивать только в одинаковом режиме:
/// - **масло не ниже 50 °C.** У тестировщика на холостых масло 0–40 °C — 113–115 мм (5,4 л), выше 40 °C — 120–127 мм
///   (5,8–6,1 л): ступенька ≈ 8 мм около 40 °C, выше почти ровно; 50 °C — ступенька плюс запас. У владельца
///   от 50 до 100 °C — 117–122 мм;
/// - **миллиметры, не литры.** Литры (`2203F2`, расчёт ЭБУ) первые 2,5–4 мин после пуска держат старое значение
///   (06.12 и 09.12 — 6,8 л при 109–126 мм); по руководству JLR уровень усредняется и показания нет, пока он
///   не устоится (L494, General Engine Information — Oil Pan Components). Миллиметры (`2203E6`) — живой датчик;
/// - **порог 10 мм** ≈ 0,5 л (у тестировщика 113 мм — 5,4 л, 123 мм — 5,9 л);
/// - холостые и 3 мин стоянки — `OilLevelReading` (по журналам владельца после трассы на 3-й минуте уже 119 мм).
/// Проверка по журналам 12.12: старое правило (литры, первый замер поездки) дало у тестировщика «внимание»
/// в 123 из 131 замеров, новое — ни одного; у владельца 753 оценки, отклонения −2,5…+2,75 мм.
public enum OilLevelRule {
    public static let minOilC = 50.0
    public static let driftMM = 10
    /// Сколько поездок с прогретым замером нужно для своей нормы.
    public static let minTrips = 3
    /// Своя норма — по стольким последним поездкам.
    public static let lastTrips = 20

    public static func isComparable(oilC: Double?) -> Bool { (oilC ?? -.infinity) >= minOilC }
    public static func isComparable(_ s: OilLevelSample) -> Bool { isComparable(oilC: s.oilC) }

    /// Значение поездки — медиана её прогретых замеров (а не первый замер).
    public static func tripSample(_ readings: [OilLevelSample]) -> OilLevelSample? {
        let hot = readings.filter(isComparable)
        guard let last = hot.last, let m = HealthRules.median(hot.map { Double($0.levelMM) }) else { return nil }
        return OilLevelSample(date: last.date, levelMM: Int(m.rounded()),
                              volumeL: HealthRules.median(hot.compactMap(\.volumeL)), oilC: last.oilC)
    }
}

/// Когда уровню масла можно верить. На ходу масло разносится по двигателю и датчик в поддоне занижает:
/// 21.11.2026 на трассе 83–95 мм (4,1–4,5 л) вместо 118–120 мм (5,5–5,7 л). После остановки уровень
/// возвращается минуты: через 23 с — 101 мм, через ~3 мин — 115, через ~5 мин — 118.
/// Верим замеру, если по датчику скорости машина стоит на холостых не меньше `settleSeconds`
/// (время с заглушенным двигателем тоже считается: первый замер после запуска верный).
public enum OilLevelReading {
    public static let settleSeconds: TimeInterval = 180
    /// Обороты выше — двигатель не на холостых (перегазовка тоже поднимает масло).
    public static let idleMaxRPM = 1200.0

    /// Машина едет или двигатель крутится выше холостых — отсчёт стоянки начинается заново.
    public static func isMoving(speedKmh: Double?, rpm: Double?) -> Bool {
        (speedKmh ?? 0) > 0 || (rpm ?? 0) > idleMaxRPM
    }

    /// Счётчик пробега ЭБУ (`0434`, шаг ≈ 1,5 м) изменился не больше чем на 10 м — машина не ехала.
    public static let stillKmTolerance = 0.01

    /// Отсчёт стоянки по счётчику пробега ЭБУ при каждом его чтении (при подключении и раз в 30 с).
    /// Приложение видит стоянку только по своим ответам о скорости, а смотрит не всегда: его выгружали, ставили новую
    /// версию, отдавали адаптер Car Scanner. Счётчик пробега это закрывает:
    /// - не изменился с прошлого чтения — машина стоит как минимум с того чтения (замер масла сразу после запуска
    ///   верен, даже если остановку приложение не видело; 22.11.2026 в 11:48 замер из-за этого не приняли);
    /// - изменился, а отсчёт начат раньше прошлого чтения — машина ехала, пока приложение не смотрело: отсчёт заново.
    /// `previous` — прошлое чтение счётчика и его время.
    public static func stillSince(current: Date?, km: Double, previous: (km: Double, at: Date)?,
                                  speedKmh: Double?, rpm: Double?, now: Date) -> Date? {
        guard let p = previous, !isMoving(speedKmh: speedKmh, rpm: rpm) else { return current }
        if abs(km - p.km) <= stillKmTolerance { return min(current ?? p.at, p.at) }
        if let c = current, c <= p.at { return speedKmh == 0 ? now : nil }
        return current
    }

    /// Двигатель должен проработать хотя бы столько: в первые секунды после пуска насос ещё не заполнил двигатель
    /// маслом, и в поддоне его больше обычного. 22.11.2026 два замера через ~2 с после пуска дали 142 мм / 7,2 л
    /// при обычных 117–121 мм / 5,5–5,7 л на холостых. Значение предварительное — уточнять по `engine_run_s`
    /// в `oil_level_settled` и по `oil_level_too_early`.
    public static let minEngineRunSeconds: TimeInterval = 30

    /// stillSince — с какого момента машина стоит (последнее движение); nil — движения ещё не видели.
    /// engineRunS — сколько двигатель работает (с первых оборотов, которые увидело приложение); nil — не работает.
    /// Замер верный только на работающем двигателе: при выключенном двигателе и включённом зажигании масло всё стекло
    /// в поддон, уровень выше обычного.
    public static func isSettled(speedKmh: Double?, rpm: Double?, stillSince: Date?, engineRunS: TimeInterval?, now: Date) -> Bool {
        guard speedKmh == 0, !isMoving(speedKmh: speedKmh, rpm: rpm), let s = stillSince,
              (rpm ?? 0) >= EngineStopDetector.stoppedBelowRPM,
              let run = engineRunS, run >= minEngineRunSeconds else { return false }
        return now.timeIntervalSince(s) >= settleSeconds
    }

    /// Всё как для верного замера, кроме времени работы двигателя: прочитать уровень ещё раз, когда оно наберётся.
    public static func isTooEarly(speedKmh: Double?, rpm: Double?, stillSince: Date?, engineRunS: TimeInterval?, now: Date) -> Bool {
        guard let run = engineRunS, run < minEngineRunSeconds else { return false }
        return isSettled(speedKmh: speedKmh, rpm: rpm, stillSince: stillSince, engineRunS: minEngineRunSeconds, now: now)
    }

    /// 22.11.2026 12:44 и 13:29 (мск): замеры 142 мм / 7,2 л сняты в первые секунды после пуска — не уровень.
    /// Убираются из истории один раз при запуске новой версии (иначе своя норма стала бы 7,2 л).
    public static func isStartupArtifact22Nov(levelMM: Int, date: Date) -> Bool {
        levelMM == 142 && date >= Date(timeIntervalSince1970: 1_795_340_400)   // 2026-11-22 09:40Z
            && date <= Date(timeIntervalSince1970: 1_795_344_300)              // 2026-11-22 10:45Z
    }
}

/// Уровень масла при пуске (решение владельца 24.11.2026): замер в первые секунды после пуска, который приложение
/// видело своими глазами (перед этим двигатель был заглушён). Масло стекло в поддон, уровень выше, чем на работающем
/// двигателе, и сравним от пуска к пуску, как щуп после стоянки: рост — признак топлива в масле.
/// 22–24.11: 142, 142, 144 мм через 1–4 с после пуска (на холостых 117–121 мм). Литры блок для этого момента
/// пересчитывает неверно (7,3 л при заправке 306DT 5,9–6,0 л) — показываются только миллиметры.
public struct OilStartSample: Codable, Equatable, Sendable {
    public var date: Date
    public var levelMM: Int
    /// Сколько двигатель стоял перед пуском, мин (nil — остановку приложение не видело).
    public var standingMin: Int?
    /// Температура масла в момент замера, °C.
    public var oilC: Double?
    public init(date: Date, levelMM: Int, standingMin: Int?, oilC: Double?) {
        self.date = date; self.levelMM = levelMM; self.standingMin = standingMin; self.oilC = oilC
    }
}

public enum OilStartLevel {
    /// Замер не позже 15 с после пуска: потом насос разносит масло, и уровень падает
    /// (24.11: через 1 с — 144 мм, через 31 с — 122 мм, дальше 117–121).
    public static let maxRunSeconds: TimeInterval = 15

    /// Замер при пуске: приложение видело двигатель заглушённым до пуска, и с пуска прошло не больше 15 с.
    public static func isStartReading(engineOffSeenBeforeStart: Bool, engineRunS: TimeInterval?) -> Bool {
        guard engineOffSeenBeforeStart, let r = engineRunS else { return false }
        return r >= 0 && r <= maxRunSeconds
    }

    /// Новая запись «уровень при пуске» не раньше чем через столько после прошлой: 03.12.2026 в 13:48 за 4 с записалось
    /// два замера (второй — «стоял 0 мин»), обороты на миг упали ниже 50 — это один пуск.
    public static let minGapSeconds: TimeInterval = 60

    /// Записывать ли замер при пуске: 0 — блок только проснулся, а не уровень (03.12.2026 15:55, вместе с `015C` = 00);
    /// и не больше одного раза за пуск.
    public static func shouldRecord(levelMM: Int, lastRecordAt: Date?, now: Date) -> Bool {
        guard levelMM > 0 else { return false }
        if let last = lastRecordAt, now.timeIntervalSince(last) < minGapSeconds { return false }
        return true
    }
}

/// Чтение байпаса на прогретом двигателе: команда блока (открыт / закрыт) и температура газов EGR.
public struct BypassSample: Codable, Equatable, Sendable {
    public var date: Date
    public var open: Bool
    public var gasC: Double
    public init(date: Date, open: Bool, gasC: Double) { self.date = date; self.open = open; self.gasC = gasC }
    /// Прогретым считаем двигатель с ОЖ от 70 °C (на прогреве байпас открыт и газы холодные — сравнение неверное).
    public static let warmCoolantC = 70.0
}

public enum HealthHistory {
    /// Своя норма уровня масла, мм — медиана прогретых замеров последних 20 поездок (нужно не меньше трёх;
    /// старые замеры без температуры не считаются, `OilLevelRule`).
    public static func oilBaselineMM(_ samples: [OilLevelSample]) -> Double? {
        let v = samples.filter(OilLevelRule.isComparable).suffix(OilLevelRule.lastTrips).map { Double($0.levelMM) }
        guard v.count >= OilLevelRule.minTrips else { return nil }
        return HealthRules.median(v)
    }

    /// Средняя разница сторон по последним замерам (до 10): перед и зад, %.
    public static func sideDifferences(_ samples: [SuspensionSample]) -> (front: Double?, rear: Double?) {
        let recent = samples.suffix(10)
        func avg(_ i: Int, _ j: Int) -> Double? {
            let v = recent.compactMap { $0.springs.count == 4 ? HealthRules.sideDifference($0.springs[i], $0.springs[j]) : nil }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        return (avg(0, 1), avg(2, 3))
    }

    /// Обычная посадка кузова на обычной высоте: медиана прошлых замеров (нужно не меньше трёх).
    public static func heightBaseline(_ samples: [SuspensionSample]) -> (front: Int, rear: Int)? {
        let f = samples.compactMap(\.heightFront).sorted(), r = samples.compactMap(\.heightRear).sorted()
        guard f.count >= 3, r.count >= 3 else { return nil }
        return (f[f.count / 2], r[r.count / 2])
    }

    /// Высота отличается от обычной больше чем на `tolerance` единиц датчика.
    /// Допуск высоты от обычной посадки, единиц датчика (предварительный: разброс стоянок 21–25.11 — до ±6).
    public static let heightTolerance = 8
    public static func heightOff(front: Int?, rear: Int?, baseline: (front: Int, rear: Int)?, tolerance: Int = heightTolerance) -> Bool {
        guard let b = baseline else { return false }
        if let f = front, abs(f - b.front) > tolerance { return true }
        if let r = rear, abs(r - b.rear) > tolerance { return true }
        return false
    }
}
