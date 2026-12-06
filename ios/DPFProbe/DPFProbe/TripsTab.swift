import Charts
import ProbeCore
import SwiftUI

// Вкладка «Поездки» (вариант утверждён владельцем 22.11.2026): список поездок как «Отчёты» во вкладке «Ошибки»,
// экран поездки — итоги и три графика с общей шкалой времени, «Что копит сажу» — сравнение групп поездок.
// Данные — только из журнала (новых запросов к машине нет): сводки закрытых поездок — `EventLog.loadTrips()`,
// текущая поездка дочитывается из открытого файла журнала по мере записи.

/// Список поездок и текущая поездка.
@MainActor
final class TripsModel: ObservableObject {
    @Published private(set) var records: [TripRecord] = []
    @Published private(set) var current: TripRecord?
    @Published private(set) var loaded = false

    /// Дочитывание открытого файла: смещение, накопленная сводка и недописанная строка.
    private struct Tail: Sendable {
        var url: URL
        var offset: UInt64 = 0
        var acc = TripAccumulator()
        var rest = Data()
    }
    private var tail: Tail?
    private var reading = false

    func reload() {
        Task.detached(priority: .userInitiated) {
            let f = EventLog.loadTrips()
            let list = f.trips.filter(\.isListed)
            await MainActor.run {
                self.records = list
                self.loaded = true
            }
        }
    }

    /// Дочитать текущий файл журнала (новые строки с прошлого раза).
    func refreshCurrent(file: URL) {
        guard !reading else { return }
        reading = true
        let startTail = (tail?.url == file) ? tail! : Tail(url: file)
        Task.detached(priority: .userInitiated) {
            var t = startTail
            if let h = try? FileHandle(forReadingFrom: t.url) {
                try? h.seek(toOffset: t.offset)
                let chunk = (try? h.readToEnd()) ?? Data()
                try? h.close()
                t.offset += UInt64(chunk.count)
                var data = t.rest + chunk
                if let nl = data.lastIndex(of: 0x0A) {
                    let full = data[data.startIndex...nl]
                    t.rest = Data(data[data.index(after: nl)...])
                    data = Data(full)
                    for j in LogLines.parse(data) { t.acc.add(j) }
                } else {
                    t.rest = data
                }
            }
            let rec = TripRecord(id: TripStore.tripID(fileName: t.url.lastPathComponent), summary: t.acc.summary)
            let done = t
            await MainActor.run {
                self.tail = done
                self.current = (rec?.isListed ?? false) ? rec : nil
                self.reading = false
            }
        }
    }
}

enum TripRoute: Hashable {
    case compare
    case trip(String)
}

struct TripsTab: View {
    @ObservedObject var model: ProbeModel
    @StateObject private var trips = TripsModel()
    @State private var path: [TripRoute] = []

    /// Поездка идёт сейчас: мониторинг включён, адаптер на связи, машина не на стоянке.
    private var live: Bool { model.running && model.linkState == .ready && !model.parked && !model.demo }

    /// Закрытые поездки и последняя из открытого файла (после стоянки она остаётся в нём до следующей поездки).
    private var all: [TripRecord] {
        var list = trips.records
        if let c = trips.current, !list.contains(where: { $0.id == c.id }) { list.insert(c, at: 0) }
        return list
    }

    private struct Day: Identifiable {
        let day: Date
        var trips: [TripRecord]
        var id: Date { day }
    }

    private var days: [Day] {
        let cal = Calendar.current
        var out: [Day] = []
        for t in all.filter({ !(live && $0.id == trips.current?.id) }) {
            let d = cal.startOfDay(for: t.start)
            if let i = out.firstIndex(where: { $0.day == d }) { out[i].trips.append(t) } else { out.append(Day(day: d, trips: [t])) }
        }
        return out
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Group {
                    Section {
                        NavigationLink(value: TripRoute.compare) {
                            HStack(spacing: 12) {
                                Image(systemName: "chart.bar.xaxis")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Что копит сажу").font(.body.weight(.semibold))
                                    Text("Сравнение поездок по скорости и прогреву")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    if live, let c = trips.current {
                        Section {
                            NavigationLink(value: TripRoute.trip(c.id)) { TripRow(trip: c, live: true) }
                        }
                    }
                    if trips.loaded && all.isEmpty {
                        Section {
                            Text("Поездок пока нет. Каждая поездка с включённым мониторингом появится здесь.")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        }
                    }
                    ForEach(days) { d in
                        Section {
                            ForEach(d.trips) { t in
                                NavigationLink(value: TripRoute.trip(t.id)) { TripRow(trip: t, live: false) }
                            }
                        } header: {
                            Text(verbatim: TripText.dayTitle(d.day))
                        }
                    }
                }
                .listRowInsets(CardInset.rowInsets)
            }
            .listStyle(.insetGrouped)
            .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
            .navigationTitle("Поездки")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: TripRoute.self) { route in
                switch route {
                case .compare:
                    TripCompareView(trips: all)
                case .trip(let id):
                    if let t = all.first(where: { $0.id == id }) {
                        TripDetailView(trip: t, live: live && id == trips.current?.id,
                                       currentFile: id == trips.current?.id ? model.log.fileURL : nil)
                    }
                }
            }
        }
        .onAppear { trips.reload() }
        // Скриншоты с Mac: `-openTrips -openCompare` — сразу «Что копит сажу», `-openTrips -openTrip=N` — N-я поездка списка.
        .onChange(of: trips.loaded) { _, ok in
            guard ok, path.isEmpty else { return }
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-openCompare") { path = [.compare] }
            if let a = args.first(where: { $0.hasPrefix("-openTrip=") }), let n = Int(a.dropFirst("-openTrip=".count)),
               n >= 1, n <= all.count {
                path = [.trip(all[n - 1].id)]
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tripsChanged).receive(on: RunLoop.main)) { _ in trips.reload() }
        // Пока вкладка открыта — текущая поездка обновляется раз в 30 с (дочитываются только новые строки).
        .task(id: model.log.fileURL) {
            while !Task.isCancelled {
                trips.refreshCurrent(file: model.log.fileURL)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: path) { _, p in model.log.write("ui_path", ["tab": "trips", "depth": p.count]) }
    }
}

// MARK: - Строка списка

private struct TripRow: View {
    let trip: TripRecord
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                if live {
                    Circle().fill(Color.green).frame(width: 9, height: 9)
                    Text("Текущая поездка").font(.body.weight(.semibold))
                } else {
                    Text(verbatim: TripText.timeRange(trip)).font(.body.weight(.semibold)).monospacedDigit()
                }
                Spacer(minLength: 6)
                if let chip = TripText.regenChip(trip) {
                    Text(chip.text)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(chip.fill.opacity(chip.fill == .yellow ? 0.18 : 0.12)))
                }
            }
            Text(verbatim: TripText.line1(trip, live: live))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text(verbatim: TripText.line2(trip))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Подписи поездки (для списка и экрана поездки).
enum TripText {
    static func one(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) }
    /// «24,8» — часы для «Что копит сажу».
    static func hours(_ h: Double) -> String { one(h) }

    static func signed(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))
            .replacingOccurrences(of: "-", with: "−")
    }

    static func duration(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? String(localized: "\(m / 60) ч \(m % 60) мин") : String(localized: "\(m) мин")
    }

    static func range(_ a: Double?, _ b: Double?) -> String? {
        guard let a, let b else { return nil }
        return "\(Int(a.rounded()))–\(Int(b.rounded())) °C"
    }

    static func timeRange(_ t: TripRecord) -> String {
        "\(t.start.formatted(date: .omitted, time: .shortened)) – \(t.end.formatted(date: .omitted, time: .shortened))"
    }

    static func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        let date = d.formatted(.dateTime.day().month(.wide))
        if cal.isDateInToday(d) { return String(localized: "Сегодня, \(date)") }
        if cal.isDateInYesterday(d) { return String(localized: "Вчера, \(date)") }
        return date
    }

    /// «50 мин · 50,1 км · ср. 59 км/ч»; у текущей — «идёт 18 мин · …».
    static func line1(_ t: TripRecord, live: Bool) -> String {
        var parts = [live ? String(localized: "идёт \(duration(t.durationMin))") : duration(t.durationMin),
                     String(localized: "\(one(t.distanceKm)) км")]
        if let v = t.avgSpeedKmh { parts.append(String(localized: "ср. \(Int(v.rounded())) км/ч")) }
        return parts.joined(separator: " · ")
    }

    /// «масло 43–106 °C · ОЖ 56–97 °C · сажа −0,4 г»
    static func line2(_ t: TripRecord) -> String {
        var parts: [String] = []
        if let o = range(t.oilMinC, t.oilMaxC) { parts.append(String(localized: "масло \(o)")) }
        if let c = range(t.coolantMinC, t.coolantMaxC) { parts.append(String(localized: "ОЖ \(c)")) }
        if let s = t.sootChangeG { parts.append(String(localized: "сажа \(signed(s)) г")) }
        return parts.isEmpty ? String(localized: "нет данных о температурах и саже") : parts.joined(separator: " · ")
    }

    /// Метка регенерации: активная — оранжевая, пассивная — жёлтая (текст оранжевый, DESIGN.md).
    static func regenChip(_ t: TripRecord) -> (text: LocalizedStringKey, fill: Color)? {
        if t.activeRegen { return ("активная", .orange) }
        if t.passiveMinutes >= 1 { return ("пассивная", .yellow) }
        return nil
    }
}

// MARK: - Экран поездки

private struct TripDetailView: View {
    let trip: TripRecord
    let live: Bool
    /// Текущая поездка — открытый файл журнала (графики строятся из него).
    let currentFile: URL?

    @State private var series: TripSeries?
    @State private var missing = false
    @State private var selected: Date?

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                summaryCard
                if let s = series, !s.points.isEmpty {
                    selectionLine(s)
                    sootChart(s)
                    tempChart(s)
                    speedChart(s)
                } else if missing {
                    Text("Журнал этой поездки уже удалён: журналы хранятся 30 дней, с активной регенерацией — 90. Итоги поездки сохранены.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                }
            }
            .padding(.horizontal, CardInset.margin)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private var title: String {
        live ? String(localized: "Текущая поездка")
             : "\(trip.start.formatted(.dateTime.day().month(.wide))), \(TripText.timeRange(trip))"
    }

    private func load() async {
        let id = trip.id, file = currentFile
        let result: TripSeries? = await Task.detached(priority: .userInitiated) {
            let lines: [[String: Any]]?
            if let file, let d = try? Data(contentsOf: file) { lines = LogLines.parse(d) } else { lines = EventLog.lines(tripID: id) }
            return lines.map { TripSeries.build($0) }
        }.value
        series = result
        missing = result == nil
    }

    // MARK: Итоги

    private var summaryCard: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
            GridRow {
                Cell(title: "Длительность", value: TripText.duration(trip.durationMin))
                Cell(title: "Пробег", value: String(localized: "\(TripText.one(trip.distanceKm)) км"))
                Cell(title: "Ср. скорость", value: trip.avgSpeedKmh.map { String(localized: "\(Int($0.rounded())) км/ч") })
            }
            GridRow {
                Cell(title: "Сажа", value: soot, small: true)
                Cell(title: "Масло", value: TripText.range(trip.oilMinC, trip.oilMaxC), small: true)
                Cell(title: "ОЖ", value: TripText.range(trip.coolantMinC, trip.coolantMaxC), small: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var soot: String? {
        guard let a = trip.sootStartG, let b = trip.sootEndG else { return nil }
        return String(localized: "\(TripText.one(a)) → \(TripText.one(b)) г")
    }

    private struct Cell: View {
        let title: LocalizedStringKey
        let value: String?
        var small = false
        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value ?? "—")
                    .font(.system(size: small ? 17 : 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Графики

    private static let oilColor = Color.purple
    private static let coolantColor = Color.cyan

    private func domain(_ s: TripSeries) -> ClosedRange<Date> {
        let a = s.points.first!.date.addingTimeInterval(-15), b = s.points.last!.date.addingTimeInterval(15)
        return a...max(b, a.addingTimeInterval(60))
    }

    private func nearest(_ s: TripSeries) -> TripSeries.Point? {
        guard let sel = selected else { return nil }
        return s.points.min { abs($0.date.timeIntervalSince(sel)) < abs($1.date.timeIntervalSince(sel)) }
    }

    /// Строка значений в выбранный момент (касание любого графика) — общая для всех трёх.
    private func selectionLine(_ s: TripSeries) -> some View {
        let p = nearest(s)
        var parts: [String] = []
        if let p {
            parts.append(p.date.formatted(date: .omitted, time: .shortened))
            if let v = p.soot { parts.append(String(localized: "сажа \(TripText.one(v)) г")) }
            if let v = p.oil { parts.append(String(localized: "масло \(Int(v.rounded())) °C")) }
            if let v = p.coolant { parts.append(String(localized: "ОЖ \(Int(v.rounded())) °C")) }
            if let v = p.speed { parts.append(String(localized: "\(Int(v.rounded())) км/ч")) }
        }
        return Text(verbatim: p == nil ? String(localized: "Коснитесь графика, чтобы увидеть значения в этот момент") : parts.joined(separator: " · "))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.top, 4)
    }

    @ChartContentBuilder
    private func rule(_ s: TripSeries) -> some ChartContent {
        if let p = nearest(s) {
            RuleMark(x: .value("Время", p.date))
                .foregroundStyle(Color.secondary.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
    }

    private func chartCard<L: View, C: View>(_ title: LocalizedStringKey, legend: L, @ViewBuilder chart: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                legend
            }
            chart()
        }
        .card()
    }

    private func sootChart(_ s: TripSeries) -> some View {
        let v = s.points.compactMap(\.soot)
        let lo = (v.min() ?? 0), hi = (v.max() ?? 1)
        let pad = max((hi - lo) * 0.15, 0.1)
        return chartCard("Сажа, г", legend: regenLegend(s)) {
            Chart {
                ForEach(s.bands) { b in
                    RectangleMark(xStart: .value("Начало", b.start), xEnd: .value("Конец", b.end))
                        .foregroundStyle((b.active ? Color.orange : Color.yellow).opacity(0.28))
                }
                ForEach(s.points.filter { $0.soot != nil }) { p in
                    LineMark(x: .value("Время", p.date), y: .value("Сажа", p.soot!), series: .value("Участок", "s\(p.segment)"))
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
                rule(s)
            }
            .chartXScale(domain: domain(s))
            .chartYScale(domain: (lo - pad)...(hi + pad))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .chartXSelection(value: $selected)
            .frame(height: 110)
        }
    }

    @ViewBuilder private func regenLegend(_ s: TripSeries) -> some View {
        if s.bands.contains(where: { !$0.active }) { legendSwatch(.yellow, "пассивная") }
        if s.bands.contains(where: \.active) { legendSwatch(.orange, "активная") }
    }

    private func legendSwatch(_ c: Color, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c.opacity(0.35)).frame(width: 12, height: 8)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func lineLegend(_ c: Color, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Capsule().fill(c).frame(width: 12, height: 3)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func tempChart(_ s: TripSeries) -> some View {
        let all = s.points.compactMap(\.oil) + s.points.compactMap(\.coolant)
        let lo = min(0, (all.min() ?? 0) - 5), hi = max(100, (all.max() ?? 100) + 5)
        return chartCard("Температура, °C", legend: HStack(spacing: 10) {
            lineLegend(Self.oilColor, "масло")
            lineLegend(Self.coolantColor, "ОЖ")
        }) {
            Chart {
                ForEach(s.points.filter { $0.oil != nil }) { p in
                    LineMark(x: .value("Время", p.date), y: .value("°C", p.oil!), series: .value("Ряд", "oil\(p.segment)"))
                        .foregroundStyle(Self.oilColor)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                ForEach(s.points.filter { $0.coolant != nil }) { p in
                    LineMark(x: .value("Время", p.date), y: .value("°C", p.coolant!), series: .value("Ряд", "cool\(p.segment)"))
                        .foregroundStyle(Self.coolantColor)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                rule(s)
            }
            .chartXScale(domain: domain(s))
            .chartYScale(domain: lo...hi)
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .chartXSelection(value: $selected)
            .frame(height: 110)
        }
    }

    private func speedChart(_ s: TripSeries) -> some View {
        let hi = max(60, (s.points.compactMap(\.speed).max() ?? 60) + 10)
        return chartCard("Скорость, км/ч", legend: EmptyView()) {
            Chart {
                ForEach(s.points.filter { $0.speed != nil }) { p in
                    LineMark(x: .value("Время", p.date), y: .value("км/ч", p.speed!), series: .value("Участок", "v\(p.segment)"))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                }
                rule(s)
            }
            .chartXScale(domain: domain(s))
            .chartYScale(domain: 0...hi)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .chartXSelection(value: $selected)
            .frame(height: 100)
        }
    }
}

// MARK: - «Что копит сажу» (переделан 06.12.2026 по решению владельца; макет `design/soot_factors_mockup.html`)

private struct TripCompareView: View {
    let trips: [TripRecord]

    private var r: TripCompare.Result { TripCompare.compare(trips) }

    var body: some View {
        let r = self.r
        ScrollView {
            VStack(spacing: 8) {
                Text(verbatim: conclusion(r))
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .card()
                if let e = r.exhaust {
                    let hot = Int(TripCompare.hotExhaustC)
                    FactorCard(title: "По температуре выхлопа", unit: "г сажи в час", rows: [
                        .init(label: String(localized: "ниже \(hot) °C · \(TripText.hours(e.coolHours)) ч"), value: e.coolGramsPerHour),
                        .init(label: String(localized: "от \(hot) °C · \(TripText.hours(e.hotHours)) ч"), value: e.hotGramsPerHour),
                    ])
                }
                FactorCard(title: "По средней скорости", unit: "г сажи на 100 км", rows: speedRows(r))
                FactorCard(title: "По холостому ходу", unit: "г сажи на 100 км",
                           subtitle: String(localized: "доля времени на месте с работающим двигателем"), rows: idleRows(r))
                Text(verbatim: footer(r))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, CardInset.margin)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Что копит сажу")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func groupRow(_ label: String, _ g: TripCompare.Group) -> FactorCard.Row {
        guard g.trips > 0 else { return .init(label: label, value: nil, empty: String(localized: "нет поездок")) }
        let full = label + " · " + String(localized: "поездок: \(g.trips) · \(Int(g.km.rounded())) км")
        return .init(label: full, value: g.per100km, empty: String(localized: "мало км"))
    }

    private func speedRows(_ r: TripCompare.Result) -> [FactorCard.Row] {
        let e = TripCompare.speedEdges.map { Int($0) }
        return [groupRow(String(localized: "до \(e[1]) км/ч"), r.bySpeed[0]),
                groupRow(String(localized: "\(e[1])–\(e[2]) км/ч"), r.bySpeed[1]),
                groupRow(String(localized: "\(e[2])–\(e[3]) км/ч"), r.bySpeed[2]),
                groupRow(String(localized: "от \(e[3]) км/ч"), r.bySpeed[3])]
    }

    private func idleRows(_ r: TripCompare.Result) -> [FactorCard.Row] {
        let e = TripCompare.idleEdges.map { Int(($0 * 100).rounded()) }
        return [groupRow(String(localized: "меньше \(e[1]) % времени"), r.byIdle[0]),
                groupRow(String(localized: "\(e[1])–\(e[2]) %"), r.byIdle[1]),
                groupRow(String(localized: "от \(e[2]) %"), r.byIdle[2])]
    }

    /// «Пока она ниже 350 °C, сажа копится: +0,9 г в час. От 350 °C выгорает: −2,9 г в час.»
    private func conclusion(_ r: TripCompare.Result) -> String {
        guard let e = r.exhaust else {
            return String(localized: "Пока мало поездок для расчёта. Здесь будет видно, сколько сажи копится при холодном выхлопе и сколько выгорает при горячем, — по вашим поездкам.")
        }
        let t = Int(TripCompare.hotExhaustC), kmh = Int(TripCompare.briskAvgKmh)
        func part(_ v: Double) -> String {
            let a = TripText.signed(v)
            return v > 0 ? String(localized: "сажа копится: \(a) г в час") : String(localized: "сажа выгорает: \(a) г в час")
        }
        return String(localized: "Главное — температура выхлопа. Пока она ниже \(t) °C, \(part(e.coolGramsPerHour)). От \(t) °C \(part(e.hotGramsPerHour)). Горячий выхлоп — при средней скорости от \(kmh) км/ч; на холостом ходу он остывает.")
    }

    private func footer(_ r: TripCompare.Result) -> String {
        var s = ""
        if let a = r.from, let b = r.to {
            s = String(localized: "\(a.formatted(.dateTime.day().month())) – \(b.formatted(.dateTime.day().month())) · поездок: \(r.trips) · \(Int(r.km.rounded())) км. ")
        }
        s += String(localized: "Цифры считаются по вашим поездкам и пересчитываются после каждой. Температура выхлопа — у первого датчика, ближе к двигателю. Поездки с активной регенерацией считаются до её начала. Масло при пуске не показываем: на сажу не влияет.")
        return s
    }
}

/// Карточка фактора: название крупно (замечание владельца 06.12.2026), справа единица; строки с полосками
/// «выгорает ← 0 → копится». Масштаб — свой у каждой карточки: единицы разные (г в час, г на 100 км).
private struct FactorCard: View {
    struct Row: Identifiable {
        var id: String { label }
        let label: String
        let value: Double?
        var empty: String = ""
    }
    let title: LocalizedStringKey
    let unit: LocalizedStringKey
    var subtitle: String? = nil
    let rows: [Row]

    /// Ноль — на 30 % ширины: влево «выгорает», вправо «копится».
    private static let zero: CGFloat = 0.3

    private var scale: Double {
        let v = rows.compactMap(\.value)
        let neg = v.filter { $0 < 0 }.map(abs).max() ?? 0, pos = v.filter { $0 > 0 }.max() ?? 0
        return max(neg / Self.zero, pos / (1 - Self.zero), 0.01)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline)
                    Spacer(minLength: 8)
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                }
                if let subtitle { Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: row.label).font(.subheadline)
                            .foregroundStyle(row.value == nil ? .secondary : .primary)
                        Spacer(minLength: 6)
                        if let v = row.value {
                            Text(verbatim: TripText.signed(v))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(v > 0 ? Color.orange : Color(red: 0.10, green: 0.50, blue: 0.20))
                        } else {
                            Text(verbatim: row.empty).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    bar(row.value)
                }
            }
            HStack {
                Text("выгорает")
                Spacer()
                Text("копится")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .card()
    }

    private func bar(_ v: Double?) -> some View {
        GeometryReader { g in
            let w = g.size.width, z = w * Self.zero
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(.tertiarySystemFill))
                if let v {
                    let len = max(4, CGFloat(abs(v) / scale) * w)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(v > 0 ? Color.orange : Color.green)
                        .frame(width: len, height: 14)
                        .offset(x: v > 0 ? z : z - len)
                }
                Rectangle().fill(Color.primary.opacity(0.4)).frame(width: 1, height: 26).offset(x: z)
            }
        }
        .frame(height: 22)
    }
}
