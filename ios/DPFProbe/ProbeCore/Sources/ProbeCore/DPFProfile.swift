import Foundation

// MARK: - Главный экран DPF по профилю (шаг 2: в тени 02.12.2026, на экране с 1.0 (10), 03.12.2026)
//
// Значения основного опроса: регенерация и заполнение (018B), сажа (061F), выхлоп (0178), перепад (017A), обороты,
// скорость, ОЖ, масло, АКПП, пробег с регенерации (0434). На экран идут значения профиля; встроенные разборщики
// (`RegenReport`, `SootReading`, `ExhaustTemps`, `DPFPressure`, `FluidTemps`, `OBD.rpm`, `DistanceSinceRegen`)
// считают те же ответы «в тени», расхождения — `profile_mismatch` с `group: dpf`.

/// Значения главного экрана из одного ответа. nil — в этом ответе значения нет.
public struct DPFValues: Equatable, Sendable {
    public var regenState: RegenState?
    public var triggerPercent: Double?
    public var avgIntervalMin: Int?
    public var avgDistanceKm: Int?
    public var sootG: Double?
    /// Температуры выхлопа по датчикам 1–4, °C (только поддерживаемые).
    public var egt: [Int: Double] = [:]
    public var dpDeltaKPa: Double?
    public var dpInletKPa: Double?
    public var dpOutletKPa: Double?
    public var rpm: Double?
    public var speedKmh: Double?
    public var coolantC: Double?
    public var oilC: Double?
    public var atfC: Double?
    public var kmSinceRegen: Double?

    public init() {}

    /// Поля, которые различаются.
    public func differences(from o: DPFValues) -> [String] {
        var out: [String] = []
        if regenState != o.regenState { out.append("regenState") }
        if triggerPercent != o.triggerPercent { out.append("triggerPercent") }
        if avgIntervalMin != o.avgIntervalMin { out.append("avgIntervalMin") }
        if avgDistanceKm != o.avgDistanceKm { out.append("avgDistanceKm") }
        if sootG != o.sootG { out.append("sootG") }
        if egt != o.egt { out.append("egt") }
        if dpDeltaKPa != o.dpDeltaKPa { out.append("dpDeltaKPa") }
        if dpInletKPa != o.dpInletKPa { out.append("dpInletKPa") }
        if dpOutletKPa != o.dpOutletKPa { out.append("dpOutletKPa") }
        if rpm != o.rpm { out.append("rpm") }
        if speedKmh != o.speedKmh { out.append("speedKmh") }
        if coolantC != o.coolantC { out.append("coolantC") }
        if oilC != o.oilC { out.append("oilC") }
        if atfC != o.atfC { out.append("atfC") }
        if kmSinceRegen != o.kmSinceRegen { out.append("kmSinceRegen") }
        return out
    }

    /// Все поля — для теста полноты сравнения.
    static let fieldNames: Set<String> = ["regenState", "triggerPercent", "avgIntervalMin", "avgDistanceKm", "sootG", "egt",
                                          "dpDeltaKPa", "dpInletKPa", "dpOutletKPa", "rpm", "speedKmh", "coolantC", "oilC",
                                          "atfC", "kmSinceRegen"]

    mutating func assign(_ id: String, _ v: Double?) {
        switch id {
        case "triggerPercent": triggerPercent = v
        case "avgIntervalMin": avgIntervalMin = v.map { Int($0) }
        case "avgDistanceKm": avgDistanceKm = v.map { Int($0) }
        case "sootG": sootG = v
        case "egt1", "egt2", "egt3", "egt4":
            let n = Int(id.dropFirst(3))!
            if let v { egt[n] = v } else { egt[n] = nil }
        case "dpDeltaKPa": dpDeltaKPa = v
        case "dpInletKPa": dpInletKPa = v
        case "dpOutletKPa": dpOutletKPa = v
        case "rpm": rpm = v
        case "speedKmh": speedKmh = v
        case "coolantC": coolantC = v
        case "oilC": oilC = v
        case "atfC": atfC = v
        case "kmSinceRegen": kmSinceRegen = v
        default: break
        }
    }
}

/// Встроенный разбор главного экрана — тот, что сейчас идёт на экран.
public enum BuiltinDPFDecoder {
    public static func decode(_ cmd: String, data: [UInt8]) -> DPFValues {
        var v = DPFValues()
        switch cmd {
        case "018B":
            if let r = RegenReport(data: data) {
                v.regenState = r.state
                v.triggerPercent = r.triggerPercent
                v.avgIntervalMin = r.averageIntervalMin
                v.avgDistanceKm = r.averageDistanceKm
            }
        case "22061F": v.sootG = SootReading(raw: data).grams
        case "0178": if let e = ExhaustTemps(data: data) { v.egt = e.celsius }
        case "017A":
            if let p = DPFPressure(data: data) {
                v.dpDeltaKPa = p.deltaKPa; v.dpInletKPa = p.inletKPa; v.dpOutletKPa = p.outletKPa
            }
        case "010C": v.rpm = OBD.rpm(data)
        case "010D": v.speedKmh = data.first.map { Double($0) }
        case "0105": v.coolantC = FluidTemps.standard(data)
        case "015C": v.oilC = FluidTemps.standard(data)
        case "221E69": v.atfC = FluidTemps.transmission(data)
        case DistanceSinceRegen.command: v.kmSinceRegen = DistanceSinceRegen.km(data)
        default: break
        }
        return v
    }

    /// Ответ годится целиком (длина верная). Важно для 018B, 0178, 017A: «датчиков нет» и «ответ не той длины»
    /// дают одинаково пустые значения, но во втором случае экран сохраняет прежние.
    public static func accepts(_ cmd: String, data: [UInt8]) -> Bool {
        switch cmd {
        case "018B": return RegenReport(data: data) != nil
        case "0178": return ExhaustTemps(data: data) != nil
        case "017A": return DPFPressure(data: data) != nil
        default: return true
        }
    }
}

extension ProfileDecoder {
    /// Ответ на команду главного экрана по профилю → значения.
    public static func decodeDPF(_ c: VehicleProfile.Command, data d: [UInt8]) -> DPFValues {
        var v = DPFValues()
        guard dpfAccepts(c, data: d) else { return v }
        if let name = c.decoder { standardDPF(name, data: d, to: &v) }
        for sig in c.signals {
            v.assign(sig.id, value(d, sig.fmt, bix: sig.fmt.bix ?? 0))
        }
        return v
    }

    /// Ответ годится целиком: длина `exactBytes` и (для `keepOnShort`) хватает байт на все сигналы.
    public static func dpfAccepts(_ c: VehicleProfile.Command, data d: [UInt8]) -> Bool {
        if let n = c.exactBytes, d.count != n { return false }
        if c.keepOnShort == true {
            let need = c.signals.map { bitsNeeded($0.fmt) }.max() ?? 0
            if d.count * 8 < need { return false }
        }
        return true
    }

    /// Стандартные расшифровки SAE J1979 главного экрана, которые формулой не описать.
    static func standardDPF(_ name: String, data d: [UInt8], to v: inout DPFValues) {
        switch name {
        case "j1979.regenState":   // 018B: A — поддержка (бит 0 — признак, бит 1 — тип), B — бит 0 идёт, бит 1 активная
            guard d.count >= 2 else { return }
            let flags = d[0], status = d[1]
            if flags & 0x01 != 0 {
                if status & 0x01 == 0 { v.regenState = .inactive }
                else if flags & 0x02 != 0 { v.regenState = status & 0x02 != 0 ? .active : .passive }
                else { v.regenState = .unknown }
            } else {
                v.regenState = .unknown
            }
        default: break
        }
    }
}
