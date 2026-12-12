import Charts
import ProbeCore
import SwiftUI
import UIKit

// MARK: - Оформление

/// Тема приложения: как в системе, светлая или тёмная. Хранится в настройках (`appearance`).
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "Как в системе")
        case .light: return String(localized: "Светлая")
        case .dark: return String(localized: "Тёмная")
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - Главный экран: только то, что нужно в дороге

struct ContentView: View {
    @ObservedObject var model: ProbeModel
    @State private var showSettings = false
    @State private var confirmStop = false

    var body: some View {
        NavigationStack {
            // На высоком iPhone всё помещается без прокрутки; на телефоне пониже экран прокручивается,
            // а нижнее меню остаётся на месте (решение владельца 21.11).
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 10) {
                        header
                        DPFDashboard(model: model)
                        ConnectionCard(model: model)
                        mainButton
                        if !model.message.isEmpty {
                            Text(model.message)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        if !model.running && !model.demo { hint }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(Color(.systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSettings) {
                SettingsView(model: model)
            }
            .onAppear {
                // Скриншоты с Mac: `-confirmStop` — сразу панель «Выключить мониторинг?».
                if ProcessInfo.processInfo.arguments.contains("-confirmStop") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { confirmStop = true }
                }
            }
        }
    }

    /// Крупное название, справа — переключатель «Демо» (под шестерёнкой). Включили — экран сам
    /// чередует пассивную и активную регенерацию каждые 3 с; выключили — обычный экран.
    /// При работающем мониторинге переключателя нет.
    static let headerButtonSize: CGFloat = 48
    static let headerButtonGap: CGFloat = 16
    /// Значок почти во всю кнопку, поля минимальные (решение владельца 20.11).
    static let headerIconSize: CGFloat = 32
    /// Тонкий контур — толщина линии как у букв подписи «Демо», не жирный; один цвет у всех кнопок шапки
    /// (решение владельца 20.11). У значков SF толщина линии растёт с размером, поэтому при 32 pt — .thin.
    static let headerIconWeight: Font.Weight = .thin
    static let headerIconColor: Color = .primary

    private var header: some View {
        VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                // Название — «DPF Car Monitor», как в App Store и под иконкой (решение владельца 28.11; до этого «DPF Monitor & Check»). Шрифт меньше прежнего, чтобы поместиться
                // рядом с двумя круглыми кнопками. «Демо» — в нижней кнопке, не в шапке.
                Text(verbatim: "DPF Car Monitor")
                    .font(.system(size: 25, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                // Шестерёнка — в одной строке с названием: освобождает место под показатели.
                // Круглые кнопки шапки — крупнее минимальных 44 pt и с промежутком, чтобы не задеть соседнюю.
                HStack(spacing: Self.headerButtonGap) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: Self.headerIconSize, weight: Self.headerIconWeight))
                            .foregroundStyle(Self.headerIconColor)
                            .frame(width: Self.headerButtonSize, height: Self.headerButtonSize)
                            .background(Circle().fill(Color(.secondarySystemGroupedBackground)))
                    }
                    .accessibilityLabel("Настройки")
                }
                .padding(.leading, 4)
            }
        }
        .task(id: model.demo) {
            while model.demo, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.4)) { model.cycleDemo() }
            }
        }
    }

    /// Нижняя кнопка всегда разделена (решение владельца 20.11): слева четверть — «Демо», справа три четверти —
    /// «Включить мониторинг» (или «Выбрать адаптер») / «Выключить мониторинг». Демо и мониторинг одновременно
    /// не идут: пока мониторинг работает, «Демо» видна, но серая; пока идёт демо, правая часть серая.
    private var mainButton: some View {
        GeometryReader { g in
            HStack(spacing: 8) {
                Button {
                    model.demo ? model.exitDemo() : model.startDemo(.passive)
                } label: {
                    Label("Демо", systemImage: model.demo ? "stop.fill" : "play.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        // Можно нажать — зелёный контур и надпись (серые — только у недоступной, решение владельца 20.11).
                        .foregroundStyle(model.demo ? Color.white : model.running ? Color(.tertiaryLabel) : Color.green)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(model.demo ? Color.green : model.running ? Color(.tertiarySystemFill) : Color(.secondarySystemGroupedBackground)))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(model.demo || model.running ? Color.clear : Color.green, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .disabled(model.running)
                .frame(width: (g.size.width - 8) / 4)
                .accessibilityLabel(model.demo ? Text("Выключить демо-режим") : Text("Включить демо-режим"))
                .accessibilityHint(model.running ? Text("Сначала выключите мониторинг") : Text(verbatim: ""))

                if model.running {
                    // Мониторинг идёт: нежно-розовая кнопка «стоп»; выключение — только после подтверждения.
                    Button(role: .destructive) {
                        confirmStop = true
                    } label: {
                        Label("Выключить мониторинг", systemImage: "stop.fill")
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.red.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .sheet(isPresented: $confirmStop) {
                        ConfirmPanel(title: String(localized: "Выключить мониторинг?"),
                                     message: String(localized: "Оповещения о регенерации приходить не будут, пока вы снова не включите мониторинг."),
                                     actions: [ConfirmAction(title: String(localized: "Выключить")) { model.stop() }],
                                     close: { confirmStop = false })
                    }
                } else {
                    Button {
                        if model.savedAdapterName.isEmpty { showSettings = true } else { model.start() }
                    } label: {
                        Label(model.savedAdapterName.isEmpty ? "Выбрать адаптер" : "Включить мониторинг",
                              systemImage: model.savedAdapterName.isEmpty ? "antenna.radiowaves.left.and.right" : "play.fill")
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(model.demo ? Color.secondary : Color.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(model.demo ? Color(.tertiarySystemFill) : Color.green))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.demo)
                }
            }
        }
        .frame(height: 52)
    }

    private var hint: some View {
        Text(model.running
             ? LocalizedStringKey("Можно свернуть и открыть навигатор. Не смахивайте приложение из списка запущенных.")
             : LocalizedStringKey("После включения мониторинг сам подключается к адаптеру, когда вы заводите машину."))
            .font(.caption)
            .lineLimit(2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
    }
}

// MARK: - Показатели сажевого фильтра

/// Общий вид карточки на главном экране.
struct CardBackground: ViewModifier {
    var tint: Color? = nil
    /// Нежная заливка (плитки температур) — на тон светлее обычной.
    var soft = false
    func body(content: Content) -> some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
                if let tint, soft {
                    // Пастельная ровная заливка: светло-зелёная, светло-синяя, светло-жёлтая, светло-розовая.
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(tint.opacity(0.12))
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(tint.opacity(0.2), lineWidth: 1)
                } else if let tint {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.06)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                }
            }
    }
}

extension View {
    func card(tint: Color? = nil, soft: Bool = false) -> some View { modifier(CardBackground(tint: tint, soft: soft)) }
}

private extension RegenState {
    var color: Color {
        switch self {
        case .active: return .orange
        case .passive: return .yellow
        case .inactive: return .green
        case .unknown: return .gray
        }
    }
    var symbol: String {
        switch self {
        case .active: return "flame.fill"
        case .passive: return "thermometer.medium"
        case .inactive: return "checkmark.circle.fill"
        case .unknown: return "questionmark.circle"
        }
    }
    var explanation: String {
        switch self {
        case .active: return String(localized: "Идёт прожиг. По возможности не глушите двигатель, пока он не закончится.")
        case .passive: return String(localized: "Сажа выгорает сама за счёт горячего выхлопа.")
        case .inactive: return String(localized: "Прожиг не идёт, фильтр понемногу накапливает сажу.")
        case .unknown: return String(localized: "Нет свежих данных от двигателя.")
        }
    }
}

/// Все показатели DPF главного экрана.
private struct DPFDashboard: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        // Машина заглушена или мониторинг выключен (решение владельца 28.11.2026): остаётся только то, что за стоянку
        // не меняется — сажа, заполнение, пробег между регенерациями, последняя регенерация — на момент остановки.
        let live = model.dpfLive
        VStack(spacing: 8) {
            RegenHeroCard(model: model)
            SootCard(model: model)
            // Заполнение и пробег — сразу под сажей: всё про накопление сажи вместе.
            HStack(alignment: .top, spacing: 10) {
                FillRingCard(percent: live ? model.triggerPercent : model.lastTriggerPercent)
                AverageCard(km: live ? model.avgDistanceKm : model.lastAvgDistanceKm,
                            minutes: live ? model.avgIntervalMin : model.lastAvgIntervalMin,
                            sinceKm: model.kmSinceRegenShown,
                            cycle: live && model.regen == .active)
            }
            .fixedSize(horizontal: false, vertical: true)   // обе карточки одной высоты
            ExhaustCard(tempC: live ? model.exhaust?.maxCelsius : nil, deltaKPa: live ? model.dpfPressure?.deltaKPa : nil,
                        idleDeltaKPa: live ? model.idleDeltaKPa : nil, idleLevel: live ? model.idleDeltaLevel : nil,
                        sensorFault: model.dpSensorProblem, zero: model.dpZero,
                        atIdle: live && DPFPressureNorms.isIdle(rpm: model.rpm, speedKmh: model.speedKmh))
            LastRegenCard(model: model)
            FluidTempsRow(oil: model.oilC, coolant: model.coolantC, atf: model.atfC,
                          atfUnverified: model.atfC == nil && model.atfHex != nil)
        }
    }
}

/// Состояние регенерации: крупно, цветом, с пояснением.
private struct RegenHeroCard: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        // Машина заглушена или мониторинг выключен — состояние «сейчас» неизвестно, вместо него — почему.
        let offline = !model.dpfLive
        let state: RegenState = offline ? .unknown : model.regen
        // Компактно, в одну строку: состояние слева, таймер и свежесть данных справа.
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(state.color.opacity(0.2))
                    Image(systemName: state.symbol)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(state.color)
                        .symbolEffect(.pulse, isActive: state == .active)
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Регенерация DPF")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(offline ? model.offlineTitle : model.regenTitle)
                        .font(.system(.title2, design: .rounded).bold())
                        .foregroundStyle(state.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    VStack(alignment: .trailing, spacing: 2) {
                        if state == .active || state == .passive,
                           let start = (state == .active ? model.currentRegen?.start : nil) ?? model.regenPhaseStartedAt {
                            let observed = state == .active ? (model.currentRegen?.startObserved ?? true) : true
                            let mins = Int(ctx.date.timeIntervalSince(start) / 60)
                            Label("идёт \(observed ? "" : "≥ ")\(mins) мин", systemImage: "timer")
                                .font(.system(.headline, design: .rounded))
                                .foregroundStyle(state.color)
                                .monospacedDigit()
                        }
                        if !offline {
                            Text(ageText(now: ctx.date))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
            if state == .unknown, !offline {
                Text(state.explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .card(tint: state.color)
        .animation(.easeInOut(duration: 0.3), value: state)
    }

    private func ageText(now: Date) -> String {
        if model.demo { return String(localized: "Демо-данные") }
        guard let t = model.dpfUpdatedAt else { return String(localized: "Данных ещё нет") }
        let s = Int(now.timeIntervalSince(t))
        if s < 5 { return String(localized: "ответ только что") }
        return s < 60 ? String(localized: "ответ \(s) с назад") : String(localized: "ответ \(s / 60) мин назад")
    }
}

/// Масса сажи: крупное число, изменение и мини-график за поездку (без связи — за последнюю); по нажатию — сажа с регенерации по пробегу.
private struct SootCard: View {
    @ObservedObject var model: ProbeModel
    @State private var showByKm = false
    @State private var cardWidth: CGFloat = 360

    private var live: Bool { model.dpfLive }
    /// Сажа на экране: сейчас — последнее чтение; машина заглушена или мониторинг выключен — на момент остановки.
    private var grams: Double? { live ? model.soot?.grams : model.lastSootGrams }

    /// «последний замер · 18:42» (сегодня) или «· 27.11, 18:42».
    private func stopCaption(_ d: Date) -> String {
        let t = Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
                                                 : d.formatted(.dateTime.day().month(.twoDigits).hour().minute())
        return String(localized: "последний замер · \(t)")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Сажа в фильтре", systemImage: "aqi.medium")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(grams.map { $0.formatted(.number.precision(.fractionLength(2))) } ?? "—")
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if grams != nil {
                        Text("г").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                if !live {
                    if let d = model.lastSootAt, grams != nil {
                        Text(stopCaption(d)).font(.caption).foregroundStyle(.secondary)
                    }
                } else if let trend = model.sootTrend {
                    trendChip(trend)
                } else if model.soot != nil, grams == nil {
                    Text("необычный ответ ЭБУ").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            // График — история, а не «сейчас»: после остановки и без мониторинга остаётся последняя поездка
            // (решение владельца 06.12.2026; с 28.11 он ошибочно скрывался). Нажатие — окошко «Сажа с регенерации» по пробегу.
            if model.sootHistory.count >= 2 {
                Button { showByKm = true } label: {
                    SootSparkline(points: model.sootHistory)
                        .frame(width: 130, height: 54)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Показывает сажу с последней регенерации по пробегу")
            }
        }
        .card()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
        // Окошко — под карточкой, во всю её ширину, белое, как карточки (решение владельца 28.11).
        .popover(isPresented: $showByKm, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            SootCyclePopover(points: model.sootCycle)
                .frame(width: max(cardWidth, 300))
                .presentationCompactAdaptation(.popover)
                .presentationBackground(Color(.secondarySystemGroupedBackground))
        }
        .animation(.easeInOut(duration: 0.3), value: grams)
    }

    private func trendChip(_ trend: (grams: Double, minutes: Double)) -> some View {
        let up = trend.grams > 0.005, down = trend.grams < -0.005
        let sign = up ? "+" : ""
        let value = "\(sign)\(trend.grams.formatted(.number.precision(.fractionLength(2))))"
        return Label("\(value) г за поездку", systemImage: up ? "arrow.up.right" : (down ? "arrow.down.right" : "arrow.right"))
            .font(.caption.weight(.medium))
            .foregroundStyle(down ? .green : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
    }
}

/// Мини-график массы сажи (Swift Charts), без осей — только форма кривой.
private struct SootSparkline: View {
    let points: [ProbeModel.SootPoint]
    static let minSpanGrams = 0.2

    var body: some View {
        let values = points.map(\.grams)
        let lo0 = values.min() ?? 0, hi0 = values.max() ?? 1
        // Шкала не уже 0,2 г (28.11): ЭБУ меняет массу ступеньками по 0,011 г, и при медленном росте после
        // регенерации (0,04 г за 6 мин) автомасштаб раздувал каждую ступеньку на четверть высоты — «лесенка».
        let widen = max(0, Self.minSpanGrams - (hi0 - lo0)) / 2
        let lo = lo0 - widen, hi = hi0 + widen
        let pad = (hi - lo) * 0.1
        Chart(points) { p in
            AreaMark(x: .value("Время", p.date), yStart: .value("", lo - pad), yEnd: .value("Сажа", p.grams))
                .foregroundStyle(LinearGradient(colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.02)],
                                                startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Время", p.date), y: .value("Сажа", p.grams))
                .foregroundStyle(Color.accentColor)
                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: (lo - pad)...(hi + pad))
        .accessibilityLabel("График массы сажи за текущую поездку")
    }
}

/// Окошко у мини-графика (решение владельца 28.11.2026, макет утверждён): сажа с последней регенерации по пробегу —
/// только текущий цикл, точки уже на телефоне, открывается сразу. Сажа — от 0 до 20 г (≈20 г — у этой машины начинается
/// регенерация, наблюдение владельца); пробег — до удвоенного текущего (точка на середине), не больше 800 км.
private struct SootCyclePopover: View {
    let points: [SootByKm.Point]

    /// ≈20 г — у этой машины начинается регенерация (наблюдение владельца, CLAUDE.md).
    static let regenStartGrams = 20.0
    /// Шкала пробега растёт до 800 км (решение владельца 28.11: средний цикл по ЭБУ ≈ 755 км), дальше — по пробегу.
    static let maxScaleKm = 800.0
    static let minScaleKm = 10.0

    private func one(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Сажа с регенерации").font(.headline)
            if let a = points.first, let b = points.last, points.count >= 2 {
                let km = b.km - a.km
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    metric("Пробег", "\(Int(b.km.rounded()))", "км")
                    metric("Набрано", (b.grams - a.grams >= 0 ? "+" : "−") + one(abs(b.grams - a.grams)), "г")
                    metric("Темп", km >= 20 ? one((b.grams - a.grams) / km * 100) : "—", "г/100 км")
                }
                chart(last: b).frame(height: 210).padding(.top, 4)
            } else {
                Text("Точек пока нет: пробег от регенерации читается раз в 30 с при работающем двигателе.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, CardInset.row)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(_ title: LocalizedStringKey, _ value: String, _ unit: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: value).font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                Text(unit).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func chart(last: SootByKm.Point) -> some View {
        let maxG = points.map(\.grams).max() ?? 0
        let yTop = max(Self.regenStartGrams, (maxG + 1).rounded(.up))
        let xTop = last.km > Self.maxScaleKm / 2
            ? max(Self.maxScaleKm, last.km * 1.05)
            : max(Self.minScaleKm, last.km * 2)
        // Длинный цикл — не больше ~400 точек на графике.
        let step = max(1, points.count / 400)
        let shown = points.enumerated().filter { $0.offset % step == 0 || $0.offset == points.count - 1 }.map(\.element)
        return Chart {
            RuleMark(y: .value("Сажа", Self.regenStartGrams))
                .foregroundStyle(Color.orange)
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .annotation(position: .bottom, alignment: .trailing, spacing: 2) {
                    Text("≈20 г — регенерация").font(.caption2).foregroundStyle(.orange)
                }
            ForEach(shown) { p in
                LineMark(x: .value("Пробег", p.km), y: .value("Сажа", p.grams))
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2.6, lineCap: .round))
            }
            PointMark(x: .value("Пробег", last.km), y: .value("Сажа", last.grams))
                .foregroundStyle(Color.accentColor)
                .symbolSize(50)
                .annotation(position: .topTrailing, spacing: 2) {
                    Text(verbatim: String(localized: "\(one(last.grams)) г")).font(.caption.weight(.semibold)).monospacedDigit()
                }
        }
        .chartXScale(domain: 0...xTop)
        .chartYScale(domain: 0...yTop)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { v in
            AxisGridLine(); AxisValueLabel { if let km = v.as(Double.self) { Text("\(Int(km)) км") } }
        } }
        .chartYAxis { AxisMarks(position: .leading, values: .stride(by: 5)) { v in
            AxisGridLine(); AxisValueLabel { if let gr = v.as(Double.self) { Text("\(Int(gr)) г") } }
        } }
    }
}

/// Заполнение до регенерации — кольцо с цветом от зелёного к оранжевому.
private struct FillRingCard: View {
    let percent: Double?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(Color(.tertiarySystemFill), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: min(max((percent ?? 0) / 100, 0), 1))
                    .stroke(AngularGradient(colors: [.green, .yellow, .orange, .orange],
                                            center: .center, startAngle: .degrees(0), endAngle: .degrees(360)),
                            style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(percent.map { "\(Int($0.rounded()))" } ?? "—")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .frame(width: 62, height: 62)
            .animation(.easeInOut(duration: 0.4), value: percent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Заполнение").font(.subheadline).foregroundStyle(.secondary)
                Text("% до регенерации").font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            // Подпись — сверху, на одной высоте с «Между реген.» в соседней карточке (решение владельца 20.11);
            // кольцо остаётся по центру.
            .frame(maxHeight: .infinity, alignment: .top)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .card()
    }
}

/// Средний пробег и время работы двигателя между регенерациями.
private struct AverageCard: View {
    let km: Int?
    let minutes: Int?
    /// Пробег с последней регенерации (счётчик ЭБУ `0434`). Есть — крупно он, средний пробег — подписью
    /// (вариант А, решение владельца 21.11): по двум числам видно, далеко ли до следующей регенерации.
    let sinceKm: Double?
    /// Идёт активная регенерация: число — пробег закончившегося цикла и не растёт, подпись «Пробег цикла»
    /// (решение владельца 27.11). После конца прожига — снова «Между реген.» и отсчёт от нуля.
    var cycle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(cycle ? LocalizedStringKey("Пробег цикла") : LocalizedStringKey("Между реген."), systemImage: "road.lanes")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                let big = sinceKm.map { Int($0.rounded()) }
                Text(big.map { $0.formatted() } ?? "—")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if big != nil { Text("км").font(.title3.weight(.semibold)).foregroundStyle(.secondary) }
            }
            if let caption {
                caption
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .card()
    }

    /// «в среднем **620 км** · 13 ч 57 мин» — средний пробег жирным (решение владельца 21.11).
    private var caption: Text? {
        guard let km else { return nil }
        let avg = Text("в среднем") + Text(verbatim: " ") + Text("\(km) км").fontWeight(.semibold).foregroundStyle(.primary)
        guard let m = minutes else { return avg }
        let h = m / 60, mm = m % 60
        return avg + Text(verbatim: " · ") + (mm == 0 ? Text("\(h) ч") : Text("\(h) ч \(mm) мин"))
    }
}

/// Температура выхлопа и перепад давления на фильтре — крупно, температура подсвечена по уровню.
private struct ExhaustCard: View {
    let tempC: Double?
    let deltaKPa: Double?
    let idleDeltaKPa: Double?
    let idleLevel: DPFPressureNorms.Level?
    /// Несколько неправдоподобных значений подряд — датчик или ответ неисправен.
    let sensorFault: Bool
    /// Нуль датчика (замер после остановки и напряжение при включённом зажигании, методика JLR).
    let zero: DPFZero.State
    /// Холостой ход (машина стоит, 450–1000 об/мин): только тогда перепад оценивается.
    let atIdle: Bool
    @State private var showTempNorms = false
    @State private var showDeltaNorms = false

    /// > 500 °C — активный прожиг, > 250 °C — пассивная регенерация (порог JLR).
    private var tempColor: Color {
        guard let t = tempC else { return .primary }
        return t > 500 ? .orange : (t > 250 ? .yellow : .primary)
    }

    var body: some View {
        // Заголовки обеих половин — на одной высоте (решение владельца 20.11).
        HStack(alignment: .top, spacing: 0) {
            Button { showTempNorms = true } label: {
                metric(title: "Температура выхлопа", icon: "thermometer.high",
                       value: tempC.map { "\(Int($0.rounded()))" } ?? "—", unit: "°C", color: tempColor)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showTempNorms) {
                TempNormsView(tempC: tempC).presentationCompactAdaptation(.popover)
            }
            Divider().padding(.vertical, 4).padding(.horizontal, 10)
            Button { showDeltaNorms = true } label: {
                // В движении перепад растёт с оборотами — показываем серым, без оценки.
                metric(title: "Перепад", icon: "arrow.up.and.down",
                       // Крупно — с поправкой на нуль датчика (методика JLR), как и «на ХХ»; в журнал пишется сырое значение.
                       value: sensorFault ? "—" : deltaKPa.map { DPFZero.corrected($0, state: zero).formatted(.number.precision(.fractionLength(1))) } ?? "—", unit: "кПа",
                       color: inMotion ? .secondary : .primary, footnote: deltaFootnote)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showDeltaNorms) {
                DeltaNormsView(currentKPa: deltaKPa, idleKPa: idleDeltaKPa, idleLevel: idleLevel, zero: zero)
                    .presentationCompactAdaptation(.popover)
            }
        }
        .fixedSize(horizontal: false, vertical: true)   // вертикальный разделитель не растягивает карточку
        .card()
    }

    private var inMotion: Bool { !atIdle && deltaKPa != nil && !sensorFault }

    /// Одна строка под перепадом (решение владельца 26.11): нуль датчика и напряжение при включённом зажигании
    /// (методика JLR). Серая — в допуске, красная — вне допуска или сбой датчика; подробности — по нажатию.
    @ViewBuilder
    private var deltaFootnote: some View {
        let parts = [zero.offsetKPa.map { String(localized: "\($0.formatted(.number.precision(.fractionLength(1)))) кПа") },
                     zero.volts.map { String(localized: "\($0.formatted(.number.precision(.fractionLength(2)))) В") }].compactMap { $0 }
        let bad = zero.outOfSpec || sensorFault
        if !parts.isEmpty || sensorFault {
            Text(verbatim: parts.isEmpty ? String(localized: "сбой датчика") : parts.joined(separator: " · "))
                .font(.caption.weight(bad ? .semibold : .regular))
                .foregroundStyle(bad ? Color.red : Color.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func metric<F: View>(title: LocalizedStringKey, icon: String, value: String, unit: LocalizedStringKey, color: Color,
                                 footnote: F = EmptyView()) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Label(title, systemImage: icon)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Image(systemName: "info.circle").foregroundStyle(.tint).imageScale(.small)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if value != "—" { Text(unit).font(.headline).foregroundStyle(.secondary) }
            }
            footnote
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Температуры масла, ОЖ и АКПП

private extension FluidNorms.Kind {
    var title: String {
        switch self {
        case .oil: return String(localized: "Масло")
        case .coolant: return String(localized: "ОЖ")
        case .transmission: return String(localized: "АКПП")
        }
    }
    var fullTitle: String {
        switch self {
        case .oil: return String(localized: "Температура масла двигателя")
        case .coolant: return String(localized: "Температура охлаждающей жидкости")
        case .transmission: return String(localized: "Температура масла АКПП (ZF 8HP)")
        }
    }
    var icon: String {
        switch self {
        case .oil: return "drop.fill"
        case .coolant: return "thermometer.variable.and.figure"
        case .transmission: return "gearshape.2"
        }
    }
    var coldWord: String { self == .transmission ? String(localized: "холодная") : String(localized: "прогрев") }
    var source: String {
        switch self {
        case .oil:
            return String(localized: "Тот же V6 3.0 дизель у Peugeot 607 / Citroën C6: в езде 100–110 °C, красная зона штатного указателя — со 140 °C. У вас на трассе 150+ км/ч — 109–110 °C.")
        case .coolant:
            return String(localized: "Термостат начинает открываться около 82 °C и полностью открыт около 96 °C (руководство L494). Шкала TDV6: норма 75–115, «горячо» — от 120 °C.")
        case .transmission:
            return String(localized: "Рабочая температура ZF 8HP — около 80–100 °C. Выше масло стареет быстрее: буксировка, пробки в жару, очень быстрая езда.")
        }
    }
    func note(_ level: FluidNorms.Level) -> String {
        switch (self, level) {
        case (_, .cold): return self == .transmission ? String(localized: "Коробка ещё не прогрелась.")
                                                       : String(localized: "Не нагружать двигатель, пока не прогреется.")
        case (_, .normal): return String(localized: "Рабочая температура.")
        case (.transmission, .attention): return String(localized: "Масло коробки стареет быстрее. Снизить нагрузку.")
        case (_, .attention): return String(localized: "Высокая нагрузка. Снизить скорость или нагрузку, следить.")
        case (.transmission, .overheat): return String(localized: "Перегрев коробки. Снизить нагрузку, при возможности остановиться.")
        case (_, .overheat): return String(localized: "Перегрев. Снизить нагрузку, при росте — остановиться и заглушить.")
        }
    }
}

private extension FluidNorms.Level {
    var color: Color {
        switch self {
        case .cold: return .blue
        case .normal: return .green
        case .attention: return .yellow
        case .overheat: return .red
        }
    }
    /// Цвет подписи на заливке — темнее, чтобы читалась.
    var textColor: Color {
        switch self {
        case .cold: return .blue
        case .normal: return Color(red: 0.1, green: 0.5, blue: 0.2)
        case .attention: return .orange
        case .overheat: return .red
        }
    }
    func word(_ kind: FluidNorms.Kind) -> String {
        switch self {
        case .cold: return kind.coldWord
        case .normal: return String(localized: "норма")
        case .attention: return String(localized: "внимание")
        case .overheat: return String(localized: "перегрев")
        }
    }
}

/// Три отдельные плитки в одну строку: масло, ОЖ, АКПП. По нажатию — нормы.
private struct FluidTempsRow: View {
    let oil: Double?
    let coolant: Double?
    let atf: Double?
    /// Коробка ответила, но формат ответа ещё не сверен с Car Scanner.
    let atfUnverified: Bool

    var body: some View {
        HStack(spacing: 10) {
            FluidTile(kind: .oil, value: oil)
            FluidTile(kind: .coolant, value: coolant)
            FluidTile(kind: .transmission, value: atf,
                      unverified: atfUnverified || (atf != nil && !FluidTemps.transmissionFormulaVerified))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FluidTile: View {
    let kind: FluidNorms.Kind
    let value: Double?
    var unverified = false
    @State private var showNorms = false

    var body: some View {
        // Непроверенная формула (АКПП до сверки) — цифра без цвета и без «нормы».
        let level = unverified ? nil : value.flatMap { FluidNorms.level(kind, $0) }
        Button { showNorms = true } label: {
            VStack(alignment: .center, spacing: 3) {
                HStack(spacing: 3) {
                    Label(kind.title, systemImage: kind.icon)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "info.circle").foregroundStyle(.tint).imageScale(.small)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(value.map { "\(Int($0.rounded()))" } ?? "—")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(level == .overheat ? .red : .primary)
                        .contentTransition(.numericText())
                    if value != nil { Text("°C").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                if let level {
                    Text(level.word(kind))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(level.textColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else if unverified {
                    Text("формула сверяется").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Заливка по диапазону: голубая — прогрев, зелёная — норма, жёлтая — внимание, красная — перегрев.
            .card(tint: level?.color, soft: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText(level))
        .popover(isPresented: $showNorms) {
            FluidNormsView(kind: kind, value: value, unverified: unverified)
                .presentationCompactAdaptation(.popover)
        }
    }

    private func accessibilityText(_ level: FluidNorms.Level?) -> String {
        let v = value.map { String(localized: "\(Int($0.rounded())) градусов") } ?? String(localized: "нет данных")
        return "\(kind.fullTitle): \(v)" + (level.map { ", " + $0.word(kind) } ?? "")
    }
}

private struct FluidNormsView: View {
    let kind: FluidNorms.Kind
    let value: Double?
    let unverified: Bool

    var body: some View {
        let b = FluidNorms.bands(kind)
        let level = unverified ? nil : value.flatMap { FluidNorms.level(kind, $0) }
        let n: (Double) -> String = { "\(Int($0))" }
        VStack(alignment: .leading, spacing: 12) {
            Text(kind.fullTitle).font(.headline)
            if let value {
                Text("Сейчас: **\(Int(value.rounded())) °C**").font(.subheadline)
            }
            if unverified {
                Text("Формула температуры коробки ещё сверяется с Car Scanner — оценка появится после сверки.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            NormRow(color: FluidNorms.Level.cold.color, title: kind.coldWord.capitalized, range: String(localized: "ниже \(n(b.warmFrom)) °C"),
                    note: kind.note(.cold), current: level == .cold)
            NormRow(color: .green, title: String(localized: "Норма"), range: "\(n(b.warmFrom))–\(n(b.normalTo)) °C",
                    note: kind.note(.normal), current: level == .normal)
            NormRow(color: .yellow, title: String(localized: "Внимание"), range: "\(n(b.normalTo))–\(n(b.attentionTo)) °C",
                    note: kind.note(.attention), current: level == .attention)
            NormRow(color: .red, title: String(localized: "Перегрев"), range: String(localized: "выше \(n(b.attentionTo)) °C"),
                    note: kind.note(.overheat), current: level == .overheat)
            Divider()
            Text(kind.source).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Ориентиры по открытым источникам; заводских порогов JLR для показа нет.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 330)
    }
}

// MARK: - Нормативы (по нажатию на показатель)

/// Строка норматива: цветная метка, диапазон, пояснение; текущий уровень выделен.
private struct NormRow: View {
    let color: Color
    let title: String
    let range: String
    let note: String
    var current = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).fontWeight(.semibold)
                    Text(range).monospacedDigit().foregroundStyle(.secondary)
                    if current {
                        Text("сейчас").font(.caption.weight(.semibold)).foregroundStyle(color)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(color.opacity(0.18)))
                    }
                }
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DeltaNormsView: View {
    let currentKPa: Double?
    let idleKPa: Double?
    let idleLevel: DPFPressureNorms.Level?
    let zero: DPFZero.State

    private func f(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }

    /// «У вас: нуль 0,3 кПа · 0,52 В» — замер приложения после последней остановки двигателя.
    private var zeroLine: String {
        var parts: [String] = []
        if let z = zero.offsetKPa { parts.append(String(localized: "нуль \(f(z)) кПа")) }
        if let v = zero.volts { parts.append(String(localized: "\(v.formatted(.number.precision(.fractionLength(2)))) В")) }
        return String(localized: "У вас после остановки: \(parts.joined(separator: " · "))")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Перепад давления на фильтре").font(.headline)
            Text("Нормы на холостых: прогретый двигатель, машина стоит, с поправкой на нуль датчика.")
                .font(.subheadline).foregroundStyle(.secondary)
            NormRow(color: .green, title: String(localized: "Норма"), range: String(localized: "до 1,0 кПа"),
                    note: String(localized: "Чистый или почти чистый фильтр."), current: idleLevel == .normal)
            NormRow(color: .yellow, title: String(localized: "Повышен"), range: String(localized: "1,0–3,0 кПа"),
                    note: String(localized: "Фильтр набирает сажу. Перед регенерацией — нормально."), current: idleLevel == .elevated)
            NormRow(color: .red, title: String(localized: "Высокий"), range: String(localized: "выше 3,0 кПа"),
                    note: String(localized: "Стоит обратить внимание: фильтр сильно забит или неисправен датчик."), current: idleLevel == .high)
            Divider()
            // Порядок проверки по руководству JLR 309-00 (решение владельца 25.11.2026: вместо пояснения).
            VStack(alignment: .leading, spacing: 6) {
                Text("Как JLR проверяет датчик (руководство 309-00)").font(.subheadline.weight(.semibold))
                Text("1. Двигатель прогрет до рабочей температуры ездой, а не на холостых.")
                Text("2. Зажигание включено, двигатель заглушён: нуль датчика — не больше 5,5 кПа, напряжение — ниже 0,8 В. Блок двигателя сам проверяет это после каждой поездки.")
                if zero.offsetKPa != nil || zero.volts != nil {
                    Text(verbatim: zeroLine).foregroundStyle(zero.outOfSpec ? Color.red : Color.secondary)
                }
                Text("3. Холостые: записать перепад.")
                if let idleKPa {
                    Text("У вас: \(f(idleKPa)) кПа").foregroundStyle(.secondary)
                }
                Text("4. 4000 об/мин на месте (или максимально возможные): перепад меньше 10 кПа (100 мбар) при саже меньше 32,5 г — фильтр годен.")
            }
            .font(.caption)
        }
        .padding(16)
        .frame(width: 330)
    }
}

private struct TempNormsView: View {
    let tempC: Double?

    var body: some View {
        let t = tempC ?? 0
        VStack(alignment: .leading, spacing: 12) {
            Text("Температура выхлопа").font(.headline)
            Text("Самая высокая из датчиков выхлопа (руководство JLR):").font(.subheadline).foregroundStyle(.secondary)
            NormRow(color: .gray, title: String(localized: "Без регенерации"), range: String(localized: "ниже 250 °C"),
                    note: String(localized: "Сажа не выгорает: холостой ход, город, короткие поездки."),
                    current: tempC != nil && t <= 250)
            NormRow(color: .yellow, title: String(localized: "Пассивная"), range: String(localized: "выше 250 °C"),
                    note: String(localized: "Сажа понемногу выгорает сама — на трассе, под нагрузкой."),
                    current: tempC != nil && t > 250 && t <= 500)
            NormRow(color: .orange, title: String(localized: "Активная"), range: String(localized: "около 600 °C"),
                    note: String(localized: "Двигатель сам поднимает температуру и выжигает сажу. Не глушите, пока не закончится."),
                    current: t > 500)
            Divider()
            Text("Какой из датчиков стоит перед фильтром, руководство не уточняет — показывается самый горячий.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 330)
    }
}

/// Последняя завершённая регенерация; по нажатию — вся история.
private struct LastRegenCard: View {
    @ObservedObject var model: ProbeModel
    @State private var showHistory = false

    var body: some View {
        Button { showHistory = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if let km = model.kmSinceRegenShown {
                            // Пробег после регенерации — жирным, как значения во второй строке.
                            Text("Последняя регенерация") + Text(verbatim: " · ")
                                + Text("\(Int(km.rounded())) км назад").fontWeight(.semibold).foregroundStyle(.primary)
                        } else {
                            Text("Последняя регенерация")
                        }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    if let r = model.regenHistory.first {
                        Text(RegenFormat.short(r)).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    } else {
                        Text("пока не было").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .card()
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showHistory) { RegenHistoryView(records: model.regenHistory) }
    }
}

enum RegenFormat {
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = now.timeIntervalSince(d)
        if s < 3_600 { return String(localized: "\(max(1, Int(s / 60))) мин назад") }
        if s < 86_400 { return String(localized: "\(Int(s / 3_600)) ч назад") }
        let days = Int(s / 86_400)
        return days == 1 ? String(localized: "вчера") : String(localized: "\(days) дн. назад")
    }

    static func grams(_ g: Double) -> String { g.formatted(.number.precision(.fractionLength(1))) }

    /// «2 дн. назад · 14 мин · 20,1 → 3,4 г · 612 °C»
    static func short(_ r: RegenRecord) -> String {
        var parts = [ago(r.end ?? r.start)]
        if let d = r.durationMin { parts.append(String(localized: "\(r.startObserved && r.endObserved ? "" : "≈")\(Int(d.rounded())) мин")) }
        if let a = r.sootStart, let b = r.sootEnd { parts.append(String(localized: "\(grams(a)) → \(grams(b)) г")) }
        if let m = r.maxTempC { parts.append("\(Int(m.rounded())) °C") }
        return parts.joined(separator: " · ")
    }
}

/// Вся история регенераций.
/// «Последняя регенерация» → регенерации за 30 дней; внизу — ссылка на журнал всех регенераций.
private struct RegenHistoryView: View {
    let records: [RegenRecord]
    @Environment(\.dismiss) private var dismiss

    private var recent: [RegenRecord] {
        let from = Date().addingTimeInterval(-30 * 86_400)
        return records.filter { $0.start >= from }
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        if recent.isEmpty {
                            Text(records.isEmpty
                                 ? LocalizedStringKey("Регенераций пока не было. Записываются те, что прошли при включённом мониторинге.")
                                 : LocalizedStringKey("За последние 30 дней регенераций не было."))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(recent) { RegenRow(r: $0) }
                    } header: {
                        if !recent.isEmpty { Text("За 30 дней: \(recent.count)") }
                    }
                    Section {
                        NavigationLink {
                            RegenJournalView(records: records)
                        } label: {
                            Label("Журнал всех регенераций (\(records.count))", systemImage: "list.bullet.rectangle")
                        }
                    } footer: {
                        Text("В журнале — все регенерации, записанные приложением.")
                    }
                }
                .listRowInsets(CardInset.rowInsets)
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
            }
            .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
            .navigationTitle("Регенерации за 30 дней")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}

/// Все записанные регенерации, по месяцам.
private struct RegenJournalView: View {
    let records: [RegenRecord]

    var body: some View {
        let byMonth = Dictionary(grouping: records) { r in
            Calendar.current.dateInterval(of: .month, for: r.start)?.start ?? r.start
        }
        List {
            Group {
                if records.isEmpty {
                    Text("Регенераций пока не было.").foregroundStyle(.secondary)
                }
                ForEach(byMonth.keys.sorted(by: >), id: \.self) { month in
                    let items = byMonth[month] ?? []
                    Section("\(month.formatted(.dateTime.month(.wide).year())) · \(items.count)") {
                        ForEach(items) { RegenRow(r: $0) }
                    }
                }
            }
            .listRowInsets(CardInset.rowInsets)
            .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        }
        .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
        .navigationTitle("Журнал регенераций")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Одна регенерация: дата, длительность, сажа до/после, температура, пробег, перепад на холостых.
private struct RegenRow: View {
    let r: RegenRecord

    var body: some View {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(r.start.formatted(date: .abbreviated, time: .shortened))
                            .font(.headline)
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                            if let km = r.kmFromPrevious {
                                GridRow {
                                    Text("Пробег от предыдущей").foregroundStyle(.secondary)
                                    Text("\(Int(km.rounded())) км").fontWeight(.semibold).monospacedDigit()
                                }
                            }
                            // «Пробег после регенерации» здесь не показываем (решение владельца 06.12.2026): он есть на главном
                            // экране, а в журнале у последней регенерации путал с «Пробегом от предыдущей».
                            if let odo = r.odometerKm {
                                row(String(localized: "Одометр"), String(localized: "\(odo.formatted()) км"))
                            }
                            row(String(localized: "Длительность"), r.durationMin.map { String(localized: "\(r.startObserved && r.endObserved ? "" : "≈ ")\(Int($0.rounded())) мин") })
                            row(String(localized: "Сажа"), { () -> String? in
                                guard let a = r.sootStart, let b = r.sootEnd else { return nil }
                                return String(localized: "\(RegenFormat.grams(a)) → \(RegenFormat.grams(b)) г (−\(RegenFormat.grams(a - b)))")
                            }())
                            row(String(localized: "Макс. температура"), r.maxTempC.map { "\(Int($0.rounded())) °C" })
                            row(String(localized: "Пробег за прожиг"), r.distanceKm >= 0.1 ? String(localized: "\(r.distanceKm.formatted(.number.precision(.fractionLength(1)))) км") : nil)
                            row(String(localized: "Перепад на ХХ"), { () -> String? in
                                let f = { (v: Double) in v.formatted(.number.precision(.fractionLength(1))) }
                                switch (r.idleDeltaBeforeKPa, r.idleDeltaAfterKPa) {
                                case let (b?, a?): return String(localized: "\(f(b)) → \(f(a)) кПа")
                                case let (b?, nil): return String(localized: "\(f(b)) → ещё не замерен")
                                case let (nil, a?): return String(localized: "после: \(f(a)) кПа")
                                default: return nil
                                }
                            }())
                        }
                        .font(.subheadline)
                        if r.ecuCounted == false {
                            Text("Прервана: ЭБУ не засчитал — счётчик пробега после регенерации не сбросился.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if !r.startObserved || !r.endObserved {
                            Text(!r.startObserved ? LocalizedStringKey("Начало не наблюдали — подключились во время прожига.")
                                                  : LocalizedStringKey("Конец пришёлся на обрыв связи — время приблизительное."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
    }

    @ViewBuilder
    private func row(_ title: String, _ value: String?) -> some View {
        if let value {
            GridRow {
                Text(title).foregroundStyle(.secondary)
                Text(value).monospacedDigit()
            }
        }
    }
}

// MARK: - Карточка связи

private struct ConnectionCard: View {
    @ObservedObject var model: ProbeModel
    /// Подробности (напряжение бортсети, обороты) — по нажатию на карточку; при открытии приложения закрыто.
    @State private var expanded = false
    @State private var showVoltNorms = false

    private var title: String {
        if model.demo { return String(localized: "Демо-режим (без адаптера)") }
        guard model.running else { return String(localized: "Мониторинг выключен") }
        if model.waitingForOtherApp { return String(localized: "Car Scanner ещё подключён — жду") }
        if model.releasedUntil != nil { return String(localized: "Адаптер отпущен для Car Scanner") }
        if model.parked { return String(localized: "Машина заглушена — жду запуска") }
        switch model.linkState {
        case .off: return String(localized: "Bluetooth выключен")
        case .unauthorized: return String(localized: "Нет доступа к Bluetooth")
        case .ready: return String(localized: "Связь с адаптером есть")
        case .connecting, .disconnected, .idle: return String(localized: "Жду адаптер…")
        case .discovering: return String(localized: "Подключаюсь…")
        case .scanning: return String(localized: "Поиск адаптера…")
        }
    }

    private var color: Color {
        guard model.running else { return .gray }
        if model.releasedUntil != nil { return .blue }
        if model.parked { return .gray }
        switch model.linkState {
        case .ready: return .green
        case .off, .unauthorized: return .red
        default: return .orange
        }
    }

    /// Живые данные от машины (или демо): только тогда показываем напряжение и обороты.
    private var live: Bool { model.demo || (model.running && model.linkState == .ready) }
    private var engineRunning: Bool { VoltageNorms.isEngineRunning(rpm: model.rpm) }

    private func volts(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(color).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body).lineLimit(1).minimumScaleFactor(0.7)
                    subtitle.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                // Закрыто, а напряжение вне нормы — только молния: жёлтая (низкое / высокое) или красная
                // (нет заряда / перезаряд). Цифра и объяснение — при раскрытии.
                if !expanded, live, let v = model.boardV, let level = model.boardVLevel, level != .normal {
                    let critical = level == .lowCritical || level == .highCritical
                    Image(systemName: "bolt.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(critical ? Color.red : Color.yellow)
                        .accessibilityLabel(String(localized: "Напряжение бортсети") + " "
                                            + "\(volts(v)) " + String(localized: "В") + ", " + level.word(engineRunning: engineRunning))
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                if model.running && !model.demo {
                    if model.releasedUntil != nil {
                        Button("Вернуть") { model.reclaimAdapter() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                    } else {
                        Button { model.releaseForCarScanner() } label: {
                            Label("Car Scanner", systemImage: "arrow.left.arrow.right")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()   // кнопка всегда в одну строку; сжимается заголовок, а не она
                        .accessibilityLabel("Отпустить адаптер для Car Scanner на \(model.releaseMinutes) минут")
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(expanded ? "Скрыть напряжение и обороты" : "Показать напряжение и обороты")

            if expanded { details.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

    /// Раскрытая часть: напряжение бортсети (с оценкой и нормами по ⓘ) и обороты двигателя.
    private var details: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            Divider().gridCellUnsizedAxes(.horizontal)
            GridRow {
                Label("Бортсеть", systemImage: "bolt.fill").foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if live, let v = model.boardV {
                        Text("\(volts(v)) В").fontWeight(.semibold).monospacedDigit()
                        if let level = model.boardVLevel {
                            Text(level.word(engineRunning: engineRunning))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(level.textColor)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(level.color.opacity(0.18)))
                        }
                    } else {
                        Text(verbatim: "—").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button { showVoltNorms = true } label: {
                        Image(systemName: "info.circle").foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Нормы напряжения")
                    .popover(isPresented: $showVoltNorms) {
                        VoltageNormsView(volts: live ? model.boardV : nil, level: live ? model.boardVLevel : nil,
                                         engineRunning: engineRunning)
                            .presentationCompactAdaptation(.popover)
                    }
                }
            }
            GridRow {
                Label("Обороты", systemImage: "gauge.with.dots.needle.33percent").foregroundStyle(.secondary)
                if live, let r = model.rpm {
                    Text("\(Int(r.rounded())) об/мин").fontWeight(.semibold).monospacedDigit()
                } else {
                    Text(verbatim: "—").foregroundStyle(.secondary)
                }
            }
        }
        .font(.subheadline)
    }

    /// Вторая строка: при паузе — обратный отсчёт, иначе имя адаптера.
    @ViewBuilder
    private var subtitle: some View {
        if let until = model.releasedUntil, !model.waitingForOtherApp {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let s = max(0, Int(until.timeIntervalSince(ctx.date)))
                Text("вернусь через \(s / 60):\(String(format: "%02d", s % 60))").monospacedDigit()
            }
        } else if model.waitingForOtherApp {
            Text("подключусь, когда Car Scanner закроют")
        } else {
            Text(model.savedAdapterName)
        }
    }
}

// MARK: - Напряжение бортсети

private extension VoltageNorms.Level {
    var color: Color {
        switch self {
        case .lowCritical, .highCritical: return .red
        case .lowAttention, .highAttention: return .yellow
        case .normal: return .green
        }
    }
    var textColor: Color {
        switch self {
        case .lowCritical, .highCritical: return .red
        case .lowAttention, .highAttention: return .orange
        case .normal: return Color(red: 0.1, green: 0.5, blue: 0.2)
        }
    }
    func word(engineRunning: Bool) -> String {
        switch self {
        case .lowCritical: return engineRunning ? String(localized: "нет заряда") : String(localized: "разряжен")
        case .lowAttention: return String(localized: "низкое")
        case .normal: return String(localized: "норма")
        case .highAttention: return String(localized: "высокое")
        case .highCritical: return String(localized: "перезаряд")
        }
    }
}

/// Нормы напряжения бортсети по руководству JLR L494 (по ⓘ в раскрытой карточке связи).
private struct VoltageNormsView: View {
    let volts: Double?
    let level: VoltageNorms.Level?
    let engineRunning: Bool

    private func f(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }

    var body: some View {
        let b = VoltageNorms.bands(engineRunning: engineRunning)
        VStack(alignment: .leading, spacing: 12) {
            Text("Напряжение бортсети").font(.headline)
            if let volts {
                Text("Сейчас: **\(f(volts)) В** — \(engineRunning ? String(localized: "двигатель работает") : String(localized: "двигатель заглушен"))")
                    .font(.subheadline)
            }
            Text(engineRunning ? LocalizedStringKey("При работающем двигателе (генератор):") : LocalizedStringKey("При заглушенном двигателе (аккумулятор):"))
                .font(.subheadline).foregroundStyle(.secondary)
            NormRow(color: .red, title: engineRunning ? String(localized: "Нет заряда") : String(localized: "Разряжен"),
                    range: String(localized: "ниже \(f(b.criticalBelow)) В"),
                    note: engineRunning ? String(localized: "Генератор не заряжает: проверить ремень, генератор, предохранители.")
                                        : String(localized: "Аккумулятор сильно разряжен — машина может не завестись."),
                    current: level == .lowCritical)
            NormRow(color: .yellow, title: String(localized: "Низкое"), range: "\(f(b.criticalBelow))–\(f(b.attentionBelow)) В",
                    note: engineRunning ? String(localized: "Ненадолго бывает при «умной» зарядке; если держится — проверить аккумулятор и генератор.")
                                        : String(localized: "Аккумулятор разряжен примерно наполовину."),
                    current: level == .lowAttention)
            NormRow(color: .green, title: String(localized: "Норма"), range: "\(f(b.attentionBelow))–\(f(b.attentionAbove)) В",
                    note: engineRunning ? String(localized: "«Умная» зарядка JLR сама меняет напряжение генератора в этих пределах.")
                                        : String(localized: "12,6 В и выше — аккумулятор заряжен."),
                    current: level == .normal)
            NormRow(color: .yellow, title: String(localized: "Высокое"), range: "\(f(b.attentionAbove))–\(f(b.criticalAbove)) В",
                    note: String(localized: "Выше обычного — если держится, проверить генератор."),
                    current: level == .highAttention)
            NormRow(color: .red, title: String(localized: "Перезаряд"), range: String(localized: "выше \(f(b.criticalAbove)) В"),
                    note: String(localized: "Неисправен регулятор генератора — аккумулятор и электроника под угрозой."),
                    current: level == .highCritical)
            Divider()
            Text("Руководство JLR L494: генератор держит 12,6–15 В в зависимости от заряда аккумулятора, температуры и нагрузки; при сбое датчика аккумулятора — постоянные 14 В и лампа зарядки. Меряет сам адаптер на разъёме OBD — к блокам машины ничего не отправляется.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 330)
    }
}

// MARK: - Настройки: адаптер и оповещение

struct SettingsView: View {
    @ObservedObject var model: ProbeModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance: AppAppearance = .system

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    adapterSection
                    alertSection
                    Section {
                        Picker("Отпускать адаптер на", selection: $model.releaseMinutes) {
                            ForEach(ProbeModel.releaseChoices, id: \.self) { Text("\($0) мин").tag($0) }
                        }
                    } header: {
                        Text("Пауза для Car Scanner")
                    } footer: {
                        Text("Кнопка «Car Scanner» на главном экране отключает DPF Car Monitor от адаптера на это время, чтобы подключился Car Scanner. Когда время выйдет, придёт уведомление — нажмите его или откройте приложение, и мониторинг вернётся (если Car Scanner ещё держит адаптер — после того, как его закроют). Вернуть раньше — кнопка «Вернуть».")
                    }
                    Section {
                        Toggle("Вкладка «Состояние»", isOn: $model.stateTabEnabled)
                    } header: {
                        Text("Вкладки")
                    } footer: {
                        Text("Масло, турбина, EGR, форсунки, коробка, подвеска. Выключено — вкладки нет, показатели читаются реже (раз в 5 минут) и пишутся в журнал. История сохраняется.")
                    }
                    CarMarketSection(model: model)
                    LastServiceSection(model: model)
                    OilIntervalSection(model: model)
                    Section {
                        LabeledContent("Язык", value: languageName)
                        Button("Сменить язык в настройках iPhone") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    } header: {
                        Text("Язык")
                    } footer: {
                        Text("Приложение показывается на языке iPhone (русский или английский, для остальных языков — английский). Выбрать язык только для этого приложения: Настройки → Приложения → DPF Car Monitor → Язык.")
                    }
                    Section("Оформление") {
                        Picker("Тема", selection: $appearance) {
                            ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    Section {
                        NavigationLink("Служебное") { DiagnosticsView(model: model) }
                    } footer: {
                        Text("Технические подробности для проверки работы. В обычной поездке не нужны.")
                    }
                }
                .listRowInsets(CardInset.rowInsets)
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
            }
            .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }

    /// Название языка интерфейса на нём самом: «русский», «English».
    private var languageName: String {
        let code = AppLanguage.code
        return Locale(identifier: code).localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    private var adapterSection: some View {
        Section {
            if model.knownAdapters.isEmpty {
                LabeledContent("Адаптер", value: String(localized: "не выбран"))
            }
            // Запомненные адаптеры: переключение одним нажатием, без поиска.
            ForEach(model.knownAdapters) { k in
                Button {
                    model.choose(k)
                } label: {
                    HStack {
                        Text(k.name).foregroundStyle(.primary)
                        Spacer()
                        if k.id == model.currentAdapterID {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
                .disabled(model.running)
                .swipeActions {
                    if k.id != model.currentAdapterID && !model.running {
                        Button("Забыть", role: .destructive) { model.forget(k) }
                    }
                }
            }
            Button(model.linkState == .scanning ? LocalizedStringKey("Идёт поиск…") : LocalizedStringKey("Найти адаптер")) { model.scan() }
                .disabled(model.running || model.linkState == .scanning)
            // Найденные поиском, которых ещё нет в списке.
            ForEach(model.candidates.filter { c in !model.knownAdapters.contains { $0.id == c.id } }) { c in
                Button {
                    model.choose(c)
                } label: {
                    Text(c.name).fontWeight(c.looksLikeOBD ? .semibold : .regular)
                }
                .disabled(model.running)
            }
        } header: {
            Text("Адаптер OBD")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.running
                     ? LocalizedStringKey("Чтобы сменить адаптер, сначала выключите мониторинг.")
                     : LocalizedStringKey("Поиск — у машины, с заведённым двигателем. Car Scanner должен быть закрыт: к адаптеру подключается одно приложение."))
                Text("Выбранные адаптеры запоминаются: переключаться между ними можно без поиска. Убрать из списка — смахнуть влево.")
            }
        }
    }

    private var alertSection: some View {
        Section {
            Picker("Оповещение", selection: $model.alertMode) {
                ForEach(AlertMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if model.alertMode == .tone {
                Picker("Звук", selection: $model.alertTone) {
                    ForEach(AlertTone.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: model.alertTone) { _, _ in model.previewTone() }
                Button("Прослушать звук") { model.previewTone() }
            }
            if model.alertMode != .off {
                Picker("Канал звука", selection: $model.alertChannel) {
                    ForEach(AlertChannel.allCases) { Text($0.title).tag($0) }
                }
                if model.alertChannel == .handsFree && model.microphoneDenied {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Нет доступа к микрофону: громкая связь может не включиться. Приложение ничего не записывает — iOS открывает канал звонка только с микрофоном.")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        Button("Открыть настройки приложения") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                }
            }
            if model.notificationsAllowed == false {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Уведомления запрещены: звуковой сигнал и баннеры не будут работать.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    Button("Открыть настройки уведомлений") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }
            Button("Проверить оповещение") { model.speakTest() }
        } header: {
            Text("Оповещение о регенерации")
        } footer: {
            Text("Только при начале и окончании активной регенерации. «Мультимедиа» — звук как у навигатора, на громкости мультимедиа: в машине слышно, когда играет звук с телефона. «Громкая связь» — звук как при звонке: машина приглушает любой источник, в том числе радио; звук чуть глуше и начинается через 1–2 секунды. Звучит и в беззвучном режиме; навигатор и музыка на это время приглушаются. Плашка в Dynamic Island разворачивается со звуком, когда мониторинг включён.")
        }
    }
}

// MARK: - Диагностика: всё служебное

/// Выгрузка журнала архивом (.zip): исходник, таблицы CSV и сводка поездок — для разбора на Mac.
private struct LogExportSection: View {
    @ObservedObject var model: ProbeModel
    @State private var period: LogPeriod = .lastTrip
    @State private var building = false
    @State private var archive: ShareFile?
    @State private var failed: LocalizedStringKey?
    @State private var usage = EventLog.usage()

    struct ShareFile: Identifiable { let url: URL; var id: String { url.path } }

    var body: some View {
        Section {
            Picker("Период", selection: $period) {
                ForEach(LogPeriod.allCases) { Text($0.title).tag($0) }
            }
            Button {
                build()
            } label: {
                HStack {
                    Text(building ? "Собираю архив…" : "Отправить архив журнала")
                    if building { Spacer(); ProgressView() }
                }
            }
            .disabled(building)
            Button("Инструкция для ИИ-агента") { shareGuide() }
            if let failed { Text(failed).font(.footnote).foregroundStyle(.secondary) }
            LabeledContent("На телефоне", value: String(localized: "файлов: \(usage.files) · \(ByteCountFormatter.string(fromByteCount: Int64(usage.bytes), countStyle: .file))"))
        } header: {
            Text("Журнал")
        } footer: {
            Text("В архиве: исходный журнал, таблицы опроса и «Состояния» (CSV — открываются в Numbers и Excel) и сводка поездок. Журнал хранится 30 дней, поездки с активной регенерацией — 90. Инструкция для ИИ-агента — файл с описанием каждого показателя: отправьте его в чат вместе с архивом.")
        }
        .onAppear { usage = EventLog.usage() }
        .sheet(item: $archive) { f in ActivityShareSheet(items: [f.url]) }
    }

    private func shareGuide() {
        failed = nil
        do {
            let url = try LogExport.agentGuideFile()
            model.log.write("agent_guide_shared", ["log_format": LogFormat.version])
            archive = ShareFile(url: url)
        } catch {
            failed = "Не удалось подготовить инструкцию."
        }
    }

    private func build() {
        building = true
        failed = nil
        let p = period, current = model.log.fileURL
        model.log.write("log_export_start", ["period": p.rawValue])
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                Result { try LogExport.build(period: p, current: current) }
            }.value
            building = false
            switch result {
            case .success(let url):
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                model.log.write("log_export_done", ["period": p.rawValue, "bytes": size])
                archive = ShareFile(url: url)
            case .failure(let e):
                model.log.write("log_export_failed", ["period": p.rawValue, "error": "\(e)"])
                failed = (e as? LogExport.Failure) == .nothingToExport
                    ? "За этот период журнала нет." : "Не удалось собрать архив."
            }
        }
    }
}

/// Системное окно «Поделиться».
private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct DiagnosticsView: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        Form {
            Group {
                Section {
                    Text("Без пауз: следующий запрос — сразу после ответа адаптера. Ответы приходят по Bluetooth и будят приложение — так оно работает в фоне. Машину заглушили — приложение сразу засыпает (адаптер остался на связи при выключенном зажигании — опрос блоков прекращается, 5 минут ждём запуска); завели — iOS сама подключает адаптер и будит его.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    Text("Работа в фоне")
                }

                Section {
                    TextEditor(text: $model.commandsText)
                        .font(.body.monospaced())
                        .frame(minHeight: 90)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .disabled(model.running)
                    ForEach(model.commandProblems, id: \.self) { p in
                        Text(p).foregroundStyle(.red).font(.footnote)
                    }
                    Button("Вернуть команды по умолчанию") { model.commandsText = ProbeModel.defaultPollText }
                        .disabled(model.running)
                } header: {
                    Text("Команды опроса")
                } footer: {
                    Text("Только чтение: 01xx, 09xx, 22xxxx, ATSH и информационные AT-команды. Остальное приложение не отправит.")
                }

                Section("Статистика") {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        LabeledContent("Последний ответ", value: age(model.lastSuccessAt, now: ctx.date))
                    }
                    LabeledContent("Ответов / ошибок", value: "\(model.samples) / \(model.failures)")
                    LabeledContent("Пропусков опроса", value: String(localized: "\(model.gaps), максимум \(Int(model.maxGap)) с"))
                    LabeledContent("Обрывов связи", value: "\(model.disconnects)")
                    if !model.adapterInfo.isEmpty {
                        LabeledContent("Адаптер", value: model.adapterInfo)
                    }
                    if !model.lastRaw.isEmpty {
                        Text("Последний ответ: \(model.lastRaw)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Button("Сбросить счётчики") { model.resetCounters() }
                }

                LogExportSection(model: model)

                Section("Последние события") {
                    ForEach(Array(model.recent.prefix(60).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption2.monospaced()).lineLimit(3)
                    }
                }
            }
            .listRowInsets(CardInset.rowInsets)
            .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        }
        .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
        .navigationTitle("Служебное")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func age(_ t: Date?, now: Date) -> String {
        guard let t else { return "—" }
        let s = Int(now.timeIntervalSince(t))
        return s < 60 ? String(localized: "\(s) с назад") : String(localized: "\(s / 60) мин \(s % 60) с назад")
    }
}


/// Настройки → «Рынок машины» (решение владельца 12.12.2026): по умолчанию Россия (ТО каждые 13 000 км),
/// Европа, Великобритания, США — 26 000 км. Счётчик «до ТО» показал больше 13 000 — программа сама переключает
/// на «Европу» и пишет почему.
private struct CarMarketSection: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        Section {
            row(.russia, String(localized: "Россия"), String(localized: "ТО каждые 13 000 км"))
            row(.west, String(localized: "Европа, Великобритания, США"), String(localized: "ТО каждые 26 000 км"))
        } header: {
            Text("Рынок машины")
        } footer: {
            Text(verbatim: footer)
        }
    }

    private func row(_ m: OilService.Market, _ title: String, _ sub: String) -> some View {
        Button {
            model.carMarket = m
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).foregroundStyle(.primary)
                    Text(verbatim: sub).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if model.carMarket == m {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.carMarket == m ? .isSelected : [])
    }

    private var footer: String {
        var parts = [String(localized: "Для какого рынка машина выпущена (где куплена новой). От этого зависит интервал ТО, который ставят в сервисе.")]
        let peak = model.oilService.peakRemainingKm ?? 0
        if let interval = model.serviceIntervalKm {
            if model.carMarketAutoSwitched || interval > model.carMarket.intervalKm {
                parts.append(String(localized: "«До ТО» показал \(peak.formatted()) км — больше \(OilService.Market.russia.intervalKm.formatted()), поэтому считается по \(interval.formatted()) км."))
            }
        } else {
            parts.append(String(localized: "«До ТО» показал \(peak.formatted()) км — больше 34 000: интервал машины неизвестен, укажите пробег последнего ТО вручную."))
        }
        return parts.joined(separator: " ")
    }
}

/// Настройки → «Последнее ТО» (решение владельца 12.12.2026): пробег последнего ТО программа считает сама —
/// интервал машины − «До ТО». «Указать вручную…» — только если сервисная книжка расходится с расчётом: пробег
/// обязательно, дата по желанию (календарь). Указанное закреплено (текст с замком), менять через «Исправить…»
/// с подтверждением; там же — вернуть расчёт. Новое ТО (сброс счётчика в сервисе) возвращает расчёт само.
private struct LastServiceSection: View {
    @ObservedObject var model: ProbeModel
    @State private var editing = false
    @State private var kmText = ""
    @State private var date: Date?
    @State private var showCalendar = false
    @State private var askFix = false
    @FocusState private var kmFocused: Bool

    private var manual: OilService.Record? { model.lastServiceManual }
    private var parsedKm: Int? { Int(kmText.filter(\.isNumber)) }
    private var problem: OilService.EntryProblem? {
        OilService.problem(odometerKm: parsedKm, currentOdometerKm: model.health.odometerKm)
    }

    var body: some View {
        Section {
            if editing { form } else if let manual { saved(manual) } else { calculated }
        } header: {
            Text("Последнее ТО")
        } footer: {
            Text(verbatim: footer)
        }
        .alert("Исправить последнее ТО?", isPresented: $askFix) {
            Button("Отмена", role: .cancel) {}
            Button("Изменить") { start(prefill: true) }
            Button("Вернуть расчёт") { model.clearLastService() }
        } message: {
            Text(verbatim: fixMessage)
        }
    }

    @ViewBuilder private var calculated: some View {
        LabeledContent("Пробег") {
            Text(model.serviceOdometerKm.map { String(localized: "\($0.formatted()) км") } ?? "—")
                .fontWeight(.semibold).foregroundStyle(.primary)
        }
        .monospacedDigit()
        if let interval = model.serviceIntervalKm, let r = model.health.serviceKm {
            Text("по расчёту: \(interval.formatted()) − до ТО \(r.formatted())")
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        } else if model.serviceIntervalKm != nil {
            Text("посчитается после подключения к машине").font(.subheadline).foregroundStyle(.secondary)
        }
        Button("Указать вручную…") { start(prefill: false) }
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var form: some View {
        HStack {
            Text("Пробег, км")
            Spacer(minLength: 12)
            TextField("например, 65 000", text: $kmText)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .foregroundStyle(kmText.isEmpty || problem == nil ? Color.primary : Color.red)
                .focused($kmFocused)
                .frame(maxWidth: 160)
        }
        HStack {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("Дата")
                Text("· по желанию").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button {
                kmFocused = false
                if date == nil { date = Calendar.current.startOfDay(for: Date()) }
                showCalendar.toggle()
            } label: {
                Text(date.map { $0.formatted(date: .long, time: .omitted) } ?? String(localized: "не указана"))
                    .monospacedDigit()
            }
            .buttonStyle(.bordered)
            .tint(date == nil ? .secondary : .accentColor)
        }
        if showCalendar {
            DatePicker("Дата ТО", selection: Binding(get: { date ?? Date() }, set: { date = $0 }),
                       in: ...Date(), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
        }
        if date != nil {
            Button("Без даты", role: .destructive) { date = nil; showCalendar = false }
        }
        Button("Сохранить") { save() }
            .frame(maxWidth: .infinity)
            .disabled(problem != nil)
        Button("Отмена", role: .cancel) { cancel() }
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func saved(_ r: OilService.Record) -> some View {
        LabeledContent("Пробег") {
            Text(verbatim: String(localized: "\(r.odometerKm.formatted()) км")).fontWeight(.semibold).foregroundStyle(.primary)
        }
        .monospacedDigit()
        LabeledContent("Дата") {
            Text(r.date.map { $0.formatted(date: .long, time: .omitted) } ?? String(localized: "не указана"))
                .fontWeight(r.date == nil ? .regular : .semibold)
                .foregroundStyle(r.date == nil ? .secondary : .primary)
        }
        HStack {
            Label {
                Text("указано вами \(r.savedAt.formatted(date: .numeric, time: .omitted))")
            } icon: {
                Image(systemName: "lock.fill")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Button("Исправить…") { askFix = true }
                .buttonStyle(.borderless)
        }
    }

    private func start(prefill: Bool) {
        if prefill, let manual {
            kmText = manual.odometerKm.formatted()
            date = manual.date
        } else {
            kmText = ""
            date = nil
        }
        showCalendar = false
        editing = true
    }

    private func cancel() {
        editing = false; kmText = ""; date = nil; showCalendar = false; kmFocused = false
    }

    private func save() {
        guard problem == nil, let km = parsedKm else { return }
        model.saveLastService(odometerKm: km, date: date.map { Calendar.current.startOfDay(for: $0) })
        cancel()
    }

    private var fixMessage: String {
        guard let manual else { return "" }
        var now = String(localized: "\(manual.odometerKm.formatted()) км")
        if let d = manual.date { now += ", " + d.formatted(date: .long, time: .omitted) }
        return String(localized: "Сейчас: \(now). Можно изменить или вернуть расчёт по счётчику машины.")
    }

    private var footer: String {
        if editing {
            var parts: [String] = []
            if !kmText.isEmpty, case .aboveOdometer(let o)? = problem {
                parts.append(String(localized: "Больше, чем сейчас на одометре (\(o.formatted()) км) — проверьте число."))
            }
            if manual == nil, let calc = model.serviceOdometerKm {
                parts.append(String(localized: "По расчёту — \(calc.formatted()) км."))
            }
            parts.append(String(localized: "Пробег — обязательно, дата — по желанию. Из сервисной книжки или чека."))
            return parts.joined(separator: " ")
        }
        guard let since = model.serviceSinceKm else { return "" }
        return String(localized: "С ТО пройдено \(since.formatted()) км.")
    }
}

/// Настройки → «Замена масла» (решение владельца 22.11.2026): переключатель «Свой интервал» и поле для числа, км.
/// Выключено — в карточке только «До ТО» по счётчику машины. Число запоминается и при выключенном переключателе.
private struct OilIntervalSection: View {
    @ObservedObject var model: ProbeModel
    @State private var text = ""
    @FocusState private var focused: Bool

    private var parsed: Int? { Int(text.filter(\.isNumber)) }
    private var valid: Bool { parsed.map { OilService.ownIntervalRange.contains($0) } ?? false }

    var body: some View {
        Section {
            Toggle("Свой интервал замены масла", isOn: $model.ownOilIntervalOn)
            if model.ownOilIntervalOn {
                HStack {
                    Text("Интервал, км")
                    Spacer(minLength: 12)
                    TextField("например, 7 500", text: $text)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .foregroundStyle(text.isEmpty || valid ? Color.primary : Color.red)
                        .focused($focused)
                        .frame(maxWidth: 140)
                        // Кнопка над клавиатурой — у самого поля: на разделе она повторялась у каждой строки (4 раза).
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("Готово") { focused = false }
                            }
                        }
                }
            }
        } header: {
            Text("Замена масла")
        } footer: {
            Text(verbatim: footer)
        }
        .onAppear { text = model.ownOilIntervalKm.map { $0.formatted() } ?? "" }
        .onChange(of: text) { _, _ in
            // Сохраняем только допустимое число; пустое поле — интервал не задан.
            if text.filter(\.isNumber).isEmpty { model.ownOilIntervalKm = nil }
            else if valid, let v = parsed, v != model.ownOilIntervalKm { model.ownOilIntervalKm = v }
        }
        .onChange(of: focused) { _, f in
            if !f, valid, let v = parsed { text = v.formatted() }
        }
    }

    private var footer: String {
        var parts: [String] = []
        if model.ownOilIntervalOn && !text.isEmpty && !valid {
            parts.append(String(localized: "Введите число от \(OilService.ownIntervalRange.lowerBound.formatted()) до \(OilService.ownIntervalRange.upperBound.formatted()) км."))
        }
        parts.append(model.ownOilIntervalOn
            ? String(localized: "В карточке «Масло» — сколько осталось до замены: интервал − пройдено с последнего ТО. Предупреждение — за 1 000 км.")
            : String(localized: "Выключено — в карточке «Масло» только «До ТО» по счётчику машины."))
        return parts.joined(separator: " ")
    }
}
