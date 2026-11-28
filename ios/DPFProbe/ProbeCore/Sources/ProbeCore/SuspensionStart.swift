import Foundation

/// Подвеска при пуске (решение владельца 25.11.2026): после стоянки компрессор не работает (по руководству JLR он
/// включается только при работающем двигателе), поэтому травящая стойка за стоянку теряет воздух. Сравниваем замер
/// перед стоянкой (последний перед выключением) с первым замером при подключении и следим, как кузов выходит на
/// высоту после пуска. Порогов тревоги нет — сначала копится своя норма машины.
///
/// Числа — сырые единицы блока подвески (давление `3B03`–`3B06`, высота `3B71`/`3B72`): перевод в бары и мм неизвестен.
/// Направление высоты по 25.11: на трассе (кузов ниже) `3B71` уменьшается, `3B72` растёт — у осей оно разное,
/// поэтому показывается разница чисел, без слов «опустилась / поднялась».
public struct SuspensionPoint: Codable, Equatable, Sendable {
    public var date: Date
    /// Перед лев., перед прав., зад лев., зад прав. (как `HealthSnapshot.springsRaw`).
    public var springs: [Double]
    public var heightFront: Int?
    public var heightRear: Int?
    public var rideMode: Int?
    /// Машина стояла (скорость 0) — для замера «перед стоянкой»: замер на ходу менее точен.
    public var still: Bool
    public init(date: Date, springs: [Double], heightFront: Int?, heightRear: Int?, rideMode: Int?, still: Bool) {
        self.date = date; self.springs = springs; self.heightFront = heightFront; self.heightRear = heightRear
        self.rideMode = rideMode; self.still = still
    }

    public init?(snapshot s: HealthSnapshot, date: Date, speedKmh: Double?) {
        guard let p = s.springsRaw, p.count == 4, p.allSatisfy(\.isFinite) else { return nil }
        self.init(date: date, springs: p, heightFront: s.heightFront, heightRear: s.heightRear, rideMode: s.rideMode,
                  still: (speedKmh ?? 1) == 0)
    }
}

public struct SuspensionStartSample: Codable, Equatable, Sendable {
    public var date: Date
    public var before: SuspensionPoint?
    public var atStart: SuspensionPoint
    /// Сколько машина стояла: от замера «перед стоянкой» до замера при пуске, мин.
    public var standingMin: Int?
    /// Сколько секунд работал двигатель к замеру при пуске; nil — замер до пуска (зажигание включено).
    public var engineRunS: Int?
    /// Через сколько секунд после пуска высота перестала меняться; nil — не успокоилась за окно наблюдения
    /// или окно оборвалось (машину заглушили).
    public var settleS: Int?
    /// Приложение подключилось, когда двигатель уже работал (iOS разбудила его после пуска): время от пуска
    /// неизвестно, отсчёт выравнивания — от подключения. nil — в старых записях.
    public var runningAtConnect: Bool?

    public init(date: Date, before: SuspensionPoint?, atStart: SuspensionPoint, standingMin: Int?, engineRunS: Int?, settleS: Int?) {
        self.date = date; self.before = before; self.atStart = atStart; self.standingMin = standingMin
        self.engineRunS = engineRunS; self.settleS = settleS
    }

    /// Изменение высоты за стоянку: при пуске − перед стоянкой, единицы датчика.
    public var heightChange: (front: Int?, rear: Int?) {
        guard let b = before else { return (nil, nil) }
        return (atStart.heightFront.flatMap { s in b.heightFront.map { s - $0 } },
                atStart.heightRear.flatMap { s in b.heightRear.map { s - $0 } })
    }

    /// Изменение давления по стойкам: при пуске − перед стоянкой (лев./прав. перед, лев./прав. зад).
    public var springChange: [Double]? {
        guard let b = before, b.springs.count == 4, atStart.springs.count == 4 else { return nil }
        return zip(atStart.springs, b.springs).map { $0 - $1 }
    }
}

public enum SuspensionStart {
    /// Первые 3 мин после пуска подвеска читается раз в 10 с — видно, как кузов выходит на высоту.
    public static let watchSeconds: TimeInterval = 180
    public static let watchInterval: TimeInterval = 10
    /// Высота «успокоилась»: два замера подряд отличаются не больше чем на 1 единицу по обеим осям
    /// (на месте соседние замеры высоты отличаются не больше чем на 1 единицу в 94 % случаев — 400 пар, журналы 21–25.11).
    public static let settledStep = 1
    /// Замер «перед стоянкой» старше недели не сравниваем (машина могла уезжать без приложения).
    public static let maxStandingMin = 7 * 24 * 60
    /// Подключились к уже заведённой машине: замер считается «при пуске», если это первые 30 с подключения
    /// и последний замер был не позже чем за 3 мин до этого — иначе это переподключение в дороге (26.11.2026:
    /// в поездке 14:50 iOS разбудила приложение на работающем двигателе, и замер при пуске был потерян).
    public static let connectWindowSeconds: TimeInterval = 30
    public static let minParkMinutes = 3

    /// Замер на работающем двигателе, пуск которого приложение не видело, — всё равно замер после стоянки?
    public static func acceptsRunningConnect(before: SuspensionPoint?, connectedAt: Date, now: Date) -> Bool {
        guard now.timeIntervalSince(connectedAt) <= connectWindowSeconds, let b = before else { return false }
        return connectedAt.timeIntervalSince(b.date) >= TimeInterval(minParkMinutes * 60)
    }

    /// Время от пуска до первого замера пары, после которой высота перестала меняться.
    /// `reads` — (секунды от пуска, высота перед, высота зад) по порядку.
    public static func settleSeconds(_ reads: [(s: Double, front: Int, rear: Int)]) -> Int? {
        guard reads.count >= 2 else { return nil }
        for i in 1..<reads.count {
            let a = reads[i - 1], b = reads[i]
            if abs(a.front - b.front) <= settledStep, abs(a.rear - b.rear) <= settledStep { return Int(max(0, a.s).rounded()) }
        }
        return nil
    }

    /// Стоянка между замерами, мин; nil — замера перед стоянкой нет, он позже пуска или слишком старый.
    public static func standingMinutes(before: SuspensionPoint?, start: Date) -> Int? {
        guard let b = before, b.date < start else { return nil }
        let m = Int(start.timeIntervalSince(b.date) / 60)
        return m <= maxStandingMin ? m : nil
    }

    /// Поля события журнала `suspension_at_start`.
    public static func logFields(_ s: SuspensionStartSample) -> [String: Any] {
        func ints(_ a: [Double]) -> [Int] { a.map { Int($0) } }
        var f: [String: Any] = ["start_springs": ints(s.atStart.springs),
                                "start_height_front": s.atStart.heightFront ?? -1,
                                "start_height_rear": s.atStart.heightRear ?? -1,
                                "start_ride_mode": s.atStart.rideMode ?? -1,
                                "engine_run_s": s.engineRunS ?? -1,
                                "standing_min": s.standingMin ?? -1,
                                "settle_s": s.settleS ?? -1,
                                "running_at_connect": s.runningAtConnect ?? false]
        if let b = s.before {
            f["before_springs"] = ints(b.springs)
            f["before_height_front"] = b.heightFront ?? -1
            f["before_height_rear"] = b.heightRear ?? -1
            f["before_ride_mode"] = b.rideMode ?? -1
            f["before_still"] = b.still
        }
        let h = s.heightChange
        if let x = h.front { f["height_front_change"] = x }
        if let x = h.rear { f["height_rear_change"] = x }
        if let c = s.springChange { f["springs_change"] = ints(c) }
        return f
    }
}
