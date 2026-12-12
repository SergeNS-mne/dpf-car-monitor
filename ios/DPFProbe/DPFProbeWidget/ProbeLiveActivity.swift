import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ProbeWidgetBundle: WidgetBundle {
    var body: some Widget {
        ProbeLiveActivity()
    }
}

private extension ProbeActivityAttributes.ContentState {
    var active: Bool { regenCode == 2 }
    var passive: Bool { regenCode == 1 }
    var inRegen: Bool { active || passive }

    var symbol: String {
        if !ok { return "exclamationmark.triangle.fill" }
        return active ? "flame.fill" : (passive ? "thermometer.medium" : "car.fill")
    }
    var tint: Color {
        if !ok { return .orange }
        switch regenCode {
        case 2: return .orange
        case 1: return .yellow
        case 0: return .green
        default: return .secondary
        }
    }
    /// Крупная строка состояния на экране блокировки.
    var headline: Text {
        switch regenCode {
        case 0: return Text("Нет регенерации")
        case 1: return Text("Пассивная")
        case 2: return Text("АКТИВНАЯ")
        default: return Text(verbatim: regenText)   // уже переведён приложением
        }
    }

    /// Язык плашки — как у приложения (расширение виджета — отдельный процесс со своим языком).
    var locale: Locale { Locale(identifier: lang ?? Bundle.main.preferredLocalizations.first ?? "en") }
    var isDemo: Bool { demo ?? (linkText == "Демо") }

    /// Числа без единиц: «12,34» и «38» — сажа с двумя знаками, как на главном экране (решение владельца 29.11.2026).
    /// Старая плашка (без чисел) — из текста.
    var sootNumber: String {
        if let g = sootG { return Self.two(g) }
        return sootText.components(separatedBy: " ").first ?? "—"
    }
    /// Свёрнутый Dynamic Island — места на одно число: один знак («12,3 г»), иначе «12,34 г» не помещается.
    var sootNumberCompact: String {
        if let g = sootG { return Self.one(g) }
        return sootNumber
    }
    var sootValueCompact: Text { sootNumberCompact == "—" ? Text(verbatim: "—") : Text("\(sootNumberCompact) г") }
    var percentNumber: String {
        if let p = percent { return "\(Int(p.rounded()))" }
        return percentText.components(separatedBy: " ").first ?? "—"
    }
    /// «12,3 г» / «12.3 g» — единица переводится.
    var sootValue: Text { sootNumber == "—" ? Text(verbatim: "—") : Text("\(sootNumber) г") }
    var percentValue: Text { percentNumber == "—" ? Text(verbatim: "—") : Text(verbatim: "\(percentNumber) %") }

    var egtText: String { egtC.map { "\(Int($0))" } ?? "—" }
    /// Как на главном экране: выше 500 °C — оранжевая (активный прожиг), выше 250 °C — жёлтая (пассивная).
    var egtColor: Color {
        guard let t = egtC else { return .white }
        return t > 500 ? .orange : (t > 250 ? .yellow : .white)
    }
    var deltaText: String { idleLevel == "fault" ? "—" : (deltaKPa.map(Self.one) ?? "—") }
    /// Перепад окрашен по оценке на холостых (как бейдж «на ХХ» раньше): норма — зелёный.
    var deltaColor: Color { idleBadge?.1 ?? .white }
    var boardText: String { boardVolts.map(Self.one) ?? "—" }
    /// Как на главном экране: внимание — жёлтый, критично — красный.
    var boardColor: Color {
        switch boardLevel {
        case "lowCritical", "highCritical": return .red
        case "lowAttention", "highAttention": return .yellow
        default: return .white
        }
    }
    var idleBadge: (LocalizedStringKey, Color)? {
        switch idleLevel {
        case "normal": return ("норма", .green)
        case "elevated": return ("повышен", .yellow)
        case "high": return ("высокий", .red)
        case "fault": return ("сбой датчика", .red)
        default: return nil
        }
    }
    /// Свёрнутый островок: при регенерации — температура, иначе сажа (или заполнение, если сажи нет).
    var compact: Text {
        if inRegen, let t = egtC { return Text(verbatim: "\(Int(t))°") }
        return sootNumber != "—" ? sootValueCompact : percentValue
    }
    var compactColor: Color { inRegen && egtC != nil ? egtColor : .white }

    var sootArrow: String {
        guard let t = sootTrendText else { return "" }
        return t.hasPrefix("↗") ? " ↗" : (t.hasPrefix("↘") ? " ↘" : "")
    }

    static func one(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
    static func two(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) }
    static func km(_ v: Double) -> String { "\(Int(v.rounded()))" }
}

/// «идёт 6:12» — тикает сам, без обновлений из приложения.
private struct RegenTimer: View {
    let start: Date
    var body: some View {
        HStack(spacing: 4) {
            Text("идёт")
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .monospacedDigit()
                .frame(maxWidth: 64, alignment: .leading)
        }
    }
}

struct ProbeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ProbeActivityAttributes.self) { context in
            FamilyView(state: context.state, stale: context.isStale)
                .environment(\.locale, context.state.locale)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            let stale = context.isStale
            let tint: Color = stale ? .orange : s.tint
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label { stale ? Text("Нет данных") : s.headline }
                              icon: { Image(systemName: stale ? "exclamationmark.triangle.fill" : s.symbol) }
                            .font(.headline)
                            .foregroundStyle(tint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let start = s.regenStart, s.inRegen {
                            HStack(spacing: 4) {
                                RegenTimer(start: start)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tint)
                        }
                    }
                    .environment(\.locale, s.locale)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if s.inRegen {
                            ValueText(value: s.egtText, unit: "°C", size: 28).foregroundStyle(s.egtColor)
                        } else {
                            ValueText(value: s.sootNumber, unit: "г", size: 28)
                        }
                    }
                    .environment(\.locale, s.locale)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 0) {
                    HStack(alignment: .top) {
                        if s.inRegen {
                            IslandCell(title: "Сажа", value: s.sootValue)
                        } else {
                            IslandCell(title: "Заполнение", value: s.percentValue)
                        }
                        Spacer()
                        if s.inRegen {
                            IslandCell(title: "Заполнение", value: s.percentValue)
                        } else {
                            IslandCell(title: "Выхлоп", value: Text(verbatim: s.egtC.map { "\(Int($0)) °C" } ?? "—"))
                        }
                        Spacer()
                        IslandCell(title: "Перепад", value: s.deltaText == "—" ? Text(verbatim: "—") : Text("\(s.deltaText) кПа"))
                    }
                    .padding(.top, 6)
                    FluidChips(state: s, stale: stale).padding(.top, 4)
                    }
                    .environment(\.locale, s.locale)
                }
            } compactLeading: {
                // Слева всегда текущая масса сажи — видно, как она растёт или сгорает.
                HStack(spacing: 3) {
                    Image(systemName: stale ? "exclamationmark.triangle.fill" : s.symbol)
                        .foregroundStyle(tint)
                    if s.inRegen, s.sootNumber != "—" {
                        s.sootValueCompact
                            .font(.caption.bold())
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            } compactTrailing: {
                // При регенерации — температура прожига, иначе сажа.
                s.compact
                    .font(.caption.bold())
                    .monospacedDigit()
                    .foregroundStyle(s.compactColor)
                    .environment(\.locale, s.locale)
            } minimal: {
                Image(systemName: stale ? "exclamationmark.triangle.fill" : s.symbol)
                    .foregroundStyle(tint)
            }
        }
        // Свой вид для CarPlay (и Apple Watch): без него CarPlay показывает свёрнутый Dynamic Island — значок и одно
        // число (замечание владельца 12.12.2026 по фото тестировщика).
        .supplementalActivityFamilies([.small])
    }
}

/// Экран блокировки — обычный вид; маленькое окно (CarPlay, Apple Watch) — `CarPlayPlate`.
private struct FamilyView: View {
    let state: ProbeActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small {
            CarPlayPlate(state: state, stale: stale)
        } else {
            LockScreenView(state: state, stale: stale)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
    }
}

/// Плашка в CarPlay (макет `design/carplay_plate_mockup.html`, утверждён владельцем 12.12.2026): строка состояния
/// и три числа — сажа, заполнение, пробег с регенерации (во время активной — пробег цикла, как на главном экране).
/// Перепада нет (решение владельца). Окно по HIG 170–240 × 78–100 pt; система растягивает его на всю плитку,
/// поэтому числа разнесены по ширине. Нажатий в CarPlay нет — только показ.
private struct CarPlayPlate: View {
    let state: ProbeActivityAttributes.ContentState
    let stale: Bool
    private typealias S = ProbeActivityAttributes.ContentState

    /// Нет свежих данных или связи — последние числа серым, строка состояния оранжевая.
    private var dim: Bool { stale || !state.ok }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            status
            Spacer(minLength: 0)
            HStack(alignment: .lastTextBaseline) {
                cell(state.sootNumberCompact, unit: "г", long: Text("сажа"), short: Text("сажа"), align: .leading)
                Spacer(minLength: 4)
                cell(state.percentNumber, unit: "%", long: Text("заполнение"), short: Text("заполн."), align: .center)
                Spacer(minLength: 4)
                cell(state.kmSinceRegen.map(S.km) ?? "—", unit: "км",
                     long: state.active ? Text("пробег цикла") : Text("с регенерации"),
                     short: state.active ? Text("цикл") : Text("с регенер."), align: .trailing)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var status: some View {
        HStack(spacing: 5) {
            Image(systemName: dim ? "exclamationmark.triangle.fill" : state.symbol)
            Group {
                if stale {
                    Text("Нет данных")
                } else if !state.ok {
                    Text(verbatim: state.linkText)   // уже переведён приложением
                } else {
                    switch state.regenCode {
                    case 0: Text("Нет регенерации")
                    case 1: Text("Пассивная")
                    case 2: Text("Регенерация")
                    default: Text(verbatim: state.regenText)
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            if stale {
                // Сколько нет ответа: «4 мин» — тикает само.
                Text(state.updatedAt, style: .relative)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.trailing)
            } else if state.ok, state.inRegen, let start = state.regenStart {
                Text(timerInterval: start...Date.distantFuture, countsDown: false)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 60, alignment: .trailing)
            }
        }
        .font(.system(size: 15, weight: .bold))
        .foregroundStyle(dim ? .orange : state.tint)
    }

    private func cell(_ value: String, unit: LocalizedStringKey, long: Text, short: Text,
                      align: HorizontalAlignment) -> some View {
        VStack(alignment: align, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 22, weight: .bold)).monospacedDigit()
                if value != "—" {
                    Text(unit).font(.system(size: 13, weight: .semibold))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(dim ? Color.white.opacity(0.45) : .white)
            // Подпись: полная, а в узком окне (170 pt) — короткая.
            ViewThatFits(in: .horizontal) {
                long
                short
            }
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
        }
    }
}

private struct ValueText: View {
    let value: String
    let unit: LocalizedStringKey
    var size: CGFloat = 20
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.system(size: size, weight: .bold)).monospacedDigit()
            if value != "—" {
                Text(unit).font(.system(size: size * 0.6, weight: .semibold)).opacity(0.7)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// Цвет диапазона температуры: голубой — прогрев, зелёный — норма, жёлтый — внимание, красный — перегрев.
private func fluidColor(_ level: String?) -> Color {
    switch level {
    case "cold": return .blue
    case "normal": return .green
    case "attention": return .yellow
    case "overheat": return .red
    default: return .gray
    }
}

/// Строка из трёх плашек с заливкой по диапазону: Масло · ОЖ · АКПП.
private struct FluidChips: View {
    let state: ProbeActivityAttributes.ContentState
    /// Данные устарели — серые плашки без цифр: старое значение с цветом «норма» вводило бы в заблуждение.
    var stale = false
    var body: some View {
        HStack(spacing: 6) {
            chip("Масло", stale ? nil : state.oilC, stale ? nil : state.oilLevel)
            chip("ОЖ", stale ? nil : state.coolantC, stale ? nil : state.coolantLevel)
            chip("АКПП", stale ? nil : state.atfC, stale ? nil : state.atfLevel)
        }
    }
    private func chip(_ title: LocalizedStringKey, _ v: Double?, _ level: String?) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.footnote).opacity(0.85)
            Text(v.map { "\(Int($0.rounded()))°" } ?? "—").font(.callout.bold()).monospacedDigit()
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(fluidColor(level).opacity(level == nil ? 0.15 : 0.32)))
    }
}

private struct IslandCell: View {
    let title: LocalizedStringKey
    let value: Text
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            value.font(.subheadline.bold()).monospacedDigit().lineLimit(1)
        }
    }
}

private struct LockScreenView: View {
    let state: ProbeActivityAttributes.ContentState
    let stale: Bool

    private typealias S = ProbeActivityAttributes.ContentState

    var body: some View {
        // Высота живой активности ограничена (~160 pt): заголовок и состояние — в одной строке, без подвала.
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: stale ? "exclamationmark.triangle.fill" : state.symbol)
                    .font(.subheadline)
                state.headline
                    .font(.title3.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let start = state.regenStart, state.inRegen {
                    RegenTimer(start: start)
                        .font(.subheadline.weight(.semibold))
                }
                Spacer(minLength: 4)
                Group {
                    if stale {
                        Text("Нет данных").foregroundStyle(.orange)
                    } else if !state.ok {
                        Text(verbatim: state.linkText).foregroundStyle(.orange)   // уже переведён приложением
                    } else if state.isDemo {
                        Text("Демо").foregroundStyle(.green)
                    } else {
                        Text("ответ \(Text(state.updatedAt, style: .relative))").foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            }
            .foregroundStyle(stale ? .orange : state.tint)
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow {
                    cell(Text("Сажа") + Text(verbatim: state.sootArrow), value: state.sootNumber, unit: "г")
                    cell(Text("Заполнение"), value: state.percentNumber, unit: "%", align: .center)
                    // То же число и подпись, что на главном экране (`kmSinceRegenShown`): во время активной — «Пробег цикла»;
                    // «Пробег прожига» убран (решение владельца 27.11).
                    cell(state.active ? Text("Пробег цикла") : Text("Между реген."), value: state.kmSinceRegen.map(S.km) ?? "—", unit: "км", align: .trailing)
                }
                GridRow {
                    cell(Text("Выхлоп"), value: state.egtText, unit: "°C", color: state.egtColor)
                    cell(Text("Перепад"), value: state.deltaText, unit: "кПа", color: state.deltaColor, align: .center)
                    // «На ХХ» убрано (решение владельца 26.11): оценка — цветом перепада, ячейка — напряжению сети.
                    cell(Text("Сеть"), value: state.boardText, unit: "В", color: state.boardColor, align: .trailing)
                }
            }
            FluidChips(state: state, stale: stale)
        }
        .foregroundStyle(.white)
    }

    private func badge(_ text: String, _ color: Color) -> Text {
        Text(text).bold().foregroundColor(color)
    }

    private func cell(_ title: Text, value: String, unit: LocalizedStringKey, color: Color = .white,
                      note: Text? = nil, align: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: align, spacing: 1) {
            title.font(.caption2).foregroundStyle(.white.opacity(0.7))
            ValueText(value: value, unit: unit, size: 18).foregroundStyle(color)
            if let note {
                note.font(.caption2).foregroundStyle(.white.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: align, vertical: .top))
    }
}
