import Foundation

// MARK: - Профили автомобилей (шаг 1, 28.11.2026)
//
// Профиль — файл JSON со списком блоков, команд и формул, как у открытой базы OBDb (github.com/OBDb):
// заголовок блока `hdr`, команда `cmd`, у сигнала — байты/биты (`bix`, `len`), знак, `mul`/`div`/`add`.
// Сравнение с готовыми решениями и решения владельца — `reports/PROFILES_RESEARCH_2026-11-28.md`.
//
// Шаг 1 — только вкладка «Состояние» и только в «теневом» режиме: приложение по-прежнему показывает значения
// из `HealthGroup`/`HealthDecoder`, а профиль считает те же ответы параллельно; расхождения пишутся в журнал
// (`profile_mismatch`). Ядро DPF (опрос `018B`/`061F`, оповещения) профиль не трогает.
// Данные профиля — свои (проба 21.11.2026, руководство JLR L494), а не копия OBDb: формат общий, данные — MIT.

/// Профиль автомобиля: какие блоки и команды опрашивать и как переводить ответы в значения.
public struct VehicleProfile: Codable, Equatable, Sendable {
    /// Версия формата файла.
    public var schema: Int
    public var id: String
    public var name: [String: String]
    /// К каким машинам относится: модель и модельные годы (включительно, как `filter` в OBDb).
    public var vehicles: [Applicability]
    /// Коды двигателей (306DT, 448DT).
    public var engines: [String]
    /// Группы «Состояния»: одна группа — один блок, читается за один круг опроса.
    public var groups: [Group]
    /// Главный экран DPF (шаг 2, 02.12.2026): блоки и команды основного опроса по кругу; команда с `everySeconds` —
    /// не каждый круг, а раз в столько секунд (пробег с регенерации). nil — старый файл профиля без раздела.
    public var dpf: [Group]?
    /// Где стоят датчики температуры выхлопа (номера в `0178`) — для оценки катализатора при прожиге (с 15.12.2026).
    public var exhaustSensors: ExhaustSensorPositions?

    public struct Applicability: Codable, Equatable, Sendable {
        public var model: String
        public var from: Int
        public var to: Int
    }

    public struct Group: Codable, Equatable, Sendable {
        public var id: String
        /// Заголовок запроса (адрес блока), как `ATSH7E0`.
        public var hdr: String
        public var commands: [Command]
    }

    public struct Command: Codable, Equatable, Sendable {
        /// Запрос целиком: сервис и номер (`2203E6`, `0170`).
        public var cmd: String
        /// На какой машине проверено («L494 MY2017 TDV6 — проба 21.11.2026»); nil — не проверено.
        public var verified: String?
        /// Откуда команда и формула (руководство JLR, SAE J1979, Car Scanner…).
        public var source: String?
        /// Короткий ответ — значения не трогать (иначе — сбросить значение сигнала).
        public var keepOnShort: Bool?
        /// Ответ должен быть ровно такой длины, иначе значение сбрасывается.
        public var exactBytes: Int?
        /// Стандартная расшифровка из кода вместо формулы (для PID J1979 с выбором датчика по биту поддержки).
        public var decoder: String?
        /// Не каждый круг опроса, а раз в столько секунд (главный экран).
        public var everySeconds: Double?
        public var signals: [Signal]
    }

    public struct Signal: Codable, Equatable, Sendable {
        /// Поле `HealthSnapshot`, куда пишется значение.
        public var id: String
        /// Место в массиве поля (опоры, шины); nil — поле целиком.
        public var index: Int?
        public var fmt: Format
    }

    /// Формула, как `fmt` в OBDb: значение = сырое · mul ÷ div + add, затем округление до `round` знаков.
    public struct Format: Codable, Equatable, Sendable {
        /// С какого бита ответа (0 — старший бит первого байта после `62 xx xx` / `41 xx`).
        public var bix: Int?
        /// Сколько бит.
        public var len: Int
        /// Число со знаком (дополнительный код).
        public var sign: Bool?
        public var mul: Double?
        public var div: Double?
        public var add: Double?
        public var round: Int?
        /// Несколько одинаковых значений подряд (поправки форсунок): сколько и через сколько бит.
        public var count: Int?
        public var stride: Int?
        /// Значение есть, только если в байте `byte` ответа стоит бит `mask` (биты поддержки стандартных PID).
        public var valid: ValidBit?
        /// Такие сырые значения — «данных ещё нет» (например, 0 у температур J1979 до пуска).
        public var nullRaw: [Int]?
        /// Значение больше этого — неправдоподобно, считаем «нет данных».
        public var nullAbove: Double?
    }

    public struct ValidBit: Codable, Equatable, Sendable {
        public var byte: Int
        public var mask: Int
    }

    /// Профиль подходит машине такой модели и года.
    public func applies(model: String, year: Int) -> Bool {
        vehicles.contains { $0.model == model && (min($0.from, $0.to)...max($0.from, $0.to)).contains(year) }
    }

    /// Группы в виде, в котором их читает приложение (заголовок + список запросов).
    public var healthGroups: [HealthGroup] {
        groups.map { HealthGroup(id: $0.id, header: $0.hdr, commands: $0.commands.map(\.cmd)) }
    }

    public func command(_ cmd: String) -> Command? {
        for g in groups { if let c = g.commands.first(where: { $0.cmd == cmd }) { return c } }
        return nil
    }

    /// Команда главного экрана (`dpf`).
    public func dpfCommand(_ cmd: String) -> Command? {
        for g in dpf ?? [] { if let c = g.commands.first(where: { $0.cmd == cmd }) { return c } }
        return nil
    }

    /// Список основного опроса в формате приложения: «ATSH7E0\n018B\n…» (команды каждого круга, без `everySeconds`).
    public var dpfPollText: String? {
        guard let dpf else { return nil }
        return dpf.flatMap { g -> [String] in
            let cmds = g.commands.filter { $0.everySeconds == nil }.map(\.cmd)
            return cmds.isEmpty ? [] : ["ATSH" + g.hdr] + cmds
        }.joined(separator: "\n")
    }
}

// MARK: - Загрузка

public enum VehicleProfiles {
    /// Профиль машины владельца: Range Rover Sport L494 2017–2020, 306DT.
    public static let l494_2017_306DT = "jlr-l494-2017-306dt"

    /// Профиль из ресурсов пакета; nil — файла нет или он не читается (тогда приложение работает по встроенным группам).
    public static func load(_ id: String) -> VehicleProfile? {
        guard let url = Bundle.module.url(forResource: id, withExtension: "json", subdirectory: "Profiles")
                ?? Bundle.module.url(forResource: id, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? decode(data)
    }

    public static func decode(_ data: Data) throws -> VehicleProfile {
        try JSONDecoder().decode(VehicleProfile.self, from: data)
    }
}

// MARK: - Расшифровка ответа

public enum ProfileDecoder {
    /// Ответ на команду профиля → поля снимка. `data` — байты после `62 xx xx` / `41 xx`.
    /// Возвращает false, если команды нет в профиле или ответ короче нужного при `keepOnShort`.
    @discardableResult
    public static func apply(_ c: VehicleProfile.Command, data d: [UInt8], to s: inout HealthSnapshot) -> Bool {
        if let name = c.decoder { return standard(name, c, data: d, to: &s) }
        if c.keepOnShort == true {
            let need = c.signals.map { bitsNeeded($0.fmt) }.max() ?? 0
            guard d.count * 8 >= need else { return false }
        }
        for sig in c.signals {
            if let n = c.exactBytes, d.count != n { s.assign(sig.id, nil, index: sig.index); continue }
            if let n = sig.fmt.count {
                let step = sig.fmt.stride ?? sig.fmt.len
                let start = sig.fmt.bix ?? 0
                var values: [Double] = []
                for k in 0..<n {
                    guard let v = value(d, sig.fmt, bix: start + k * step) else { values = []; break }
                    values.append(v)
                }
                s.assignArray(sig.id, values.count == n ? values : nil)
            } else {
                s.assign(sig.id, value(d, sig.fmt, bix: sig.fmt.bix ?? 0), index: sig.index)
            }
        }
        return true
    }

    static func bitsNeeded(_ f: VehicleProfile.Format) -> Int {
        let start = f.bix ?? 0
        guard let n = f.count else { return start + f.len }
        return start + (n - 1) * (f.stride ?? f.len) + f.len
    }

    /// Сырое число из `len` бит начиная с `bix` (старший бит вперёд), затем формула.
    static func value(_ d: [UInt8], _ f: VehicleProfile.Format, bix: Int) -> Double? {
        guard f.len > 0, f.len <= 32, bix >= 0, bix + f.len <= d.count * 8 else { return nil }
        if let v = f.valid {
            guard v.byte >= 0, v.byte < d.count, Int(d[v.byte]) & v.mask != 0 else { return nil }
        }
        var raw = 0
        for b in bix..<(bix + f.len) {
            raw = raw << 1 | Int((d[b / 8] >> (7 - UInt8(b % 8))) & 1)
        }
        if let n = f.nullRaw, n.contains(raw) { return nil }
        if f.sign == true, raw >= 1 << (f.len - 1) { raw -= 1 << f.len }
        var v = Double(raw)
        if let m = f.mul { v = v * m }
        if let dv = f.div { v = v / dv }
        if let a = f.add { v = v + a }
        if let r = f.round {
            let p = pow(10, Double(r))
            v = (v * p).rounded() / p
        }
        if let m = f.nullAbove, v > m { return nil }
        return v
    }

    /// Стандартные PID SAE J1979, которые формулой не описать.
    static func standard(_ name: String, _ c: VehicleProfile.Command, data d: [UInt8], to s: inout HealthSnapshot) -> Bool {
        switch name {
        case "j1979.egrTempA":   // 016B: A — поддержка, B — датчик A банк 1, D — датчик A банк 2 (у этой машины работает D)
            guard d.count >= 4, let id = c.signals.first?.id else { return false }
            let i = d[0] & 0x04 != 0 ? 3 : 1
            s.assign(id, Double(Int(d[i]) - 40), index: nil)
            return true
        case "jlr.percentByLength":   // заслонка второй турбины `03F0`/`03F1`: масштаб по длине ответа (не проверено)
            guard let id = c.signals.first?.id else { return false }
            s.assign(id, HealthDecoder.percentByLength(d), index: nil)
            return true
        default:
            return false
        }
    }
}

// MARK: - Поля снимка по имени

extension HealthSnapshot {
    /// Записать значение сигнала профиля в поле снимка. Целые поля — целой частью значения.
    mutating func assign(_ id: String, _ v: Double?, index: Int?) {
        let i = v.map { Int($0) }
        switch id {
        case "oilLevelMM": oilLevelMM = i
        case "oilVolumeL": oilVolumeL = v
        case "serviceKm": serviceKm = i
        case "odometerKm": odometerKm = i
        case "headC": headC = v
        case "fuelC": fuelC = v
        case "ecuVolts": ecuVolts = v
        case "vaneDesired": vaneDesired = v
        case "vaneActual": vaneActual = v
        case "boostDesiredKPa": boostDesiredKPa = v
        case "boostActualKPa": boostActualKPa = v
        case "mafGs": mafGs = v
        case "chargeAirC": chargeAirC = v
        case "shutoffDesired": shutoffDesired = v
        case "shutoffActual": shutoffActual = v
        case "throttleDesired": throttleDesired = v
        case "throttleActual": throttleActual = v
        case "egrDesired": egrDesired = v
        case "egrActual": egrActual = v
        case "bypassCommand": bypassCommand = v
        case "bypassPosition": bypassPosition = v
        case "egrGasC": egrGasC = v
        case "railDesiredMPa": railDesiredMPa = v
        case "railActualMPa": railActualMPa = v
        case "overheatsATF": overheatsATF = i
        case "overheatsOil": overheatsOil = i
        case "overheatsCoolant": overheatsCoolant = i
        case "rideMode": rideMode = i
        case "heightFront": heightFront = i
        case "heightRear": heightRear = i
        case "springsRaw":
            guard let index, let v else { return }
            var a = springsRaw ?? [.nan, .nan, .nan, .nan]
            if a.indices.contains(index) { a[index] = v }
            springsRaw = a
        case "tyresBar":
            guard let index, let v else { return }
            var a = tyresBar ?? [.nan, .nan, .nan, .nan]
            if a.indices.contains(index) { a[index] = v }
            tyresBar = a
        default: break
        }
    }

    mutating func assignArray(_ id: String, _ v: [Double]?) {
        if id == "injectorTrimsMg" { injectorTrimsMg = v }
    }

    /// Поля, которые различаются у двух снимков (NaN равен NaN: незаполненные места в массивах опор и шин).
    public func differences(from o: HealthSnapshot) -> [String] {
        func same(_ a: Double?, _ b: Double?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (x?, y?): return x == y || (x.isNaN && y.isNaN)
            default: return false
            }
        }
        func sameA(_ a: [Double]?, _ b: [Double]?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (x?, y?): return x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
            default: return false
            }
        }
        var out: [String] = []
        if oilLevelMM != o.oilLevelMM { out.append("oilLevelMM") }
        if !same(oilVolumeL, o.oilVolumeL) { out.append("oilVolumeL") }
        if serviceKm != o.serviceKm { out.append("serviceKm") }
        if odometerKm != o.odometerKm { out.append("odometerKm") }
        if !same(headC, o.headC) { out.append("headC") }
        if !same(fuelC, o.fuelC) { out.append("fuelC") }
        if !same(ecuVolts, o.ecuVolts) { out.append("ecuVolts") }
        if !same(vaneDesired, o.vaneDesired) { out.append("vaneDesired") }
        if !same(vaneActual, o.vaneActual) { out.append("vaneActual") }
        if !same(boostDesiredKPa, o.boostDesiredKPa) { out.append("boostDesiredKPa") }
        if !same(boostActualKPa, o.boostActualKPa) { out.append("boostActualKPa") }
        if !same(mafGs, o.mafGs) { out.append("mafGs") }
        if !same(chargeAirC, o.chargeAirC) { out.append("chargeAirC") }
        if !same(shutoffDesired, o.shutoffDesired) { out.append("shutoffDesired") }
        if !same(shutoffActual, o.shutoffActual) { out.append("shutoffActual") }
        if !same(throttleDesired, o.throttleDesired) { out.append("throttleDesired") }
        if !same(throttleActual, o.throttleActual) { out.append("throttleActual") }
        if !same(egrDesired, o.egrDesired) { out.append("egrDesired") }
        if !same(egrActual, o.egrActual) { out.append("egrActual") }
        if !same(bypassCommand, o.bypassCommand) { out.append("bypassCommand") }
        if !same(bypassPosition, o.bypassPosition) { out.append("bypassPosition") }
        if !same(egrGasC, o.egrGasC) { out.append("egrGasC") }
        if !sameA(injectorTrimsMg, o.injectorTrimsMg) { out.append("injectorTrimsMg") }
        if !same(railDesiredMPa, o.railDesiredMPa) { out.append("railDesiredMPa") }
        if !same(railActualMPa, o.railActualMPa) { out.append("railActualMPa") }
        if overheatsATF != o.overheatsATF { out.append("overheatsATF") }
        if overheatsOil != o.overheatsOil { out.append("overheatsOil") }
        if overheatsCoolant != o.overheatsCoolant { out.append("overheatsCoolant") }
        if rideMode != o.rideMode { out.append("rideMode") }
        if heightFront != o.heightFront { out.append("heightFront") }
        if heightRear != o.heightRear { out.append("heightRear") }
        if !sameA(springsRaw, o.springsRaw) { out.append("springsRaw") }
        if !sameA(tyresBar, o.tyresBar) { out.append("tyresBar") }
        return out
    }
}
