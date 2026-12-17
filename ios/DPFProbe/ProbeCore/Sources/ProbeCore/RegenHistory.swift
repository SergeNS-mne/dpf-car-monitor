import Foundation

/// Одна активная регенерация.
public struct RegenRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: Date { start }
    public var start: Date
    /// false — начало не наблюдали (приложение подключилось, когда прожиг уже шёл).
    public var startObserved: Bool
    public var end: Date?
    /// false — конец пришёлся на обрыв связи: точное время неизвестно, записан момент, когда снова увидели данные.
    public var endObserved: Bool
    public var sootStart: Double?
    public var sootEnd: Double?
    public var maxTempC: Double?
    public var distanceKm: Double
    /// Перепад давления на холостом ходу до регенерации и после неё, кПа (медиана нескольких замеров).
    /// Если после прожига он остаётся высоким — в фильтре копится несгораемая зола.
    public var idleDeltaBeforeKPa: Double?
    public var idleDeltaAfterKPa: Double?
    /// Пробег от предыдущей регенерации — счётчик ЭБУ `0434` на старте (с 21.11.2026), км.
    public var kmFromPrevious: Double?
    /// Одометр `DD01` на старте, км.
    public var odometerKm: Int?
    /// Счётчик `0434` через ~90 с после конца, км: сбросился — ЭБУ засчитал регенерацию.
    public var kmAfterEnd: Double?
    /// true — ЭБУ засчитал (счётчик сбросился), false — прервана, не засчитана; nil — не проверяли.
    public var ecuCounted: Bool?
    /// Как работал окислительный катализатор (с 15.12.2026; только если в профиле есть `exhaustSensors`).
    public var catalyst: CatalystCheck?

    public init(start: Date, startObserved: Bool, end: Date?, endObserved: Bool,
                sootStart: Double?, sootEnd: Double?, maxTempC: Double?, distanceKm: Double,
                idleDeltaBeforeKPa: Double? = nil, idleDeltaAfterKPa: Double? = nil,
                kmFromPrevious: Double? = nil, odometerKm: Int? = nil) {
        self.start = start
        self.startObserved = startObserved
        self.end = end
        self.endObserved = endObserved
        self.sootStart = sootStart
        self.sootEnd = sootEnd
        self.maxTempC = maxTempC
        self.distanceKm = distanceKm
        self.idleDeltaBeforeKPa = idleDeltaBeforeKPa
        self.idleDeltaAfterKPa = idleDeltaAfterKPa
        self.kmFromPrevious = kmFromPrevious
        self.odometerKm = odometerKm
    }

    public var durationMin: Double? { end.map { $0.timeIntervalSince(start) / 60 } }
    public var sootBurned: Double? {
        guard let a = sootStart, let b = sootEnd else { return nil }
        return a - b
    }
}

/// В истории — только настоящие активные регенерации (018B = 2) в машине.
public enum RegenHistoryPolicy {
    /// Имя, под которым виден эмулятор адаптера на Mac (`mac-lab/vlinker_emulator.swift`).
    public static let emulatorAdapterName = "vLinker EMU (Mac)"

    /// Регенерации, «проеханные» через эмулятор, в историю не пишутся.
    public static func isEmulator(adapterName: String) -> Bool {
        adapterName == emulatorAdapterName
    }

    /// Пять записей 19.11.2026 (по UTC 11:57–12:26) записаны при проверке через эмулятор:
    /// скорость ровно 119 км/ч, обороты 1779, у всех максимум 623,3 °C. Настоящих регенераций в тот день не было.
    public static func isKnownEmulatorRecord(_ r: RegenRecord) -> Bool {
        let from = Date(timeIntervalSince1970: 1_795_086_000)   // 2026-11-19T11:00:00Z
        let to = Date(timeIntervalSince1970: 1_795_093_200)     // 2026-11-19T13:00:00Z
        guard r.start >= from, r.start < to, let t = r.maxTempC else { return false }
        return abs(t - 623.3) < 0.05
    }

    public static func removingKnownEmulatorRecords(_ h: [RegenRecord]) -> [RegenRecord] {
        h.filter { !isKnownEmulatorRecord($0) }
    }
}

/// Пробег между регенерациями по счётчику ЭБУ `0434`.
public enum RegenCounter {
    /// Чтение на старте регенерации и последнее чтение до неё. До сброса счётчик только растёт, поэтому больший
    /// из двух — пробег от предыдущей регенерации, даже если ЭБУ обнуляет счётчик уже в начале прожига.
    public static func kmFromPrevious(atStart: Double?, lastBefore: Double?) -> Double? {
        switch (atStart, lastBefore) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    /// Засчитал ли ЭБУ регенерацию: после конца счётчик должен упасть хотя бы вдвое от значения на старте
    /// (если сбросился в начале прожига — в нём только пробег за прожиг и после него).
    /// nil — сравнивать не с чем.
    public static func ecuCounted(startKm: Double?, afterEndKm: Double?) -> Bool? {
        guard let s = startKm, let a = afterEndKm, s >= 2 else { return nil }
        return a < s / 2
    }
}

/// Одометр — DID `0xDD01` ЭБУ двигателя: 3 байта, км (проверено 21.11.2026: 164 770 → 164 775 км за пробы).
public enum Odometer {
    public static let command = "22DD01"
    public static func km(_ data: [UInt8]) -> Int? {
        guard data.count == 3 else { return nil }
        return data.reduce(0) { $0 << 8 | Int($1) }
    }
}

/// Учёт текущей регенерации: время, сажа до/после, максимальная температура, пробег за прожиг.
public struct RegenTracker: Sendable {
    public private(set) var current: RegenRecord?
    private var lastSampleAt: Date?
    private var lastSoot: Double?
    private var gapStartedAt: Date?
    /// Где стоят датчики выхлопа (из профиля); nil — катализатор не оцениваем.
    public let exhaustPositions: ExhaustSensorPositions?
    private var catalystSamples: [CatalystCheck.Sample] = []
    /// Не больше стольких замеров на прожиг (≈ 1 замер в 2–3 с, прожиг до 20–30 мин).
    public static let maxCatalystSamples = 2000

    /// Интервалы между опросами длиннее этого не учитываются в пробеге (был обрыв или пауза).
    public static let maxIntegrationStep: TimeInterval = 15

    public init(exhaustPositions: ExhaustSensorPositions? = nil) {
        self.exhaustPositions = exhaustPositions
    }

    public mutating func begin(at t: Date, observed: Bool, soot: Double?, idleDeltaKPa: Double? = nil) {
        current = RegenRecord(start: t, startObserved: observed, end: nil, endObserved: true,
                              sootStart: soot, sootEnd: nil, maxTempC: nil, distanceKm: 0,
                              idleDeltaBeforeKPa: idleDeltaKPa)
        lastSampleAt = t
        lastSoot = soot
        gapStartedAt = nil
        catalystSamples = []
    }

    /// Свежие данные во время прожига. Пробег — по скорости, интегрированием между опросами.
    public mutating func sample(at t: Date, speedKmh: Double?, tempC: Double?, soot: Double?,
                                temps: [Int: Double]? = nil) {
        guard var r = current else { return }
        if exhaustPositions != nil, let temps, !temps.isEmpty, catalystSamples.count < Self.maxCatalystSamples {
            catalystSamples.append(CatalystCheck.Sample(t: t.timeIntervalSince(r.start), temps: temps))
        }
        if let prev = lastSampleAt, let v = speedKmh {
            let dt = t.timeIntervalSince(prev)
            if dt > 0, dt <= Self.maxIntegrationStep { r.distanceKm += v * dt / 3600 }
        }
        if let c = tempC { r.maxTempC = max(r.maxTempC ?? c, c) }
        if r.sootStart == nil, let s = soot { r.sootStart = s }
        if let s = soot { lastSoot = s }
        lastSampleAt = t
        gapStartedAt = nil
        current = r
    }

    /// Пробег от предыдущей регенерации и одометр — читаются в первые секунды прожига.
    public mutating func setStartCounters(kmFromPrevious: Double?, odometerKm: Int?) {
        guard var r = current else { return }
        if let k = kmFromPrevious { r.kmFromPrevious = k }
        if let o = odometerKm { r.odometerKm = o }
        current = r
    }

    /// Связь пропала во время прожига: запоминаем, конец может прийтись на этот обрыв.
    public mutating func linkLost(at t: Date) {
        guard current != nil, gapStartedAt == nil else { return }
        gapStartedAt = t
        lastSampleAt = nil
    }

    /// Прожиг закончился. Возвращает готовую запись для истории.
    public mutating func finish(at t: Date, soot: Double?) -> RegenRecord? {
        guard var r = current else { return nil }
        r.end = t
        r.endObserved = gapStartedAt == nil
        r.sootEnd = soot ?? lastSoot
        if let p = exhaustPositions {
            r.catalyst = CatalystCheck.evaluate(catalystSamples, startObserved: r.startObserved, positions: p)
        }
        catalystSamples = []
        current = nil
        lastSampleAt = nil
        gapStartedAt = nil
        return r
    }
}
