import Foundation

/// Отчёт одной диагностики: что ответило, какие коды, состояние сажевого фильтра в этот момент.
/// Хранится на телефоне (история отчётов), из него собирается PDF для сервиса. VIN — только здесь, не в журнале.
public struct DiagnosticReport: Codable, Equatable, Identifiable, Sendable {
    public struct Module: Codable, Equatable, Identifiable, Sendable {
        public var info: ModuleInfo
        /// Блок ответил на чтение ошибок (в том числе отказом — значит, он есть на машине).
        public var answered: Bool
        /// Код отказа блока (`7F 19 xx`), если он отказал.
        public var refusal: UInt8?
        public var dtcs: [DTC]
        public var partNumber: String?
        public var software: String?
        public var systemName: String?
        /// Когда ошибки этого блока стирали и что было в блоке при повторном чтении сразу после стирания
        /// (для стирания всего блока — вернувшиеся; для стирания по одной — оставшиеся и вернувшиеся).
        public var clearedAt: Date?
        public var returnedAfterClear: [DTC]?
        /// Какие коды стирали по одной (`display`); `nil` — стирали весь блок.
        public var clearTargets: [String]?
        /// Блок отказался удалять код по одной (`7F 14 31`) — удаляет только все ошибки сразу.
        public var singleClearUnsupported: Bool?
        /// Коды, которые удалить не удалось (`display` → причина). Успешное удаление снимает запись.
        public var clearFailures: [String: ClearFailure]?
        /// Коды, которые в прошлых отчётах удаляли, а при этой диагностике они снова есть (`display` → когда удаляли).
        public var reappearedAfter: [String: Date]?

        /// Что стало с кодом (решение владельца 20.11, как лампы на приборке): удалена — зелёная; не удалена (блок
        /// отказал, не ответил или сразу после удаления снова видит неисправность) — красная, нужен сервис;
        /// появилась снова (удаляли раньше, позже обнаружена опять) — оранжевая, решает владелец. `nil` — не удаляли.
        public func clearOutcome(_ d: DTC) -> ClearOutcome? {
            if let f = clearFailures?[d.display] { return .failed(f) }
            if wasErased(d) { return .erased }
            if returnedAfterErase(d) { return .failed(.stillPresent) }
            if let at = reappearedAfter?[d.display] { return .reappeared(at) }
            return nil
        }
        /// Итог блока: сколько кодов удалено, не удалено, появилось снова.
        public var outcomeCounts: (erased: Int, failed: Int, reappeared: Int) {
            var e = 0, f = 0, r = 0
            for d in dtcs {
                switch clearOutcome(d) {
                case .erased?: e += 1
                case .failed?: f += 1
                case .reappeared?: r += 1
                case nil: break
                }
            }
            return (e, f, r)
        }

        /// Код удалили (весь блок или именно его) и при повторном чтении его нет.
        public func wasErased(_ d: DTC) -> Bool {
            guard clearedAt != nil, clearTargets?.contains(d.display) ?? true else { return false }
            return !(returnedAfterClear ?? []).contains { Self.same($0, d) }
        }
        /// Код удаляли, но он сразу вернулся — неисправность есть сейчас.
        public func returnedAfterErase(_ d: DTC) -> Bool {
            guard clearedAt != nil, clearTargets?.contains(d.display) ?? true else { return false }
            return (returnedAfterClear ?? []).contains { Self.same($0, d) }
        }
        /// Один и тот же код: совпадает полностью, или у одного нет типа неисправности (OBD `P2463` и UDS `P2463-00`
        /// — одна ошибка двигателя; найдено владельцем 20.11: удалённая и вернувшаяся считалась «удалена»).
        static func same(_ a: DTC, _ b: DTC) -> Bool {
            a.display == b.display || (a.code == b.code && (a.failureType == nil || b.failureType == nil))
        }
        /// Вернувшиеся после стирания (только из тех, что стирали).
        public var returnedTargets: [DTC] { dtcs.filter { returnedAfterErase($0) } }

        public var id: UInt16 { info.request }

        public init(info: ModuleInfo, answered: Bool, refusal: UInt8? = nil, dtcs: [DTC] = [],
                    partNumber: String? = nil, software: String? = nil, systemName: String? = nil) {
            self.info = info
            self.answered = answered
            self.refusal = refusal
            self.dtcs = dtcs
            self.partNumber = partNumber
            self.software = software
            self.systemName = systemName
        }
    }

    /// Ошибки стандарта OBD двигателя или коробки.
    public struct OBD: Codable, Equatable, Sendable {
        public var stored: [DTC] = []
        public var pending: [DTC] = []
        public var permanent: [DTC] = []
        public var answered = false
        public init() {}
        public var all: [DTC] { stored + pending + permanent }
    }

    /// Сажевый фильтр и жидкости в момент проверки (того, что уже было на экране; `nil` — не было данных).
    public struct Snapshot: Codable, Equatable, Sendable {
        public var sootGrams: Double?
        public var fillPercent: Double?
        public var regen: String?
        public var exhaustMaxC: Double?
        public var deltaKPa: Double?
        public var oilC: Double?
        public var coolantC: Double?
        public var atfC: Double?
        public var boardVolts: Double?
        public var rpm: Double?
        public init() {}
    }

    public var id: UUID
    public var date: Date
    public var vin: String?
    public var modules: [Module]
    public var engineOBD: OBD
    public var transmissionOBD: OBD
    public var snapshot: Snapshot
    public var note: String
    /// Диагностику остановили до конца — отчёт неполный.
    public var interrupted: Bool
    /// Экспресс-отчёт: ошибки двигателя, замеченные во время мониторинга и стёртые без полной диагностики.
    public var express: Bool?

    public init(id: UUID = UUID(), date: Date = Date(), vin: String? = nil, modules: [Module] = [],
                engineOBD: OBD = OBD(), transmissionOBD: OBD = OBD(), snapshot: Snapshot = Snapshot(),
                note: String = "", interrupted: Bool = false, express: Bool? = nil) {
        self.id = id
        self.date = date
        self.vin = vin
        self.modules = modules
        self.engineOBD = engineOBD
        self.transmissionOBD = transmissionOBD
        self.snapshot = snapshot
        self.note = note
        self.interrupted = interrupted
        self.express = express
    }

    public var answeredModules: [Module] { modules.filter(\.answered) }
    /// Блоки с ошибками, которые ещё есть смысл стирать: не стирали или после стирания ошибки вернулись.
    public var modulesToClear: [Module] {
        modulesWithCodes.filter { m in m.dtcs.contains { m.clearOutcome($0) != .erased } }
    }
    /// Ошибок сейчас: у стёртых блоков — только вернувшиеся после стирания; OBD-коды двигателя/коробки считаются
    /// стёртыми вместе с их блоком. Для значка на главном экране и строки отчёта.
    public var currentCodeCount: Int {
        // Только коды этого отчёта, кроме удалённых (вернувшиеся при повторном чтении чужие коды — не в счёт).
        let modulesNow = modules.reduce(0) { sum, m in
            sum + m.dtcs.filter { m.clearOutcome($0) != .erased }.count
        }
        let obdCleared = modules.contains { ($0.info.request == 0x7E0 || $0.info.request == 0x7E1) && $0.clearedAt != nil }
        return modulesNow + (obdCleared ? 0 : extraOBD.count)
    }
    /// То же, без игнорируемых владельцем кодов (по коду без типа неисправности: «B1030»).
    public func currentCodeCount(ignoring ignored: Set<String>) -> Int {
        guard !ignored.isEmpty else { return currentCodeCount }
        let modulesNow = modules.reduce(0) { sum, m in
            sum + m.dtcs.filter { m.clearOutcome($0) != .erased && !ignored.contains($0.code) }.count
        }
        let obdCleared = modules.contains { ($0.info.request == 0x7E0 || $0.info.request == 0x7E1) && $0.clearedAt != nil }
        return modulesNow + (obdCleared ? 0 : extraOBD.filter { !ignored.contains($0.code) }.count)
    }
    /// Счёт для строки «было · удалено · не удалены» и «появились снова».
    public var erasedCount: Int { modules.reduce(0) { $0 + $1.outcomeCounts.erased } }
    public var failedCount: Int { modules.reduce(0) { $0 + $1.outcomeCounts.failed } }
    public var reappearedCount: Int { modules.reduce(0) { $0 + $1.outcomeCounts.reappeared } }
    /// Пробовали ли удалять хоть что-то в этом отчёте (удачно или нет).
    public var clearAttempted: Bool { wasCleared || modules.contains { !($0.clearFailures ?? [:]).isEmpty } }

    /// Отметить коды, которые в прошлых отчётах удаляли, а сейчас они снова есть: по каждому коду смотрим самый
    /// свежий прошлый отчёт, где был этот блок с этим кодом; если там код удалён — «появилась снова».
    public mutating func markReappeared(history: [DiagnosticReport]) {
        let past = history.filter { $0.id != id }.sorted { $0.date > $1.date }
        for mi in modules.indices {
            let m = modules[mi]
            var found: [String: Date] = [:]
            for d in m.dtcs {
                for r in past {
                    guard let pm = r.modules.first(where: { $0.info.request == m.info.request }),
                          let pd = pm.dtcs.first(where: { Module.same($0, d) }) else { continue }
                    if pm.clearOutcome(pd) == .erased, let at = pm.clearedAt { found[d.display] = at }
                    break
                }
            }
            modules[mi].reappearedAfter = found.isEmpty ? nil : found
        }
    }

    /// Стирали ли что-нибудь в этом отчёте.
    public var wasCleared: Bool { modules.contains { $0.clearedAt != nil } }

    /// Блоки, где стёрли и ничего не вернулось.
    public var clearedClean: [Module] {
        modulesWithCodes.filter { m in m.dtcs.allSatisfy { m.clearOutcome($0) == .erased } }
    }
    public var modulesWithCodes: [Module] { modules.filter { !$0.dtcs.isEmpty } }
    public var cleanModules: [Module] { modules.filter { $0.answered && $0.dtcs.isEmpty } }
    /// Всего ошибок: коды блоков; OBD двигателя и коробки — только те, которых нет среди кодов блоков.
    public var codeCount: Int { modules.reduce(0) { $0 + $1.dtcs.count } + extraOBD.count }

    /// Коды OBD, которых блок двигателя/коробки не показал своим заводским чтением (обычно они совпадают).
    public var extraOBD: [DTC] {
        let fromModules = Set(modules.filter { $0.info.request == 0x7E0 || $0.info.request == 0x7E1 }
            .flatMap(\.dtcs).map(\.code))
        var seen = Set<String>()
        return (engineOBD.all + transmissionOBD.all).filter { !fromModules.contains($0.code) && seen.insert($0.code).inserted }
    }

    /// Ключи кодов для сравнения отчётов: «адрес:код-тип».
    public var codeKeys: Set<String> {
        Set(modules.flatMap { m in m.dtcs.map { "\(m.info.requestHex):\($0.display)" } }
            + extraOBD.map { "OBD:\($0.code)" })
    }

    /// Что изменилось по сравнению с прошлым отчётом: новые коды и ушедшие.
    public func changes(since previous: DiagnosticReport?) -> (new: Int, gone: Int)? {
        guard let previous else { return nil }
        return (codeKeys.subtracting(previous.codeKeys).count, previous.codeKeys.subtracting(codeKeys).count)
    }

    /// Модель по VIN Land Rover: `SALW…` — Range Rover Sport, `SALG…` — Range Rover. Иначе — `nil`.
    public static func vehicleName(vin: String?) -> String? {
        guard let v = vin?.uppercased(), v.count == 17 else { return nil }
        if v.hasPrefix("SALW") { return "Range Rover Sport" }
        if v.hasPrefix("SALG") { return "Range Rover" }
        if v.hasPrefix("SAL") { return "Land Rover" }
        if v.hasPrefix("SAJ") { return "Jaguar" }
        return nil
    }
}

/// Почему код не удалён.
public enum ClearFailure: String, Codable, Sendable {
    /// Блок не удаляет коды по одной — только все сразу (`7F 14 31` и подобные).
    case singleUnsupported
    /// Блок отказал в удалении.
    case refused
    /// Блок не ответил на удаление.
    case noAnswer
    /// Блок принял удаление, но сразу снова видит неисправность — она есть сейчас.
    case stillPresent
}

/// Что стало с кодом после удаления.
public enum ClearOutcome: Equatable, Sendable {
    /// Удалён: при повторном чтении кода нет.
    case erased
    /// Не удалён — причина (в том числе «блок сразу снова видит неисправность»).
    case failed(ClearFailure)
    /// Удаляли раньше (дата), а при этой диагностике код снова есть.
    case reappeared(Date)
}
