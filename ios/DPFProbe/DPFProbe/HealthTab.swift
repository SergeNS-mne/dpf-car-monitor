import SwiftUI
import ProbeCore

// Вкладка «Состояние» (дизайн утверждён владельцем 21.11.2026): белые раскрывающиеся карточки, стрелка слева,
// серый значок, справа в заголовке — слово-статус; цветом только статус и графики (DESIGN.md).
// Данные — `ProbeModel.health` (читается группами в опросе: раз в 60 с, при открытой вкладке — раз в 10 с).
// Демо для снимков: `-demoDPF passive -openState [-expand=oil,suspension]`.

/// Переходы с вкладки «Состояние» на отдельные экраны.
enum HealthRoute: Hashable { case oilJLR, oilJLRJournal }

enum HealthBlock: String, CaseIterable, Identifiable {
    case oil, cooling, turbo, egr, injectors, gearbox, suspension, tyres
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .oil: return "Масло"
        case .cooling: return "Охлаждение и питание"
        case .turbo: return "Турбина и наддув"
        case .egr: return "EGR"
        case .injectors: return "Форсунки"
        case .gearbox: return "Коробка"
        case .suspension: return "Пневмоподвеска"
        case .tyres: return "Шины"
        }
    }
    var icon: String {
        switch self {
        case .oil: return "drop"
        case .cooling: return "thermometer.medium"
        case .turbo: return "fan"
        case .egr: return "arrow.triangle.2.circlepath"
        case .injectors: return "syringe"
        case .gearbox: return "gearshape.2"
        case .suspension: return "car.side"
        case .tyres: return "circle.circle"
        }
    }
}

extension HealthStatus {
    var word: LocalizedStringKey {
        switch self {
        case .ok: return "норма"
        case .watch: return "внимание"
        case .alert: return "проверить"
        case .noData: return "нет данных"
        }
    }
    var color: Color {
        switch self {
        case .ok: return Color(red: 0.10, green: 0.50, blue: 0.20)   // status-green-text
        case .watch: return .orange
        case .alert: return .red
        case .noData: return .secondary
        }
    }
}

struct HealthTab: View {
    @ObservedObject var model: ProbeModel
    @State private var expanded: Set<HealthBlock> = {
        guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-expand=") }) else { return [] }
        return Set(arg.dropFirst("-expand=".count).split(separator: ",").compactMap { HealthBlock(rawValue: String($0)) })
    }()

    private var blocks: [HealthBlock] {
        HealthBlock.allCases.filter { b in
            switch b {
            case .tyres: return model.health.tyresBar != nil
            default: return true
            }
        }
    }

    var body: some View {
        // Своя шапка «Состояние» — системная панель скрыта; она нужна только экрану «Масло по JLR» (кнопка назад).
        NavigationStack {
            content
                .navigationTitle("Состояние")
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: HealthRoute.self) { r in
                    switch r {
                    case .oilJLR: OilJLRView(model: model)
                    case .oilJLRJournal: OilJLRJournalView(model: model)
                    }
                }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Состояние")
                        .font(.system(size: 25, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        Text(subtitle(now: ctx.date))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.bottom, 2)
                ForEach(blocks) { block in
                    HealthCard(block: block, model: model, expanded: expanded.contains(block)) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            if expanded.contains(block) { expanded.remove(block) } else { expanded.insert(block) }
                        }
                    }
                }
                if model.health.tyresBar == nil {
                    Text("Шины появятся, если на машине есть датчики давления.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, CardInset.margin)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
    }

    private func subtitle(now: Date) -> String {
        guard let at = model.healthUpdatedAt else {
            return String(localized: "Данных ещё нет — включите мониторинг и заведите двигатель")
        }
        let warm = (model.coolantC ?? 0) >= 70
        let ago = RegenFormat.ago(at, now: now)
        return warm ? String(localized: "двигатель прогрет · обновлено \(ago)") : String(localized: "обновлено \(ago)")
    }
}

// MARK: - Карточка

private struct HealthCard: View {
    let block: HealthBlock
    @ObservedObject var model: ProbeModel
    let expanded: Bool
    let toggle: () -> Void

    private var h: HealthSnapshot { model.health }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        DisclosureChevron(expanded: expanded)
                        Image(systemName: block.icon)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        Text(block.title).font(.headline)
                        Spacer(minLength: 4)
                        Text(status.word)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(status.color)
                    }
                    // До двух строк: при крупном тексте строка обрезалась многоточием («до замены 4 280…»).
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .padding(.leading, CardInset.chevronColumn + 28)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("раскрыто") : Text("свёрнуто"))

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    details
                }
                .padding(.leading, CardInset.chevronColumn)
                .transition(.opacity)
            }
        }
        .padding(.vertical, 2)
        .card()
    }

    // MARK: Оценка и строка под заголовком

    /// Норма высоты осей — медиана прошлых стоянок на стандартной высоте (`HealthHistory.heightBaseline`).
    private var heightBase: (front: Int, rear: Int)? { HealthHistory.heightBaseline(model.suspensionHistory) }

    /// «93 ед. · норма 93»; пока стоянок мало — «93 ед. · запоминаю норму».
    private func heightText(_ v: Int?, base: Int?) -> String? {
        guard let v else { return nil }
        return base.map { String(localized: "\(v) ед. · норма \($0)") } ?? String(localized: "\(v) ед. · запоминаю норму")
    }

    /// Оранжевая — ось на стандартной высоте ушла от нормы больше допуска (`HealthHistory.heightOff`).
    private func heightColor(_ v: Int?, base: Int?) -> Color? {
        guard h.rideMode == 1, let v, let base, abs(v - base) > HealthHistory.heightTolerance else { return nil }
        return .orange
    }

    /// «93 · 117 ед.» — спереди и сзади: разные датчики, их числа между собой не сравниваются.
    private func dotPair(_ f: Int?, _ r: Int?) -> String? {
        guard let f, let r else { return nil }
        return String(localized: "\(f) · \(r) ед.")
    }

    /// «стоял 14 ч 5 мин» — сколько машина стояла между замерами.
    private func startCaption(_ s: SuspensionStartSample) -> String? {
        guard let m = s.standingMin else { return nil }
        return m >= 60 ? String(localized: "стоял \(m / 60) ч \(m % 60) мин") : String(localized: "стоял \(m) мин")
    }

    /// «последнее ТО 65 618 км · по расчёту, интервал машины 13 000 км · свой интервал 7 000 км» — от какого ТО идёт
    /// расчёт и откуда он: указан владельцем, по сбросу счётчика в сервисе или по интервалу рынка.
    private var serviceCaption: String? {
        guard let odo = model.serviceOdometerKm else { return nil }
        var parts = [String(localized: "последнее ТО \(odo.formatted()) км")]
        if let manual = model.lastServiceManual {
            parts.append(manual.date.map { $0.formatted(date: .long, time: .omitted) + " · " + String(localized: "указано вами") }
                         ?? String(localized: "указано вами"))
        } else if let reset = model.oilService.resetSeenAt {
            parts.append(String(localized: "\(reset.formatted(date: .numeric, time: .omitted)), по сбросу счётчика"))
        } else if let interval = model.serviceIntervalKm {
            parts.append(String(localized: "по расчёту, интервал машины \(interval.formatted()) км"))
        }
        if let own = model.ownOilInterval { parts.append(String(localized: "свой интервал \(own.formatted()) км")) }
        return parts.joined(separator: " · ")
    }

    private var suspensionDiffs: (front: Double?, rear: Double?) { HealthHistory.sideDifferences(model.suspensionHistory) }
    private var heightOff: Bool {
        h.rideMode == 1 && HealthHistory.heightOff(front: h.heightFront, rear: h.heightRear,
                                                   baseline: HealthHistory.heightBaseline(model.suspensionHistory))
    }

    private var status: HealthStatus {
        switch block {
        case .oil:
            // Температура масла — по тем же нормам, что плитка «Масло» на главном экране (FluidNorms).
            let temp: HealthStatus
            switch model.oilC.flatMap({ FluidNorms.level(.oil, $0) }) {
            case .overheat?: temp = .alert
            case .attention?: temp = .watch
            case nil: temp = .noData
            default: temp = .ok
            }
            // Свой интервал включён — «внимание» и «проверить» по нему, иначе по ТО машины.
            // Уровень — только прогретый замер против своей нормы в мм (решение владельца 12.12.2026, `OilLevelRule`).
            return max(HealthRules.oil(levelMM: model.oilSettled?.levelMM, oilC: model.oilSettled?.oilC,
                                       baselineMM: model.oilBaselineMM,
                                       serviceKm: model.ownOilRemainingKm ?? h.serviceKm), temp)
        case .cooling: return HealthRules.cooling(coolantC: model.coolantC, volts: h.ecuVolts)
        case .turbo:
            return model.vaneStatus == .noData ? HealthRules.tracking(desired: h.vaneDesired, actual: h.vaneActual) : model.vaneStatus
        case .egr:
            let t = model.egrStatus == .noData ? HealthRules.tracking(desired: h.egrDesired, actual: h.egrActual) : model.egrStatus
            // Только клапан «задано → факт»: байпас по температуре газов не оценивается (решение владельца 23.11).
            return t
        case .injectors: return HealthRules.injectors(h.injectorTrimsMg)
        case .gearbox:
            return HealthRules.gearbox(atfC: model.atfC, overheats: [h.overheatsATF, h.overheatsOil, h.overheatsCoolant])
        case .suspension:
            guard h.rideMode != nil || h.springsRaw != nil else { return .noData }
            let d = suspensionDiffs
            if d.front == nil, d.rear == nil { return heightOff ? .watch : .ok }   // ещё нет замеров на стоянке
            return HealthRules.suspension(frontDiffPct: d.front, rearDiffPct: d.rear, heightOff: heightOff)
        case .tyres: return HealthRules.tyres(h.tyresBar)
        }
    }

    private var summary: String {
        let noData = String(localized: "нет данных — включите мониторинг")
        switch block {
        case .oil:
            guard model.oilC != nil || model.oilSettled != nil else { return noData }
            // Главное — температура; объём — только верный замер на стоянке, уровень в мм — в подробностях.
            return join([model.oilC.map { "\(Int($0)) °C" },
                         model.oilSettled?.volumeL.map { String(localized: "\(one($0)) л") },
                         model.ownOilRemainingKm.map { String(localized: "до замены \($0.formatted()) км") }
                            ?? h.serviceKm.map { String(localized: "до ТО \($0.formatted()) км") }])
        case .cooling:
            guard model.coolantC != nil || h.headC != nil else { return noData }
            return join([model.coolantC.map { String(localized: "ОЖ \(Int($0)) °C") },
                         h.headC.map { String(localized: "ГБЦ \(Int($0)) °C") },
                         h.ecuVolts.map { String(localized: "сеть \(one($0)) В") }])
        case .turbo:
            guard let d = h.vaneDesired, let a = h.vaneActual else { return noData }
            var s = String(localized: "лопатки \(Int(d.rounded())) → \(Int(a.rounded())) %")
            if let bd = h.boostDesiredKPa, let ba = h.boostActualKPa {
                s += " · " + String(localized: "наддув \(Int(bd.rounded())) / \(Int(ba.rounded())) кПа")
            }
            return s
        case .egr:
            guard let d = h.egrDesired, let a = h.egrActual else { return noData }
            return join([String(localized: "клапан \(one(d)) → \(one(a)) %"), bypassWord])
        case .injectors:
            guard let t = h.injectorTrimsMg, let m = t.map(abs).max() else { return noData }
            return String(localized: "6 цилиндров · разброс ±\(one(m)) мг")
        case .gearbox:
            let counts = [h.overheatsATF, h.overheatsOil, h.overheatsCoolant].compactMap { $0 }
            guard model.atfC != nil || !counts.isEmpty else { return noData }
            let over = counts.contains { $0 > 0 }
                ? String(localized: "перегревы: АКПП \(h.overheatsATF ?? 0) · масло \(h.overheatsOil ?? 0) · ОЖ \(h.overheatsCoolant ?? 0)")
                : String(localized: "перегревов не было")
            return join([model.atfC.map { "\(Int($0)) °C" }, over])
        case .suspension:
            guard h.rideMode != nil || h.springsRaw != nil else { return noData }
            let d = suspensionDiffs
            let sides: String
            if let m = [d.front, d.rear].compactMap({ $0 }).max() {
                sides = m > 15 ? String(localized: "стороны расходятся на \(Int(m.rounded())) %") : String(localized: "стороны ровные")
            } else {
                sides = String(localized: "сравнение — после замеров на стоянке")
            }
            return join([rideModeName, sides])
        case .tyres:
            guard let t = h.tyresBar else { return noData }
            return t.map { $0.isFinite ? one($0) : "—" }.joined(separator: " · ") + " " + String(localized: "бар")
        }
    }

    private var bypassWord: String? {
        guard let c = h.bypassCommand else { return nil }
        return c >= 50 ? String(localized: "байпас открыт") : String(localized: "байпас закрыт")
    }

    private var rideModeName: String? {
        switch h.rideMode {
        case 1: return String(localized: "стандартный")
        case 2: return String(localized: "внедорожный")
        case 4: return String(localized: "посадочный")
        case 60: return String(localized: "скоростной")   // 0x3C — Speed Lowering (брошюры Land Rover RRS MY2018/2020)
        case 13: return String(localized: "транспортный")
        case let m?: return String(localized: "режим высоты \(m)")
        case nil: return nil
        }
    }

    // MARK: Подробности

    @ViewBuilder private var details: some View {
        switch block {
        case .oil:
            DetailRow("Уровень сейчас", model.oilSettled.map { String(localized: "\($0.levelMM) мм") })
            DetailRow("Объём", model.oilSettled?.volumeL.map { String(localized: "\(one($0)) л") })
            DetailRow("Замер", model.oilSettled.map { $0.date.formatted(date: .abbreviated, time: .shortened) })
            DetailRow("Обычный уровень", model.oilBaselineMM.map { String(localized: "\(Int($0.rounded())) мм") })
            // Холодный замер уровень показывает, но не оценивается (решение владельца 12.12.2026).
            if let s = model.oilSettled, !OilLevelRule.isComparable(s) {
                Caption(String(localized: "оценка — когда масло прогреется до \(Int(OilLevelRule.minOilC)) °C"))
            }
            DetailRow("Температура", model.oilC.map { "\(Int($0)) °C" })
            // «До ТО» — число машины, всегда (решение владельца 22.11, подтверждено 12.12). Со своим интервалом —
            // «До замены масла»: пробег последнего ТО программа считает сама по рынку машины (решение 12.12.2026).
            DetailRow("До ТО", h.serviceKm.map { String(localized: "\($0.formatted()) км") })
            if model.ownOilInterval != nil {
                DetailRow("До замены масла", model.ownOilRemainingKm.map { String(localized: "\($0.formatted()) км") })
            }
            if let c = serviceCaption { Caption(c) }
            if let cut = model.serviceShortenedKm {
                DetailRow("Машина сократила интервал", String(localized: "на \(cut.formatted()) км"))
                Caption(String(localized: "возможно, из-за топлива в масле"))
            }
            // Уровень по методике JLR — строка-переход на отдельный экран (спецификация 04.12.2026). Графиков,
            // пояснения и кнопок в карточке нет; «уровень при пуске» и уровень на горячем пишутся в журнал и историю дальше.
            Divider()
            OilJLRLinkRow(last: model.oilJLRHistory.last)
        case .cooling:
            DetailRow("Охлаждающая жидкость", model.coolantC.map { "\(Int($0)) °C" })
            DetailRow("Головка блока", h.headC.map { "\(Int($0)) °C" })
            DetailRow("Топливо", h.fuelC.map { "\(Int($0)) °C" })
            DetailRow("Напряжение сети", h.ecuVolts.map { String(localized: "\(one($0)) В") })
        case .turbo:
            TargetBar(title: String(localized: "Лопатки турбины"), target: h.vaneDesired, actual: h.vaneActual)
            DetailRow("Наддув: задано / факт", pair(h.boostDesiredKPa, h.boostActualKPa, unit: String(localized: "кПа")))
            DetailRow("Расход воздуха", h.mafGs.map { String(localized: "\(one($0)) г/с") })
            DetailRow("Воздух после интеркулера", h.chargeAirC.map { "\(Int($0)) °C" })
            Note("100 % — лопатки закрыты. На холостых 70–85 %, под нагрузкой открываются. Задано и факт должны совпадать.")
            // Только двухтурбинные: у одной турбины блок отвечает отказом, значений нет — строк не видно.
            if h.shutoffDesired != nil || h.shutoffActual != nil {
                TargetBar(title: String(localized: "Заслонка второй турбины"), target: h.shutoffDesired, actual: h.shutoffActual)
                Note("Закрыта — работает одна турбина, открыта — подключена вторая. Показано для сведения: команды взяты из руководства JLR и ещё не проверены на машине, статус по ним не ставится.")
            }
        case .egr:
            TargetBar(title: String(localized: "Клапан EGR"), target: h.egrDesired, actual: h.egrActual)
            DetailRow("Байпас охладителя", h.bypassCommand.map { $0 >= 50 ? String(localized: "открыт") : String(localized: "закрыт") })
            DetailRow("Температура газов EGR", h.egrGasC.map { "\(Int($0)) °C" })
            Note("Факт обычно на 2–4 % выше заданного — это норма. Короткие скачки при разгоне не считаются: «внимание» — расхождение больше 8 % два чтения подряд. Байпас показан для сведения: по температуре газов его исправность не оценивается — она больше зависит от нагрузки, чем от байпаса.")
        case .injectors:
            if let t = h.injectorTrimsMg {
                Text("Поправка топлива по цилиндрам, мг · ноль посередине")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(Array(t.enumerated()), id: \.offset) { i, v in
                    CylinderBar(number: i + 1, value: v, limit: 4)
                }
            }
            DetailRow("Давление в рампе: задано / факт", pair(h.railDesiredMPa, h.railActualMPa, unit: String(localized: "МПа")))
        case .gearbox:
            DetailRow("Температура АКПП", model.atfC.map { "\(Int($0)) °C" })
            DetailRow("Перегревы АКПП / масла / ОЖ",
                      h.overheatsATF.map { "\($0) / \(h.overheatsOil ?? 0) / \(h.overheatsCoolant ?? 0)" })
        case .suspension:
            DetailRow("Режим подвески", rideModeName)
            DetailRow("Давление перед: лев. / прав.", springs(0, 1))
            DetailRow("Давление зад: лев. / прав.", springs(2, 3))
            // Каждая ось — со своей нормой (числа переднего и заднего датчиков между собой не сравниваются);
            // ушла от нормы — строка оранжевая (вместо строки «Посадка кузова», решение владельца 26.11).
            DetailRow("Высота спереди", heightText(h.heightFront, base: heightBase?.front), color: heightColor(h.heightFront, base: heightBase?.front))
            DetailRow("Высота сзади", heightText(h.heightRear, base: heightBase?.rear), color: heightColor(h.heightRear, base: heightBase?.rear))
            let d = suspensionDiffs
            DetailRow("Разница сторон", (d.front != nil || d.rear != nil)
                      ? String(localized: "перед \(Int((d.front ?? 0).rounded())) % · зад \(Int((d.rear ?? 0).rounded())) %") : nil)
            if let s = model.suspensionStartHistory.last {
                if let b = s.before {
                    DetailRow("Перед стоянкой: спереди / сзади", dotPair(b.heightFront, b.heightRear))
                }
                DetailRow("При пуске: спереди / сзади", dotPair(s.atStart.heightFront, s.atStart.heightRear))
                if let c = startCaption(s) { Caption(c) }
            }
            Note("Давление и высота — в единицах блока подвески, без перевода в бары и мм. Если при пуске высота сильно отличается от высоты перед стоянкой, — подвеска травит воздух. «Скоростной» — от 105 км/ч машина сама опускается примерно на 1,5 см и поднимается при замедлении.")
        case .tyres:
            let names = [String(localized: "Перед лев."), String(localized: "Перед прав."),
                         String(localized: "Зад лев."), String(localized: "Зад прав.")]
            ForEach(0..<4, id: \.self) { i in
                DetailRowText(names[i], (h.tyresBar?[i]).flatMap { $0.isFinite ? String(localized: "\(one($0)) бар") : nil })
            }
        }
    }

    private func springs(_ l: Int, _ r: Int) -> String? {
        guard let b = h.springsRaw, b[l].isFinite, b[r].isFinite else { return nil }
        return String(localized: "\(Int(b[l])) / \(Int(b[r])) ед.")
    }

    private func pair(_ a: Double?, _ b: Double?, unit: String) -> String? {
        guard let a, let b else { return nil }
        return "\(one(a)) / \(one(b)) \(unit)"
    }
}

private func one(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
private func join(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

// MARK: - Строки и графики

private struct DetailRow: View {
    let title: LocalizedStringKey
    let value: String?
    var color: Color? = nil
    init(_ title: LocalizedStringKey, _ value: String?, color: Color? = nil) { self.title = title; self.value = value; self.color = color }
    var body: some View {
        TitleValueLayout {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            ValueLine(text: value ?? "—", color: color)
        }
    }
}

private struct DetailRowText: View {
    let title: String
    let value: String?
    init(_ title: String, _ value: String?) { self.title = title; self.value = value }
    var body: some View {
        TitleValueLayout {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            ValueLine(text: value ?? "—")
        }
    }
}

/// Значение строки подробностей: всегда одной строкой — число не разрывается («+0,» / «33»).
private struct ValueLine: View {
    let text: String
    var color: Color? = nil
    var body: some View {
        Text(verbatim: text).font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(color ?? .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

/// «Название — значение» (12.12.2026, крупный шрифт у тестировщика): значение справа целиком, название переносится
/// рядом, как раньше. Если при крупном тексте названию остаётся меньше 45 % ширины, значение уходит на строку ниже,
/// к правому краю. При обычном шрифте строки выглядят как прежде.
struct TitleValueLayout: Layout {
    var spacing: CGFloat = 8
    var minTitleShare: CGFloat = 0.45

    private struct Plan { var side: Bool; var titleSize: CGSize; var valueSize: CGSize }

    private func plan(_ width: CGFloat, _ subviews: Subviews) -> Plan {
        let v = subviews[1].sizeThatFits(.unspecified)
        let rest = width - v.width - spacing
        if rest >= width * minTitleShare {
            return Plan(side: true, titleSize: subviews[0].sizeThatFits(ProposedViewSize(width: rest, height: nil)), valueSize: v)
        }
        let vw = min(v.width, width)
        return Plan(side: false, titleSize: subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)),
                    valueSize: subviews[1].sizeThatFits(ProposedViewSize(width: vw, height: nil)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? (subviews[0].sizeThatFits(.unspecified).width + spacing + subviews[1].sizeThatFits(.unspecified).width)
        let p = plan(width, subviews)
        if p.side {
            let tb = subviews[0].dimensions(in: ProposedViewSize(p.titleSize))[VerticalAlignment.firstTextBaseline]
            let vb = subviews[1].dimensions(in: ProposedViewSize(p.valueSize))[VerticalAlignment.firstTextBaseline]
            let shift = tb - vb
            return CGSize(width: width, height: max(p.titleSize.height, p.valueSize.height + max(shift, 0)) + max(-shift, 0))
        }
        return CGSize(width: width, height: p.titleSize.height + 2 + p.valueSize.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let p = plan(bounds.width, subviews)
        if p.side {
            // По первой строке текста — как HStack(alignment: .firstTextBaseline).
            let tb = subviews[0].dimensions(in: ProposedViewSize(p.titleSize))[VerticalAlignment.firstTextBaseline]
            let vb = subviews[1].dimensions(in: ProposedViewSize(p.valueSize))[VerticalAlignment.firstTextBaseline]
            let shift = tb - vb
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + max(-shift, 0)), proposal: ProposedViewSize(p.titleSize))
            subviews[1].place(at: CGPoint(x: bounds.maxX - p.valueSize.width, y: bounds.minY + max(shift, 0)),
                              proposal: ProposedViewSize(p.valueSize))
        } else {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: ProposedViewSize(p.titleSize))
            subviews[1].place(at: CGPoint(x: bounds.maxX - p.valueSize.width, y: bounds.minY + p.titleSize.height + 2),
                              proposal: ProposedViewSize(p.valueSize))
        }
    }
}

/// Строка-переход «Уровень по методике JLR» внизу карточки «Масло» (вариант владельца 04.12.2026): название — синяя
/// подчёркнутая ссылка, справа последний замер (мм и литры одним шрифтом) и синяя стрелка в кружке; нажимается вся строка.
private struct OilJLRLinkRow: View {
    let last: OilJLRSample?
    var body: some View {
        NavigationLink(value: HealthRoute.oilJLR) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    TitleValueLayout {
                        Text("Уровень по методике JLR")
                            .font(.subheadline)
                            .foregroundStyle(Color.accentColor)
                            .underline()
                        ValueLine(text: last.map(OilJLRText.value) ?? "—")
                    }
                    if let last { Caption(OilJLRText.caption(last, odometer: false)) }
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.accentColor.opacity(0.12)))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Открыть экран замера уровня масла по методике JLR"))
    }
}

/// Мелкая серая подпись под строкой подробностей.
struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(verbatim: text).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, -6)
    }
}

private struct Note: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// «Задано → факт»: дорожка, заливка — факт, тонкая черта — задано.
private struct TargetBar: View {
    let title: String
    let target: Double?
    let actual: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TitleValueLayout {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Group {
                    if let t = target, let a = actual {
                        Text("задано \(Int(t.rounded())) · факт \(Int(a.rounded())) %")
                    } else {
                        Text(verbatim: "—")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    if let a = actual {
                        Capsule().fill(Color.accentColor.opacity(0.6))
                            .frame(width: max(6, g.size.width * min(max(a, 0), 100) / 100))
                    }
                    if let t = target {
                        Rectangle().fill(Color.primary.opacity(0.7))
                            .frame(width: 2, height: 12)
                            .offset(x: g.size.width * min(max(t, 0), 100) / 100 - 1)
                    }
                }
            }
            .frame(height: 8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Поправка цилиндра: от нуля посередине влево (минус) или вправо (плюс).
private struct CylinderBar: View {
    let number: Int
    let value: Double
    let limit: Double
    /// Ширины колонок растут вместе с размером текста iPhone (12.12.2026: при крупном тексте «+0,33» не влезало в 48 pt
    /// и разрывалось на две строки). Одинаковые во всех строках — числа стоят ровно друг под другом.
    @ScaledMetric(relativeTo: .subheadline) private var numberWidth: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var valueWidth: CGFloat = 48

    var body: some View {
        HStack(spacing: 8) {
            Text("\(number)").font(.subheadline.weight(.semibold)).monospacedDigit()
                .lineLimit(1).fixedSize().frame(width: numberWidth)
            GeometryReader { g in
                let half = g.size.width / 2
                let w = min(abs(value) / limit, 1) * half
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    Capsule().fill(Color.accentColor.opacity(0.6))
                        .frame(width: max(4, w))
                        .offset(x: value >= 0 ? half : half - w)
                    Rectangle().fill(Color.primary.opacity(0.5)).frame(width: 1.5, height: 12).offset(x: half - 0.75)
                }
            }
            .frame(height: 8)
            Text(value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always())))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .frame(width: valueWidth, alignment: .trailing)
        }
    }
}
