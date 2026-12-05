import SwiftUI
import UIKit
import Charts
import ProbeCore

// Экран «Масло по JLR» (`reports/OIL_LEVEL_JLR_SPEC.md`, редакция 2 — автозамер, утверждена владельцем 05.12.2026;
// макеты `design_oil_jlr/01…04`). Открывается строкой-ссылкой из карточки «Масло» на вкладке «Состояние».
// Сверху вниз: последний замер, одна строка — как замер делается, график, три последних замера и ссылка
// «Посмотреть весь журнал» (экран «Журнал замеров», по месяцам). Кнопки нет: замер делает опрос сам (`autoOilJLR`).

/// Тексты замера — общие для строки в карточке и экрана.
enum OilJLRText {
    /// «141 мм · 7,1 л».
    static func value(_ s: OilJLRSample) -> String {
        guard let l = s.volumeL else { return String(localized: "\(s.levelMM) мм") }
        return String(localized: "\(s.levelMM) мм · \(liters(l)) л")
    }
    static func liters(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
    /// «3 дек., 17:40».
    static func date(_ d: Date) -> String { d.formatted(.dateTime.day().month(.abbreviated).hour().minute()) }
    /// «12 мин» / «2 ч 5 мин» / «9 ч».
    static func duration(_ minutes: Int) -> String {
        let p = OilJLR.durationParts(minutes: minutes)
        if p.hours == 0 { return String(localized: "\(p.minutes) мин") }
        if p.minutes == 0 { return String(localized: "\(p.hours) ч") }
        return String(localized: "\(p.hours) ч \(p.minutes) мин")
    }
    /// «−2 °C».
    static func celsius(_ c: Double) -> String { "\(Int(c.rounded()))".replacingOccurrences(of: "-", with: "−") + "\u{00A0}°C" }
    /// «3 дек., 17:40 · заглушен 12 мин · масло 92 °C»; в списке без даты, но с пробегом.
    static func caption(_ s: OilJLRSample, odometer: Bool, withDate: Bool = true) -> String {
        var parts: [String] = []
        if withDate { parts.append(date(s.date)) }
        if let m = s.standingMin {
            // Остановку приложение не видело (связь пропала на ходу) — стоянка посчитана примерно.
            parts.append(s.stopExact == false ? String(localized: "заглушен ≈\(duration(m))")
                                              : String(localized: "заглушен \(duration(m))"))
        }
        if let c = s.oilC { parts.append(String(localized: "масло \(celsius(c))")) }
        if odometer, let km = s.odometerKm { parts.append(String(localized: "\(km.formatted()) км")) }
        return parts.joined(separator: " · ")
    }
}

struct OilJLRView: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        let history = model.oilJLRHistory
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                headCard(history.last)
                Text(verbatim: howText(empty: history.isEmpty))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                if !history.isEmpty {
                    OilJLRChart(samples: Array(history.suffix(OilJLR.chartCount)))
                        .padding(.leading, CardInset.chevronColumn)
                        .card()
                    SectionTitle(text: String(localized: "Последние замеры"))
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(history.suffix(OilJLR.recentCount).reversed().enumerated()), id: \.element.date) { i, s in
                            if i > 0 { Divider() }
                            MeasurementRow(sample: s)
                        }
                        Divider()
                        NavigationLink(value: HealthRoute.oilJLRJournal) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("Посмотреть весь журнал")
                                    .font(.subheadline)
                                    .foregroundStyle(Color.accentColor)
                                    .underline()
                                Spacer(minLength: 8)
                                Text(verbatim: "\(history.count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, CardInset.chevronColumn)
                    .card()
                }
            }
            .padding(.horizontal, CardInset.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .background(BackButtonTitle(title: String(localized: "Назад")).frame(width: 0, height: 0))
        .navigationTitle("Масло по JLR")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func headCard(_ last: OilJLRSample?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Последний замер").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if let s = last {
                BigValue(sample: s)
                Text(verbatim: OilJLRText.caption(s, odometer: false)).font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Замеров ещё нет").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(4)
        .card()
    }

    /// Одна серая строка вместо блока условий (решение владельца 05.12.2026); про адаптер — только пока замеров нет.
    private func howText(empty: Bool) -> String {
        let how = String(localized: "Замер делается сам: включите зажигание без пуска на ровном месте, когда машина простояла \(OilJLR.autoMinStandingMinutes) минут или больше.")
        guard empty else { return how }
        return how + " " + String(localized: "Замер получится, только если адаптер проснётся на зажигании: утром после ночи он иногда просыпается только при пуске.")
    }
}

/// «Журнал замеров»: все замеры, новые сверху, по месяцам — каждый месяц своей карточкой. Вверху «‹ Назад».
struct OilJLRJournalView: View {
    @ObservedObject var model: ProbeModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(months, id: \.title) { m in
                    Text(verbatim: m.title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 16)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(m.items.enumerated()), id: \.element.date) { i, s in
                            if i > 0 { Divider() }
                            MeasurementRow(sample: s)
                        }
                    }
                    .padding(.leading, CardInset.chevronColumn)
                    .card()
                }
            }
            .padding(.horizontal, CardInset.margin)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Журнал замеров")
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct Month { let title: String; let items: [OilJLRSample] }

    /// Новые сверху, по месяцам: «Декабрь 2026».
    private var months: [Month] {
        let cal = Calendar.current
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("LLLLyyyy")
        var out: [Month] = []
        for s in model.oilJLRHistory.reversed() {
            let start = cal.dateInterval(of: .month, for: s.date)?.start ?? s.date
            let raw = f.string(from: start)
            let title = raw.prefix(1).uppercased() + raw.dropFirst()
            if let i = out.indices.last, out[i].title == title {
                out[i] = Month(title: title, items: out[i].items + [s])
            } else {
                out.append(Month(title: title, items: [s]))
            }
        }
        return out
    }
}

/// Подпись кнопки «назад» на следующем экране: «‹ Назад» вместо «‹ Масло по JLR», которое сливалось с заголовком
/// «Журнал замеров» (замечание владельца 05.12.2026). Задаёт `backButtonTitle` экрану, на котором стоит.
private struct BackButtonTitle: UIViewControllerRepresentable {
    let title: String
    func makeUIViewController(context: Context) -> Controller { Controller(title: title) }
    func updateUIViewController(_ vc: Controller, context: Context) { vc.apply() }

    final class Controller: UIViewController {
        private let backTitle: String
        init(title: String) { backTitle = title; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { nil }
        func apply() { parent?.navigationItem.backButtonTitle = backTitle }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); apply() }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); apply() }
    }
}

// MARK: - Части экрана

private struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(verbatim: text.uppercased())
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.leading, 16)
            .padding(.top, 10)
            .padding(.bottom, -4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Крупно «141 мм  7,1 л».
private struct BigValue: View {
    let sample: OilJLRSample
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(verbatim: String(localized: "\(sample.levelMM) мм"))
                .font(.system(size: 40, weight: .bold))
                .monospacedDigit()
            if let l = sample.volumeL {
                Text(verbatim: String(localized: "\(OilJLRText.liters(l)) л"))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MeasurementRow: View {
    let sample: OilJLRSample
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: OilJLRText.date(sample.date)).font(.subheadline)
                Spacer(minLength: 8)
                Text(verbatim: OilJLRText.value(sample)).font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            Text(verbatim: OilJLRText.caption(sample, odometer: true, withDate: false))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// График «Уровень, мм · под точками — масло, °C»: постоянная шкала 125–155 мм, под каждой точкой — температура масла
/// цифрами (цвет от синего к тёмно-янтарному — только шкала цвета, не норма), число у последней точки, даты по краям.
private struct OilJLRChart: View {
    let samples: [OilJLRSample]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Уровень, мм · под точками — масло, °C").font(.caption).foregroundStyle(.secondary)
            Chart(Array(samples.enumerated()), id: \.offset) { i, s in
                LineMark(x: .value("", i), y: .value("", Double(s.levelMM)))
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                PointMark(x: .value("", i), y: .value("", Double(s.levelMM)))
                    .foregroundStyle(Color.accentColor)
                    .symbolSize(18)
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        if i == samples.count - 1 {
                            Text(verbatim: "\(s.levelMM)").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                        }
                    }
            }
            .chartXScale(domain: 0...max(samples.count - 1, 1), range: .plotDimension(padding: 14))
            .chartXAxis {
                AxisMarks(values: Array(samples.indices)) { v in
                    AxisValueLabel(centered: false) {
                        if let i = v.as(Int.self), samples.indices.contains(i), let c = samples[i].oilC {
                            Text(verbatim: "\(Int(c.rounded()))°".replacingOccurrences(of: "-", with: "−"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Self.color(c))
                        }
                    }
                }
            }
            .chartYScale(domain: OilJLR.chartDomain(samples.map(\.levelMM)))
            .chartYAxis {
                AxisMarks(position: .trailing, values: [130.0, 140.0, 150.0]) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .frame(height: 104)
            HStack {
                Text(verbatim: samples.first.map { $0.date.formatted(.dateTime.day().month(.abbreviated)) } ?? "")
                Spacer()
                if samples.count > 1 {
                    Text(verbatim: samples.last.map { $0.date.formatted(.dateTime.day().month(.abbreviated)) } ?? "")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("График уровня масла по методике JLR"))
        .accessibilityValue(Text(verbatim: samples.map { "\($0.levelMM)" }.joined(separator: ", ")))
    }

    /// Синий (0 °C и ниже) → тёмно-янтарный (80 °C и выше), без красного.
    static func color(_ c: Double) -> Color {
        let k = OilJLR.temperatureShade(c)
        let cold = (40.0, 120.0, 220.0), hot = (190.0, 125.0, 30.0)
        return Color(red: (cold.0 + (hot.0 - cold.0) * k) / 255,
                     green: (cold.1 + (hot.1 - cold.1) * k) / 255,
                     blue: (cold.2 + (hot.2 - cold.2) * k) / 255)
    }
}
