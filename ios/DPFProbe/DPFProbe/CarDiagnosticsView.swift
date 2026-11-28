import ProbeCore
import SwiftUI
import UIKit

/// Экран «Диагностика» (вкладка «Ошибки» нижнего меню; не путать с DiagnosticsView — служебным разделом настроек): машина, одна кнопка «Начать диагностику», история отчётов.
/// Во время диагностики — счётчик и список блоков; по окончании сам открывается отчёт.
/// Компоновка согласована с владельцем 20.11.2026: системные списки, высокие строки, одно главное действие.
struct CarDiagnosticsView: View {
    @ObservedObject var model: ProbeModel
    /// Экран открыт вкладкой «Ошибки» нижнего меню (а не листом) — кнопки «Готово» нет.
    var inTab = false
    @Environment(\.dismiss) private var dismiss
    @State private var path: [UUID] = []
    @State private var vinExpanded = false
    @State private var liveConfirm = false
    /// Какую текущую ошибку удаляют (для «Только эту ошибку»).
    @State private var liveConfirmCode: DTC?
    @State private var selectedLive: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Group {
                    carSection
                    liveFaultsSection
                    if model.errorScanRunning {
                        progressSection
                        unitsSection
                    } else {
                        startSection
                        reportsSection
                        ignoredSection
                    }
                }
                .listRowInsets(CardInset.rowInsets)
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
            }
            .listStyle(.insetGrouped)
            .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
            .navigationTitle("Диагностика")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                // Во время диагностики «Остановить» — в карточке хода проверки, справа от счётчика (решение владельца 20.11).
                if !model.errorScanRunning && !inTab {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Готово") { dismiss() }
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                ReportView(model: model, reportID: id)
            }
            .onChange(of: path) { _, p in
                // Для разбора «экран сам открылся / закрылся»: какие переходы были.
                model.log.write("ui_path", ["depth": p.count])
            }
            .onChange(of: liveConfirm) { _, on in model.log.write("ui_confirm_live", ["shown": on]) }
            .onChange(of: model.lastFinishedReportID) { _, id in
                guard let id else { return }
                path = [id]
                model.lastFinishedReportID = nil
            }
        }
        .interactiveDismissDisabled(model.errorScanRunning || model.clearing)
        // Удаление текущих ошибок двигателя — панель на весь экран (не на строке списка: так надёжнее).
        .sheet(isPresented: $liveConfirm) {
            let faults = model.visibleLiveFaults
            // Одна ошибка — «Удалить»; несколько — «Только эту ошибку» или «Все ошибки двигателя (N)».
            let one = liveConfirmCode
            let actions: [ConfirmAction] = faults.count > 1 && one != nil
                ? [ConfirmAction(title: String(localized: "Только эту ошибку")) { model.clearLiveEngineFaults(only: one) },
                   ConfirmAction(title: String(localized: "Все ошибки двигателя (\(faults.count))")) { model.clearLiveEngineFaults() }]
                : [ConfirmAction(title: String(localized: "Удалить")) { model.clearLiveEngineFaults() }]
            ConfirmPanel(title: faults.count > 1 && one != nil ? String(localized: "Удалить ошибку \(one!.display)?")
                                                                : String(localized: "Удалить ошибки двигателя?"),
                         status: (model.clearConditionText, model.canClearCodes),
                         message: String(localized: "Коды: \(faults.map(\.code.display).joined(separator: ", ")). Удаляются коды и стоп-кадры; неисправность это не устраняет. Коды сохранятся в отчёте."),
                         actions: actions,
                         close: { liveConfirm = false })
        }
        .onAppear {
            // Скриншоты с Mac: `-selectLive` — действия первой текущей ошибки раскрыты (проверка вёрстки до установки).
            if ProcessInfo.processInfo.arguments.contains("-selectLive") { selectedLive = model.visibleLiveFaults.first?.id }
            // Скриншоты с Mac: `-confirmClear` — сразу панель удаления текущих ошибок.
            if ProcessInfo.processInfo.arguments.contains("-confirmClear") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { liveConfirm = true }
            }
            // Скриншоты с Mac: `-expandVIN` — расшифровка VIN раскрыта.
            if ProcessInfo.processInfo.arguments.contains("-expandVIN") { vinExpanded = true }
            // Скриншоты с Mac: `-openReport` — сразу последний отчёт.
            if ProcessInfo.processInfo.arguments.contains("-openReport"), let id = model.reports.first?.id { path = [id] }
            // VIN — сразу при открытии, чтобы машина была видна до диагностики.
            if model.storedVIN == nil { model.readVIN() }
        }
        // Связь появилась, пока экран открыт, — прочитать VIN тогда.
        .onChange(of: model.canScanErrors) { _, can in
            if can, model.storedVIN == nil { model.readVIN() }
        }
    }

    // MARK: Машина

    /// Карточка машины: крупно VIN, под ним мельче — марка, модель и год. Справа — «скопировать» (только VIN) и
    /// «прочитать заново»; нажатие на VIN раскрывает и сворачивает расшифровку каждого знака
    /// (как раскрывающаяся карточка связи на главном экране). Разметка постоянная — экран не дёргается.
    private var carSection: some View {
        Section {
            // Пока VIN перечитывается, старую модель не показываем: строка под VIN пустеет (место сохраняется —
            // экран не дёргается), расшифровка скрывается до нового ответа.
            let info = model.vinReading ? nil : VINDecoder.decode(model.knownVIN)
            VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                // Стрелка слева — видно, что по нажатию VIN раскрывается (вниз — раскрыто).
                DisclosureChevron(expanded: vinExpanded)
                    .opacity(info != nil ? 1 : 0)
                vinTitle
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let vin = model.knownVIN, !model.vinReading { CopyButton(text: vin) }
                Button { model.readVIN() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .opacity(model.canScanErrors ? 1 : 0)
                .disabled(!model.canScanErrors)
                .accessibilityLabel("Прочитать VIN заново")
            }
            // Марка, модель и год — на всю ширину под VIN, без переноса из-за кнопок.
            Text(verbatim: VehicleText.line(info) ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.top, -6)
                .padding(.leading, CardInset.chevronColumn)   // под VIN, ровно после стрелки
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onTapGesture {
                guard info != nil else { return }
                withAnimation(.easeInOut(duration: 0.25)) { vinExpanded.toggle() }
            }
            .accessibilityAddTraits(info != nil ? .isButton : [])
            .accessibilityHint(info != nil ? Text("Расшифровка VIN по знакам") : Text(verbatim: ""))
            .listRowSeparator(vinExpanded ? .hidden : .automatic, edges: .bottom)

            // Расшифровка — отдельной строкой списка без разделителя: визуально та же карточка, а появление и
            // исчезновение — штатная плавная анимация списка (раньше росла высота одной строки — экран дёргался).
            if vinExpanded, let info {
                VINBreakdown(parts: info.parts)
                    .padding(.leading, CardInset.chevronColumn)
                    .padding(.bottom, 6)
                    .listRowSeparator(.hidden, edges: .top)
                    .listRowInsets(EdgeInsets(top: 0, leading: CardInset.row, bottom: 6, trailing: CardInset.row))
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { vinExpanded = false } }
                    .transition(.opacity)
            }

            HStack(spacing: 10) {
                Circle()
                    .fill(model.connectedToCar || model.errorScanRunning ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 9, height: 9)
                Text(connectionText)
                    .font(.subheadline)
            }
        }
    }

    /// Крупная строка карточки: VIN или что с ним сейчас.
    @ViewBuilder
    private var vinTitle: some View {
        if model.vinReading {
            Text("Определяю VIN…").font(.title3).foregroundStyle(.secondary)
        } else if let vin = model.knownVIN {
            Text(verbatim: vin)
                .font(.title3.monospaced().weight(.semibold))
                .minimumScaleFactor(0.8)
                .textSelection(.enabled)
        } else if model.vinReadFailed && model.connectedToCar {
            Text("VIN не прочитан: двигатель не ответил. Нажмите ↻, чтобы повторить.")
                .font(.subheadline).foregroundStyle(.orange)
        } else {
            Text(model.running ? "VIN прочитается, как только приложение подключится к машине"
                               : "Включите мониторинг — VIN прочитается при подключении к машине")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    /// «Текущие ошибки» — двигатель сообщил во время мониторинга, без диагностики (экспресс-диагностика).
    /// Работа как с ошибками отчёта: состояние с пояснением, поиск, удаление, «игнорировать». Оранжевый блок под VIN.
    @ViewBuilder
    private var liveFaultsSection: some View {
        let faults = model.visibleLiveFaults
        // После удаления — итог у каждой удалявшейся ошибки на её месте (решение владельца 20.11): удалена — зелёная
        // рамка, «Понятно» — карточка уходит; не удалена — красная рамка с причиной, «Понятно» — остаётся с меткой.
        let res = (model.clearResult?.scope == .live && !model.clearing) ? model.clearResult : nil
        let express = res == nil ? nil : model.reports.first(where: { $0.express == true })?.modules.first(where: { $0.info.request == 0x7E0 })
        let pending = (express?.dtcs ?? []).filter { d in (res?.codes ?? []).contains(d.display) && !model.resultDismissed.contains(d.display) }
        let order: [String] = {
            var o = res != nil ? model.liveClearOrder : []
            for f in faults where !o.contains(f.code.code) { o.append(f.code.code) }
            return o
        }()
        if !faults.isEmpty || !pending.isEmpty {
            let vehicle = VINDecoder.decode(model.knownVIN).map { [$0.make, $0.model, $0.platform].compactMap { $0 }.joined(separator: " ") } ?? "Land Rover"
            Section {
                ForEach(order, id: \.self) { key in
                    if let m = express, let d = pending.first(where: { $0.code == key }), let outcome = m.clearOutcome(d) {
                        InlineClearResult(code: DTC(code: d.code), outcome: outcome, time: m.clearedAt) {
                            // После «Понятно» неудалённая ошибка возвращается свёрнутой (решение владельца 20.11).
                            withAnimation { selectedLive = nil; model.dismissResult(d.display) }
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
                    } else if let f = faults.first(where: { $0.code.code == key }) {
                        liveFaultRow(f, vehicle: vehicle)
                    }
                }
            } header: {
                Label("Текущие ошибки", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    .textCase(nil)
            } footer: {
                Text("Двигатель сообщил во время мониторинга — без диагностики. Нажмите на ошибку: найти в интернете, игнорировать или удалить. Ошибки всех блоков — «Начать диагностику».")
            }
        }
    }

    /// Строка текущей ошибки двигателя с действиями по нажатию.
    @ViewBuilder
    private func liveFaultRow(_ f: ProbeModel.LiveEngineFault, vehicle: String) -> some View {
        // Удаляли и она снова появилась — оранжевая «появилась снова»; не удалилась — красная «не удалена».
        let last = model.lastLiveClear(f.code)
        let seen = f.firstSeen.formatted(date: .omitted, time: .shortened)
        let note: String = {
            if let last {
                let t = last.at.formatted(date: .omitted, time: .shortened)
                switch last.outcome {
                case .erased, .reappeared: return String(localized: "Двигатель · удаляли в \(t), появилась снова в \(seen)")
                case .failed: return String(localized: "Двигатель · пробовали удалить в \(t)")
                }
            }
            return f.pending ? String(localized: "Двигатель · замечена в \(seen), ещё не подтверждена")
                             : String(localized: "Двигатель · замечена в \(seen)")
        }()
        CodeRow(code: liveCode(f), ignored: false, selected: selectedLive == f.id, note: note,
                outcome: last.map { $0.outcome == .erased ? .reappeared($0.at) : $0.outcome },
                busy: model.clearing && model.clearingCodes.contains(f.code.code)) {
            withAnimation(.easeInOut(duration: 0.25)) { selectedLive = selectedLive == f.id ? nil : f.id }
        }
        if selectedLive == f.id {
            CodeActionsRow(model: model, code: liveCode(f), vehicle: vehicle,
                           blockName: ModuleCatalog.module(request: 0x7E0)?.name(russian: AppLanguage.isRussian),
                           showIgnore: true, onClear: { liveConfirmCode = f.code; liveConfirm = true }, engineWording: true)
        }
    }

    /// Текущая ошибка как код отчёта: «активна», если двигатель видит её сейчас (лампа горит или ещё не подтверждена).
    private func liveCode(_ f: ProbeModel.LiveEngineFault) -> DTC {
        DTC(code: f.code.code, failureType: nil, status: (f.pending || model.engineMIL) ? 0x09 : 0x08)
    }

    /// Игнорируемые ошибки этой машины — вернуть любую обратно.
    @ViewBuilder
    private var ignoredSection: some View {
        let list = model.ignoredCodes.sorted()
        if !list.isEmpty {
            Section {
                NavigationLink {
                    List {
                        Section {
                            ForEach(list, id: \.self) { code in
                                HStack {
                                    Text(verbatim: code).font(.body.monospaced().weight(.semibold))
                                    Spacer()
                                    Button("Показывать снова") { model.setIgnored(code, false) }
                                        .buttonStyle(.borderless)
                                }
                                .frame(minHeight: 44)
                                .listRowInsets(CardInset.rowInsets)
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                            }
                        } footer: {
                            Text("Для этой машины. Игнорируемые ошибки не включают оранжевый знак и не входят в красное число; в отчётах они остаются.")
                        }
                    }
                    .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
                    .navigationTitle("Игнорируемые ошибки")
                } label: {
                    LabeledContent("Игнорируемые ошибки", value: "\(list.count)")
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var connectionText: String {
        if model.errorScanRunning || model.connectedToCar {
            guard let rpm = model.rpm else { return String(localized: "На связи с машиной") }
            return rpm >= EngineStopDetector.stoppedBelowRPM
                ? String(localized: "На связи · двигатель работает")
                : String(localized: "На связи · двигатель заглушен")
        }
        if !model.running { return String(localized: "Нет связи · включите мониторинг") }
        return String(localized: "Нет связи · ждём подключения к машине")
    }

    // MARK: Запуск

    private var startSection: some View {
        Section {
            // Главное действие — как «Включить мониторинг» на главном экране: зелёная заливка, белый текст,
            // скругление 16, высота 52; недоступна — серая (решение владельца 20.11).
            let can = model.canScanErrors
            Button {
                model.startErrorScan()
            } label: {
                Label("Начать диагностику", systemImage: "stethoscope")
                    .font(.headline)
                    .foregroundStyle(can ? Color.white : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(can ? Color.green : Color(.tertiarySystemFill)))
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!can)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } footer: {
            Text(model.connectedToCar
                 ? "Все блоки машины, около минуты. Можно при работающем двигателе: ошибки только читаются."
                 : "Включите мониторинг и дождитесь подключения к машине (зажигание включено). На время диагностики мониторинг встанет на паузу и продолжится сам.")
                .padding(.top, 6)
        }
    }

    // MARK: Отчёты

    @ViewBuilder
    private var reportsSection: some View {
        Section {
            if model.reports.isEmpty {
                Text("Отчётов пока нет. Каждая диагностика сохраняется здесь, её можно отправить сервису.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
            ForEach(Array(model.reports.enumerated()), id: \.element.id) { i, r in
                NavigationLink(value: r.id) {
                    ReportRow(report: r, previous: i + 1 < model.reports.count ? model.reports[i + 1] : nil)
                }
                .swipeActions {
                    Button("Удалить", role: .destructive) { model.deleteReport(r.id) }
                }
            }
        } header: {
            Text("Отчёты")
        }
    }

    // MARK: Идёт диагностика

    private var checked: Int {
        model.errorScanModules.filter { $0.state != .waiting && $0.state != .checking }.count
    }

    private var progressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(checked)")
                            .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                            .contentTransition(.numericText())
                        Text("из \(model.errorScanModules.count) блоков")
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    // «Стоп» — как «Выключить мониторинг» на главном экране: нежно-розовая заливка, красные квадрат
                    // и надпись; высотой с бегущую цифру (решение владельца 20.11).
                    Button(role: .destructive) { model.stopErrorScan() } label: {
                        Label("Стоп", systemImage: "stop.fill")
                            .font(.headline)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 18)
                            .frame(minHeight: 52)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.red.opacity(0.12)))
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Остановить диагностику"))
                }
                ProgressView(value: Double(checked), total: Double(max(model.errorScanModules.count, 1)))
                if let cur = model.errorScanCurrent {
                    Text("Сейчас: \(cur)").font(.subheadline)
                }
                let found = model.errorScanModules.reduce(0) { $0 + $1.dtcs.count }
                let answered = model.errorScanModules.filter {
                    if case .responded = $0.state { return true }
                    if case .refused = $0.state { return true }
                    return false
                }.count
                Text("Найдено ошибок: \(found) · ответили блоков: \(answered)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
            .animation(.easeOut(duration: 0.2), value: checked)
        }
    }

    /// Список наполняется по ходу: блок появляется, только когда проверен (ответил или отказал) — без заготовок
    /// «ждёт / проверяется» (решение владельца 20.11). Какой блок проверяется сейчас — строка «Сейчас: …» выше.
    @ViewBuilder
    private var unitsSection: some View {
        let done = model.errorScanModules.filter {
            if case .responded = $0.state { return true }
            if case .refused = $0.state { return true }
            return false
        }
        if !done.isEmpty {
            Section {
                ForEach(done) { m in
                    HStack(spacing: 12) {
                        ScanStateIcon(m: m, ignored: model.ignoredCodes).frame(width: CardInset.badge)
                        Text(verbatim: m.info.name(russian: AppLanguage.isRussian))
                        Spacer()
                    }
                    .frame(minHeight: 36)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            } header: {
                Text("Проверенные блоки: \(done.count)")
            } footer: {
            Text("Блоки, которые не ответили, сюда не попадают: их нет на этой машине.")
            }
            .animation(.easeOut(duration: 0.2), value: done.count)
        }
    }
}

/// Строка отчёта в истории: высокая, кружок с числом ошибок или галочка, дата, коротко итог.
private struct ReportRow: View {
    let report: DiagnosticReport
    let previous: DiagnosticReport?

    var body: some View {
        HStack(spacing: 14) {
            CountBadge(count: report.currentCodeCount, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: ReportDate.title(report.date))
                    .font(.body.weight(.semibold))
                Text(verbatim: subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 8)
    }

    private var subtitle: String {
        var parts: [String] = []
        if report.express == true { parts.append(String(localized: "Экспресс: двигатель")) }
        let n = report.codeCount
        if report.clearAttempted {
            parts.append(OutcomeText.line(report))
        } else if n == 0 {
            parts.append(String(localized: "Ошибок нет · ответили блоков: \(report.answeredModules.count)"))
        } else {
            parts.append(String(localized: "Ошибок: \(n) · блоков с ошибками: \(report.modulesWithCodes.count)"))
        }
        if let c = report.changes(since: previous), c.new > 0 {
            parts.append(String(localized: "новых: \(c.new)"))
        }
        if report.reappearedCount > 0 { parts.append(String(localized: "появились снова: \(report.reappearedCount)")) }
        if report.interrupted { parts.append(String(localized: "неполная")) }
        return parts.joined(separator: " · ")
    }
}

/// Кружок: красный с числом ошибок или зелёная галочка.
struct CountBadge: View {
    let count: Int
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle().fill(count > 0 ? Color.red.opacity(0.14) : Color.green.opacity(0.14))
            if count > 0 {
                Text(verbatim: "\(count)")
                    .font(.system(size: size * 0.42, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.red)
            } else {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.green)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct ScanStateIcon: View {
    let m: ProbeModel.ModuleScanResult
    var ignored: Set<String> = []

    var body: some View {
        switch m.state {
        case .waiting:
            Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        case .checking:
            ProgressView()
        case .responded:
            if m.dtcs.isEmpty {
                Image(systemName: "checkmark.circle").foregroundStyle(.green)
            } else {
                let shown = m.dtcs.filter { !ignored.contains($0.code) }
                if shown.isEmpty {
                    Image(systemName: "eye.slash.circle").foregroundStyle(.secondary)
                } else {
                    CountBadge(count: shown.count, size: 24)
                }
            }
        case .refused:
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
        case .noResponse:
            Image(systemName: "minus.circle").foregroundStyle(.tertiary)
        }
    }
}

enum ReportDate {
    /// «Сегодня, 15:52» / «Вчера, 09:20» / «14 ноября, 09:20».
    static func title(_ d: Date) -> String {
        let cal = Calendar.current
        let time = d.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(d) { return String(localized: "Сегодня, \(time)") }
        if cal.isDateInYesterday(d) { return String(localized: "Вчера, \(time)") }
        let f = DateFormatter()
        f.locale = Locale(identifier: AppLanguage.isRussian ? "ru_RU" : "en_GB")
        f.setLocalizedDateFormatFromTemplate(cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "d MMMM" : "d MMMM yyyy")
        return f.string(from: d) + ", " + time
    }
}

// MARK: - Отчёт

/// Отчёт одной диагностики: итог, «Отправить отчёт PDF», блоки с ошибками (номер детали, коды, поиск, удаление),
/// «Удалить все ошибки», блоки без ошибок, показатели в момент проверки, заметка.
struct ReportView: View {
    @ObservedObject var model: ProbeModel
    let reportID: UUID
    @State private var share: ShareItem?
    @State private var confirm: ClearRequest?
    @State private var selectedCode: String?
    @State private var silentOpen = false

    private var report: DiagnosticReport? { model.report(reportID) }
    /// Удалять можно только из последнего отчёта: он отражает то, что сейчас в блоках.
    private var isLatest: Bool { model.latestFullReport?.id == reportID }

    var body: some View {
        Group {
            if let r = report {
                List {
                    Group {
                        summarySection(r)
                        Section {
                            Button {
                                if let url = ReportPDF.make(r, previous: model.previousReport(before: r.id)) {
                                    share = ShareItem(url: url)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "square.and.arrow.up")
                                    Text("Отправить отчёт PDF")
                                }
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 34)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                        }
                        if model.clearing {
                            Section {
                                HStack(spacing: 12) {
                                    ProgressView()
                                    Text("Удаляю: \(model.clearingCurrent ?? "")")
                                }
                                .padding(.vertical, 6)
                            }
                        }
                        blocksSection(r)
                        silentSection(r)
                        if !r.extraOBD.isEmpty {
                            Section {
                                ForEach(r.extraOBD, id: \.self) { d in
                                    let key = "OBD:\(d.display)"
                                    CodeRow(code: d, ignored: model.isIgnored(d), selected: selectedCode == key) { toggle(key) }
                                    if selectedCode == key {
                                        CodeActionsRow(model: model, code: d, vehicle: vehicleQuery(r), showIgnore: false)
                                    }
                                }
                            } header: {
                                Text("Двигатель и коробка, стандарт OBD")
                            }
                        }
                        moreSection(r)
                    }
                    .listRowInsets(CardInset.rowInsets)
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
                }
                .listStyle(.insetGrouped)
                .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
                // Скриншоты с Mac: `-selectCode` — первый блок с ошибками раскрыт, действия первой ошибки показаны.
                .onAppear {
                    guard ProcessInfo.processInfo.arguments.contains("-selectCode"),
                          let m = r.modulesWithCodes.first, let d = m.dtcs.first else { return }
                    selectedCode = "\(m.info.requestHex):\(d.display)"
                }
                .navigationTitle(Text(verbatim: ReportDate.title(r.date)))
                .navigationBarTitleDisplayMode(.inline)
                .sheet(item: $share) { ActivitySheet(items: [$0.url]) }
                .sheet(item: $confirm) { req in
                    ConfirmPanel(title: req.title,
                                 status: (model.clearConditionText, model.canClearCodes),
                                 message: String(localized: "Коды: \(req.codes.joined(separator: ", ")). Удаляются коды и стоп-кадры; неисправность это не устраняет. Коды остаются в этом отчёте."),
                                 actions: clearActions(req),
                                 close: { confirm = nil })
                }
            } else {
                Text("Отчёт удалён").foregroundStyle(.secondary)
            }
        }
    }

    private func summarySection(_ r: DiagnosticReport) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if r.clearAttempted {
                    // После удаления — сколько осталось сейчас; ниже итог: было · удалено · вернулись · не удалены.
                    if r.currentCodeCount == 0 {
                        Label("Все ошибки удалены", systemImage: "checkmark.circle.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "\(r.currentCodeCount)")
                                .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.red)
                            Text("ошибок осталось").font(.headline)
                        }
                    }
                    Text(verbatim: OutcomeText.line(r))
                        .font(.subheadline)
                } else if r.codeCount == 0 {
                    Label("Ошибок нет", systemImage: "checkmark.circle.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(r.codeCount)")
                            .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.red)
                        Text("ошибок · блоков с ошибками: \(r.modulesWithCodes.count)")
                            .font(.headline)
                    }
                }
                Text(verbatim: summaryLine(r))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            // Машина — как в шапке отчёта E-Diag: марка, модель, год, VIN.
            let info = VINDecoder.decode(r.vin)
            let ru = AppLanguage.isRussian
            if let make = info?.make { LabeledContent("Марка") { Text(verbatim: make) } }
            if let m = info?.modelLine { LabeledContent("Модель") { Text(verbatim: m) } }
            if let y = info?.modelYear { LabeledContent("Модельный год") { Text(verbatim: String(y)) } }
            if let e = ru ? info?.engineRU : info?.engineEN { LabeledContent("Двигатель") { Text(verbatim: e) } }
            if let t = ru ? info?.transmissionRU : info?.transmissionEN { LabeledContent("Коробка") { Text(verbatim: t) } }
            if let b = ru ? info?.bodyRU : info?.bodyEN { LabeledContent("Кузов") { Text(verbatim: b) } }
            if let pl = (ru ? info?.plantRU : info?.plantEN) ?? (ru ? info?.countryRU : info?.countryEN) {
                LabeledContent("Завод") { Text(verbatim: pl) }
            }
            LabeledContent("VIN") {
                HStack(spacing: 6) {
                    Text(verbatim: r.vin ?? String(localized: "не прочитан"))
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                    if let vin = r.vin { CopyButton(text: vin) }
                }
            }
        }
    }

    private func summaryLine(_ r: DiagnosticReport) -> String {
        var s = String(localized: "Ответили блоков: \(r.answeredModules.count)")
        if let c = r.changes(since: model.previousReport(before: r.id)) {
            s += " · " + String(localized: "с прошлой проверки: новых \(c.new), ушло \(c.gone)")
        }
        if r.reappearedCount > 0 { s += " · " + String(localized: "появились снова после удаления: \(r.reappearedCount)") }
        if r.interrupted { s += " · " + String(localized: "проверку остановили до конца") }
        return s
    }

    /// Марка и модель из VIN для поиска кода в интернете: «Land Rover Range Rover Sport L494». Без самого VIN.
    private func vehicleQuery(_ r: DiagnosticReport) -> String {
        guard let i = VINDecoder.decode(r.vin) else { return "Land Rover" }
        return [i.make, i.model, i.platform].compactMap { $0 }.joined(separator: " ")
    }

    /// Блоки отчёта (решение владельца 20.11): каждый блок с ошибками — своя карточка, раскрытая сразу:
    /// название, под ним коды (нажатие на код — действия). Блоки без ошибок — простым списком. Номера деталей и
    /// программ в приложении не показываются — только в PDF и только у блоков с ошибками.
    @ViewBuilder
    private func blocksSection(_ r: DiagnosticReport) -> some View {
        let withCodes = r.modulesWithCodes
        ForEach(Array(withCodes.enumerated()), id: \.element.id) { i, m in
            Section {
                blockLabel(m, showCodes: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                moduleDetails(m, report: r)
            } header: {
                if i == 0 { Text("Блоки с ошибками: \(withCodes.count)") }
            }
        }
        // «Удалить все ошибки» — сразу после блоков с ошибками, настоящей кнопкой (решение владельца 20.11).
        if let res = model.clearResult, res.scope == .all, !model.clearing, isLatest {
            Section {
                ClearResultView(result: res) { withAnimation { model.clearResult = nil } }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        } else if isLatest && r.modulesToClear.count > 1 {
            Section {
                ClearCodesButton(model: model, title: String(localized: "Удалить все ошибки")) {
                    confirm = ClearRequest(modules: r.modulesToClear.map(\.info.request),
                                           title: String(localized: "Удалить все ошибки?"),
                                           codes: r.modulesToClear.flatMap(\.dtcs).map(\.display))
                }
                .accessibilityIdentifier("report.deleteAll")
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Блоков с ошибками: \(r.modulesToClear.count). Удаляются по очереди, затем повторное чтение. Коды остаются в отчёте.")
                    let ok = model.canClearCodes
                    Label(model.clearConditionText, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(ok ? Color.green : Color.orange)
                }
                .padding(.top, 6)
            }
        }
        let clean = r.cleanModules
        if !clean.isEmpty {
            Section {
                ForEach(clean) { m in blockLabel(m, showCodes: true) }
            } header: {
                Text("Без ошибок: \(clean.count)")
            }
        }
    }

    /// Строка блока: значок (число ошибок / галочка / «скрыто»), название; `showCodes` — коды строкой под названием
    /// (у блоков с ошибками коды и так перечислены ниже — там подпись только о удалении).
    private func blockLabel(_ m: DiagnosticReport.Module, showCodes: Bool) -> some View {
        HStack(spacing: 12) {
            // Сейчас в блоке — все коды, кроме удалённых (вернувшиеся и не удалённые остаются). Игнорируемые — серым.
            let now = m.dtcs.filter { m.clearOutcome($0) != .erased }
            let clearedClean = !m.dtcs.isEmpty && now.isEmpty
            let shown = now.filter { !model.isIgnored($0) }
            let hidden = now.filter { model.isIgnored($0) }
            Group {
                if m.dtcs.isEmpty || clearedClean {
                    Image(systemName: m.refusal == nil ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(m.refusal == nil ? Color.green : Color.orange)
                } else if shown.isEmpty {
                    // Все ошибки блока игнорируются — не красный, а серый «скрыто».
                    Image(systemName: "eye.slash.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else {
                    CountBadge(count: shown.count, size: CardInset.badge)
                }
            }
            .frame(width: CardInset.badge)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: m.info.name(russian: AppLanguage.isRussian))
                    .foregroundStyle(.primary)
                if model.clearing && model.clearingCurrent == m.info.name(russian: AppLanguage.isRussian) {
                    // Этот блок удаляется прямо сейчас.
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Удаляю…")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                } else if !showCodes && !m.dtcs.isEmpty {
                    let c = m.outcomeCounts
                    if c.erased + c.failed > 0 {
                        Text(verbatim: OutcomeText.blockLine(m))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if m.singleClearUnsupported == true {
                        Label("Удаляет только все ошибки сразу", systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                } else if !hidden.isEmpty && !clearedClean {
                    // Видимые коды красным, игнорируемые — серым со значком «скрыто».
                    (Text(verbatim: shown.map(\.display).joined(separator: ", ") + (shown.isEmpty ? "" : "  "))
                        .foregroundColor(.red)
                     + Text(Image(systemName: "eye.slash")).foregroundColor(.secondary)
                     + Text(verbatim: " " + hidden.map(\.display).joined(separator: ", ")).foregroundColor(.secondary))
                        .font(.subheadline)
                        .lineLimit(1)
                } else {
                    Text(verbatim: rowSubtitle(m))
                        .font(.subheadline)
                        .foregroundStyle(m.dtcs.isEmpty || clearedClean ? Color.secondary : Color.red)
                        .lineLimit(1)
                }
            }
        }
        .frame(minHeight: 44)
    }

    private func rowSubtitle(_ m: DiagnosticReport.Module) -> String {
        if m.dtcs.isEmpty {
            return m.refusal == nil ? String(localized: "Ошибок нет") : String(localized: "Ответил отказом")
        }
        return m.dtcs.map(\.display).joined(separator: ", ")
    }

    @ViewBuilder
    private func moduleDetails(_ m: DiagnosticReport.Module, report r: DiagnosticReport) -> some View {
        if let nrc = m.refusal {
            Text("Блок ответил отказом (код \(String(format: "%02X", nrc)))").font(.footnote).foregroundStyle(.orange)
        }
        // Удалять есть что, пока в блоке остались неудалённые коды; удалённый код повторно не удаляется.
        let remaining = m.dtcs.filter { m.clearOutcome($0) != .erased }
        let canClearBlock = isLatest && !remaining.isEmpty
        ForEach(m.dtcs, id: \.self) { d in
            let key = "\(m.info.requestHex):\(d.display)"
            let outcome = m.clearOutcome(d)
            // Только что удаляли этот код — итог на его месте (рамка), «Понятно» — снова обычная строка с меткой.
            if let res = model.clearResult, res.scope == .module(m.info.request), !model.clearing, isLatest,
               res.codes.contains(d.display), !model.resultDismissed.contains(d.display), let outcome {
                InlineClearResult(code: d, outcome: outcome, time: m.clearedAt) {
                    withAnimation { selectedCode = nil; model.dismissResult(d.display) }
                }
                    .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            } else {
            CodeRow(code: d, ignored: model.isIgnored(d), selected: selectedCode == key,
                    outcome: outcome, outcomeTime: m.clearedAt,
                    busy: isLatest && model.clearing && model.clearingCodes.contains(d.display)) { toggle(key) }
            if selectedCode == key {
                let blockName = m.info.name(russian: AppLanguage.isRussian)
                // По одной — если блок это умеет; иначе сразу «все ошибки блока».
                let one = d.udsNumber != nil && m.singleClearUnsupported != true
                // «Появилась снова» — владелец решает сам: скрыть (как у текущих ошибок двигателя) или к сервису.
                let reappeared: Bool = { if case .reappeared? = outcome { return true } else { return false } }()
                CodeActionsRow(model: model, code: d, vehicle: vehicleQuery(r), blockName: blockName, showIgnore: reappeared,
                               onClear: canClearBlock && outcome != .erased ? {
                                   confirm = one
                                       ? ClearRequest(modules: [m.info.request], title: String(localized: "Удалить ошибку \(d.display)?"),
                                                      codes: [d.display], single: d, blockCount: remaining.count)
                                       : ClearRequest(modules: [m.info.request], title: String(localized: "Удалить ошибки блока «\(blockName)»?"),
                                                      codes: remaining.map(\.display))
                               } : nil)
            }
            }
        }
    }

    /// Кнопки удаления: одна ошибка — «Только эту ошибку» и, если в блоке их больше, «Все ошибки блока (N)»;
    /// блок или все блоки — «Удалить».
    private func clearActions(_ req: ClearRequest) -> [ConfirmAction] {
        if let d = req.single, let m = req.modules.first {
            var list = [ConfirmAction(title: String(localized: "Только эту ошибку")) { model.clearSingleCode(module: m, code: d) }]
            if req.blockCount > 1 {
                list.append(ConfirmAction(title: String(localized: "Все ошибки блока (\(req.blockCount))")) { model.clearCodes(modules: req.modules) })
            }
            return list
        }
        return [ConfirmAction(title: String(localized: "Удалить")) { model.clearCodes(modules: req.modules) }]
    }

    private func toggle(_ key: String) {
        withAnimation(.easeInOut(duration: 0.25)) { selectedCode = selectedCode == key ? nil : key }
    }

    /// Адреса из списка, которые не ответили: такого блока на этой машине нет. Свёрнуто.
    @ViewBuilder
    private func silentSection(_ r: DiagnosticReport) -> some View {
        let answered = Set(r.answeredModules.map(\.info.request))
        let silent = ModuleCatalog.all.filter { !answered.contains($0.request) }
        if !r.interrupted && !silent.isEmpty {
            Section {
                HStack(spacing: 0) {
                    DisclosureChevron(expanded: silentOpen)
                    Text("Не ответили: \(silent.count)").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { silentOpen.toggle() } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(silentOpen ? Text("раскрыт") : Text("свёрнут"))
                if silentOpen {
                    ForEach(silent) { info in
                        Text(verbatim: info.name(russian: AppLanguage.isRussian))
                            .foregroundStyle(.secondary)
                            .padding(.leading, CardInset.chevronColumn)
                    }
                }
            } footer: {
                Text("Список адресов — общий для Land Rover и Jaguar: блоки, которых нет на этой машине, не ответят.")
            }
        }
    }

    private func moreSection(_ r: DiagnosticReport) -> some View {
        Section {
            NavigationLink {
                SnapshotView(s: r.snapshot)
            } label: {
                Text("Показатели в момент проверки")
            }
            .frame(minHeight: 44)
            NavigationLink {
                NoteEditor(model: model, reportID: r.id, text: r.note)
            } label: {
                LabeledContent("Заметка к отчёту", value: r.note.isEmpty ? String(localized: "нет") : r.note)
                    .lineLimit(1)
            }
            .frame(minHeight: 44)
        }
    }
}

private struct ClearRequest: Identifiable {
    let id = UUID()
    let modules: [UInt16]
    let title: String
    let codes: [String]
    /// Удалить только эту ошибку (иначе — все ошибки блоков из `modules`); тогда в окне есть и «все ошибки блока».
    var single: DTC? = nil
    var blockCount = 0
}

private struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// Код ошибки: код, расшифровка, состояние (ⓘ — что значит). Нажатие на строку раскрывает действия под ней
/// (`CodeActionsRow`): найти в интернете, скопировать, игнорировать, удалить.
private struct CodeRow: View {
    let code: DTC
    var ignored = false
    var selected = false
    var note: String? = nil
    /// Что стало с кодом после удаления: метка вместо состояния и строка-пояснение под названием.
    var outcome: ClearOutcome? = nil
    var outcomeTime: Date? = nil
    /// Этот код удаляется прямо сейчас — вместо метки «Удаляю…» с индикатором.
    var busy = false
    let onTap: () -> Void
    @State private var showStatusInfo = false

    private var meaning: String? { code.failureType.flatMap { FailureType.text($0, russian: AppLanguage.isRussian) } }
    /// Полное название кода на языке приложения (стандартные коды SAE); у заводских кодов JLR — нет.
    private var title: String? { DTCDescriptions.text(code.code, russian: AppLanguage.isRussian) }

    /// Два состояния (решение владельца 20.11): «активна» — блок видит неисправность сейчас (testFailed);
    /// всё остальное (подтверждена, ожидает подтверждения, архив) — «сохранена».
    private var state: (String, Color)? {
        guard code.status != nil else { return nil }
        return code.isActive ? (String(localized: "активна"), .red) : (String(localized: "сохранена"), .secondary)
    }

    var body: some View {
        // Как у VIN: стрелка слева (вправо — закрыто, вниз — раскрыто), код, состояние в правом углу.
        // Ниже, ровно под кодом, на всю ширину — название, тип неисправности, пометки.
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                DisclosureChevron(expanded: selected)
                Text(verbatim: code.display).font(.body.monospaced().weight(.semibold))
                Spacer(minLength: 8)
                if busy {
                    Chip(color: .secondary) {
                        HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Удаляю…") }
                    }
                } else if let outcome {
                    // Удалена — зелёная, вернулась — оранжевая, не удалена — красная (решение владельца 20.11).
                    let o = OutcomeText.chip(outcome, time: outcomeTime)
                    Chip(color: o.color) {
                        HStack(spacing: 3) {
                            Image(systemName: o.icon).imageScale(.small)
                            Text(verbatim: o.text)
                        }
                    }
                } else if let (t, c) = state {
                    // Нажатие на состояние — что оно значит (как ⓘ у норм на главном экране).
                    Button { showStatusInfo = true } label: {
                        Chip(color: c) {
                            HStack(spacing: 3) {
                                Text(verbatim: t)
                                Image(systemName: "info.circle").imageScale(.small)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityHint(Text("Что означает состояние ошибки"))
                    .popover(isPresented: $showStatusInfo) {
                        DTCStatusInfo(code: code)
                            .presentationCompactAdaptation(.popover)
                    }
                }
            }
            Group {
            if let title {
                Text(verbatim: title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let meaning {
                Text(verbatim: meaning.prefix(1).uppercased() + meaning.dropFirst())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let note {
                Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary)
            }
            if let outcome, let why = OutcomeText.explanation(outcome) {
                Text(verbatim: why)
                    .font(.subheadline)
                    .foregroundStyle(OutcomeText.color(outcome))
            }
            if ignored {
                Chip(color: .secondary) { Label("Игнорируется", systemImage: "eye.slash") }
                    .padding(.top, 2)
            }
            }
            .padding(.leading, CardInset.chevronColumn)   // под кодом, ровно после стрелки (как строка модели под VIN)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("Действия с ошибкой"))
    }
}

/// Действия с ошибкой — появляются под ней по нажатию, одинаково везде: «Найти» (код + модель из VIN),
/// «Копировать», «Игнорировать» (только у текущих ошибок двигателя) и «Удалить»: эту ошибку или все ошибки блока
/// (у текущих ошибок двигателя — все ошибки двигателя). Под кнопками — условие удаления.
private struct CodeActionsRow: View {
    @ObservedObject var model: ProbeModel
    let code: DTC
    let vehicle: String
    /// Блок, в котором ошибка, — для полной строки при копировании.
    var blockName: String? = nil
    var showIgnore = false
    /// «Удалить» — окно подтверждения (там и выбор «эту / весь блок»). Кнопка нажимается, только когда двигатель
    /// заглушен, а зажигание включено (решение владельца 20.11): иначе она серая, а под плитками — что сделать;
    /// как только условие выполнено, кнопка сама становится красной, подсказка — зелёной.
    var onClear: (() -> Void)? = nil
    var engineWording = false

    private var searchURL: URL? {
        var c = URLComponents(string: "https://www.google.com/search")
        c?.queryItems = [URLQueryItem(name: "q", value: "\(code.display) \(vehicle)")]
        return c?.url
    }

    var body: some View {
        let ignored = model.isIgnored(code)
        let hasClear = onClear != nil
        VStack(alignment: .leading, spacing: 8) {
            // Ряд действий: цветные плитки одного размера, только значки (подписи — для VoiceOver).
            HStack(spacing: 8) {
                if let url = searchURL {
                    Link(destination: url) { tile("magnifyingglass", .blue) }
                        .accessibilityLabel(Text("Найти в интернете"))
                }
                Button { UIPasteboard.general.string = copyText } label: { tile("doc.on.doc", .teal) }
                    .accessibilityLabel(Text("Скопировать код"))
                if showIgnore {
                    // Колокольчик зачёркнут — «не сигналить об этой ошибке»: она перестанет включать оранжевый «!».
                    Button { model.setIgnored(code.code, !ignored) } label: {
                        tile(ignored ? "bell" : "bell.slash", ignored ? .indigo : .gray)
                    }
                    .accessibilityLabel(ignored ? Text("Показывать снова") : Text("Игнорировать для этой машины"))
                }
                if let onClear {
                    let can = model.canClearCodes && !model.clearing
                    Button { onClear() } label: {
                        // Идёт удаление — вместо ластика крутилка, плитка серая.
                        if model.clearing {
                            ProgressView()
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(.systemGray3), lineWidth: 1.5))
                        } else {
                            tile("eraser", can ? .red : Color(.systemGray3))
                        }
                    }
                        .disabled(!can)
                        .accessibilityLabel(engineWording ? Text("Удалить ошибки двигателя") : Text("Удалить"))
                        .accessibilityIdentifier("tile.delete")
                        .accessibilityHint(Text(verbatim: model.clearConditionText))
                }
            }
            .buttonStyle(.borderless)
            if hasClear {
                let ok = model.canClearCodes
                Label(model.clearConditionText, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(ok ? Color.green : Color.orange)
                    .animation(.easeOut(duration: 0.2), value: ok)
                    .accessibilityHidden(true)
            }
            if showIgnore && ignored {
                Text("Не включает оранжевый знак и не входит в красное число для этой машины.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .padding(.leading, CardInset.chevronColumn)   // плитки — ровно под текстом ошибки
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + CardInset.chevronColumn }   // линия — от края плиток, а не от текста подсказки
        .transition(.opacity)
    }

    /// Что копируется (решение владельца 20.11): строка целиком — код, название, тип неисправности, блок, состояние:
    /// «U3003-16 — Напряжение аккумуляторной батареи (напряжение ниже порога), Блок кузова и шлюз (BCM/GWM), сохранена».
    private var copyText: String {
        let ru = AppLanguage.isRussian
        var line = code.display
        let title = DTCDescriptions.text(code.code, russian: ru)
        let type = code.failureType.flatMap { FailureType.text($0, russian: ru) }
        switch (title, type) {
        case let (t?, ty?): line += " — \(t) (\(ty))"
        case let (t?, nil): line += " — \(t)"
        case let (nil, ty?): line += " — " + ty.prefix(1).uppercased() + ty.dropFirst()
        default: break
        }
        if let blockName { line += ", " + blockName }
        if code.status != nil {
            line += ", " + (code.isActive ? String(localized: "активна") : String(localized: "сохранена"))
        }
        return line
    }

    /// Плитка действия: белый фон, цветная рамка и контурный значок того же цвета — спокойно, без заливки.
    private func tile(_ icon: String, _ color: Color) -> some View {
        Image(systemName: icon)
            .font(.system(size: 19, weight: .regular))
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.systemBackground)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

}

private struct SnapshotView: View {
    let s: DiagnosticReport.Snapshot

    var body: some View {
        List {
            Group {
            row("Сажа", s.sootGrams.map { String(format: "%.1f г", locale: .current, $0) })
            row("Заполнение", s.fillPercent.map { String(format: "%.0f %%", locale: .current, $0) })
            row("Регенерация", s.regen)
            row("Температура выхлопа", s.exhaustMaxC.map { String(format: "%.0f °C", locale: .current, $0) })
            row("Перепад на фильтре", s.deltaKPa.map { String(format: "%.1f кПа", locale: .current, $0) })
            row("Масло", s.oilC.map { String(format: "%.0f °C", locale: .current, $0) })
            row("ОЖ", s.coolantC.map { String(format: "%.0f °C", locale: .current, $0) })
            row("АКПП", s.atfC.map { String(format: "%.0f °C", locale: .current, $0) })
            row("Бортсеть", s.boardVolts.map { String(format: "%.1f В", locale: .current, $0) })
            row("Обороты", s.rpm.map { String(format: "%.0f", locale: .current, $0) })
            }
            .listRowInsets(CardInset.rowInsets)
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        }
        .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
        .navigationTitle("Показатели")
    }

    private func row(_ k: LocalizedStringKey, _ v: String?) -> some View {
        LabeledContent(k) { Text(verbatim: v ?? "—") }
    }
}

private struct NoteEditor: View {
    @ObservedObject var model: ProbeModel
    let reportID: UUID
    @State var text: String

    var body: some View {
        Form {
            TextField("Например: после замены датчика давления", text: $text, axis: .vertical)
                .lineLimit(3...10)
                .listRowInsets(CardInset.rowInsets)
                .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        }
        .contentMargins(.horizontal, CardInset.margin, for: .scrollContent)
        .navigationTitle("Заметка")
        .onDisappear { model.setNote(text.trimmingCharacters(in: .whitespacesAndNewlines), report: reportID) }
    }
}

/// Системное окно «Поделиться» для файла PDF.
private struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}


/// Строка под VIN: «Land Rover Range Rover Sport (L494) · 2017» (остальное — в расшифровке по знакам).
enum VehicleText {
    static func line(_ i: VINInfo?) -> String? {
        guard let i else { return nil }
        let name = [i.make, i.modelLine].compactMap { $0 }.joined(separator: " ")
        let parts = [name.isEmpty ? nil : name, i.modelYear.map(String.init)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Кнопка «Скопировать» (VIN для заказа запчастей): по нажатию — в буфер обмена и галочка на секунду.
struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(copied ? Color.green : Color.accentColor)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Скопировано" : "Скопировать VIN")
    }
}

/// Расшифровка VIN по знакам — один плотный блок без отдельных строк списка: слева знаки моноширинным,
/// справа «что это: значение» в одну строку. Без значения — только подпись (контрольный знак, серийный номер).
private struct VINBreakdown: View {
    let parts: [VINPart]

    var body: some View {
        let ru = AppLanguage.isRussian
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 2) {
            ForEach(parts) { p in
                GridRow {
                    Text(verbatim: p.chars)
                        .font(.footnote.monospaced().weight(.semibold))
                    line(label: ru ? p.labelRU : p.labelEN, value: ru ? p.valueRU : p.valueEN)
                        .font(.footnote)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func line(label: String, value: String?) -> Text {
        guard let value else { return Text(verbatim: label).foregroundColor(.secondary) }
        return Text(verbatim: label + "  ").foregroundColor(.secondary) + Text(verbatim: value)
    }
}

/// Что значат состояния ошибки — два, как договорились с владельцем: «активна» и «сохранена».
private struct DTCStatusInfo: View {
    let code: DTC

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Состояние ошибки").font(.headline)
            row(on: code.isActive, title: "Активна", text: "Неисправность есть прямо сейчас: блок видит её при последней самопроверке.")
            row(on: !code.isActive, title: "Сохранена", text: "Неисправность была и записана в память блока, но сейчас не проявляется.")
            if code.lampRequested {
                Label("Блок просит зажечь предупреждение на приборной панели.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
    }

    private func row(on: Bool, title: LocalizedStringKey, text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Кнопка удаления — одинаковая у блока, «Удалить все» и текущих ошибок: что делает, что удаляется и условие
/// «Удалить все ошибки» — кнопка из общего семейства, как «Выключить мониторинг»: бледно-розовая заливка, красные
/// ластик и надпись, высота 52, скругление 16. Пока двигатель не заглушен при включённом зажигании (или идёт
/// удаление) — серая и не нажимается; условие и что произойдёт — подписью под кнопкой.
private struct ClearCodesButton: View {
    @ObservedObject var model: ProbeModel
    let title: String
    let action: () -> Void

    var body: some View {
        let can = model.canClearCodes && !model.clearing
        Button(role: .destructive, action: action) {
            Group {
                if model.clearing {
                    // Идёт удаление — «Удаляю…» с крутилкой, кнопка серая (решение владельца 20.11).
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Удаляю…")
                    }
                } else {
                    Label { Text(verbatim: title) } icon: { Image(systemName: "eraser") }
                }
            }
                .font(.headline)
                .foregroundStyle(can ? Color.red : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(can ? Color.red.opacity(0.12) : Color(.tertiarySystemFill)))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!can)
        .accessibilityHint(Text(verbatim: model.clearConditionText))
    }
}

/// Поля карточек — как на главном экране (решение владельца 20.11): карточка в 16 pt от края экрана,
/// текст в 14 pt от края карточки (у iOS по умолчанию 20 и 20 — слева было много пустого места).
enum CardInset {
    static let margin: CGFloat = 16
    static let row: CGFloat = 14
    /// Вставки строк: по бокам — `row`, сверху и снизу — как у iOS (11).
    static let rowInsets = EdgeInsets(top: 11, leading: row, bottom: 11, trailing: row)
    /// Ширина стрелки раскрытия с промежутком: текст под строкой со стрелкой начинается ровно после неё.
    static let chevronColumn: CGFloat = 14
    /// Значок блока (число ошибок / галочка) — одна ширина в списке блоков во время диагностики и в отчёте.
    static let badge: CGFloat = 32
}

/// Стрелка раскрытия — одна на всё приложение: слева от заголовка, вправо — закрыто, вниз — раскрыто
/// (VIN, ошибки, блоки отчёта). Стрелка справа без поворота — переход на другой экран (системная).
struct DisclosureChevron: View {
    let expanded: Bool
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .frame(width: CardInset.chevronColumn - 3, alignment: .leading)
            .padding(.trailing, 3)
            .accessibilityHidden(true)
    }
}

/// Метка-капсула: состояние ошибки, «Игнорируется» — один размер и вид везде.
struct Chip<Content: View>: View {
    let color: Color
    @ViewBuilder let content: Content
    var body: some View {
        content
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.12)))
    }
}

/// Действие в панели подтверждения.
struct ConfirmAction: Identifiable {
    /// По названию, а не новый UUID: панель перерисовывается при каждом ответе машины, и с новым id кнопка
    /// пересоздавалась прямо под пальцем — нажатие терялось «через раз» (найдено владельцем 20.11).
    var id: String { title }
    let title: String
    let run: () -> Void
}

/// Подтверждение — одна панель снизу на всю ширину для всего приложения (решение владельца 20.11): выключение
/// мониторинга и удаление ошибок. Заголовок, у удаления — проверенное состояние машины (зелёным — можно,
/// оранжевым — что сделать; пока нельзя, кнопки действия серые), пояснение; кнопки — невысокие, только текст:
/// первое действие на всю ширину, если их два, ниже в ряд «Отмена» и последнее действие.
struct ConfirmPanel: View {
    let title: String
    var status: (text: String, ok: Bool)? = nil
    let message: String
    let actions: [ConfirmAction]
    /// Закрыть именно эту панель (сбросить то, что её открыло); без него — системное `dismiss`.
    var close: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var height: CGFloat = 220
    /// Действие срабатывает один раз: повторное нажатие, пока панель уходит, ничего не запускает.
    @State private var fired = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title).font(.headline)
                if let status {
                    Label(status.text, systemImage: status.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(status.ok ? Color.green : Color.orange)
                }
                Text(verbatim: message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let enabled = status?.ok ?? true
            if actions.count > 1 {
                ForEach(actions.dropLast()) { a in
                    panelButton(a.title, destructive: true, enabled: enabled && !fired) { fire(a) }
                        .accessibilityIdentifier("panel.first")
                }
            }
            HStack(spacing: 8) {
                panelButton(String(localized: "Отмена"), destructive: false, enabled: true) { closePanel() }
                if let last = actions.last {
                    panelButton(last.title, destructive: true, enabled: enabled && !fired) { fire(last) }
                        .accessibilityIdentifier("panel.last")
                }
            }
        }
        .padding(.horizontal, CardInset.margin)
        .padding(.top, 22)
        .padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
    }

    private func fire(_ a: ConfirmAction) {
        guard !fired else { return }
        fired = true
        closePanel()
        // Действие — после того как панель закрылась: изменения во время закрытия панели закрывали весь экран
        // «Диагностика» (найдено владельцем 20.11).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { a.run() }
    }

    private func closePanel() {
        if let close { close() } else { dismiss() }
    }

    /// Кнопка панели: высота 44, скругление 12, только текст. Действие — бледно-розовая с красной надписью
    /// (как «Выключить мониторинг»), «Отмена» — серая; недоступное действие — серое.
    private func panelButton(_ title: String, destructive: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(!enabled ? Color.secondary : destructive ? Color.red : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(!enabled ? Color(.tertiarySystemFill) : destructive ? Color.red.opacity(0.12) : Color(.tertiarySystemFill)))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// Тексты исходов удаления — одинаковые в отчёте, списке отчётов и окне итога.
enum OutcomeText {
    /// «Было: 8 · удалено: 5 · вернулись: 1 · не удалены: 2».
    static func line(_ r: DiagnosticReport) -> String {
        var parts = [String(localized: "Было: \(r.codeCount)"), String(localized: "удалено: \(r.erasedCount)")]
        if r.failedCount > 0 { parts.append(String(localized: "не удалены: \(r.failedCount)")) }
        return parts.joined(separator: " · ")
    }

    /// Итог блока: «Удалено 1 из 3 · вернулась 1 · не удалена 1».
    static func blockLine(_ m: DiagnosticReport.Module) -> String {
        let c = m.outcomeCounts
        var parts = [String(localized: "Удалено \(c.erased) из \(m.dtcs.count)")]
        if c.failed > 0 { parts.append(String(localized: "не удалены: \(c.failed)")) }
        return parts.joined(separator: " · ")
    }

    static func chip(_ o: ClearOutcome, time: Date?) -> (text: String, icon: String, color: Color) {
        switch o {
        case .erased:
            let t = time.map { " " + $0.formatted(date: .omitted, time: .shortened) } ?? ""
            return (String(localized: "удалена") + t, "checkmark", .green)
        case .failed: return (String(localized: "не удалена"), "xmark", .red)
        case .reappeared: return (String(localized: "появилась снова"), "arrow.counterclockwise", .orange)
        }
    }

    static func explanation(_ o: ClearOutcome) -> String? {
        switch o {
        case .erased: return nil
        case .failed(let f):
            let r = ClearFailureText.reason(f)
            return r.prefix(1).uppercased() + r.dropFirst()
        case .reappeared(let at):
            return String(localized: "Удаляли \(at.formatted(date: .abbreviated, time: .shortened)) — появилась снова. Можно скрыть или показать сервису")
        }
    }

    static func color(_ o: ClearOutcome) -> Color {
        switch o {
        case .erased: return .green
        case .failed: return .red
        case .reappeared: return .orange
        }
    }
}

/// Итог удаления — на месте того, что удаляли, в рамке: зелёной — всё удалено, красной — что-то не удалено
/// (решение владельца 20.11). «Понятно» — снова видны ошибки с их метками.
struct ClearResultView: View {
    let result: ProbeModel.ClearResult
    let onDone: () -> Void

    var body: some View {
        let color: Color = result.ok ? .green : .red
        VStack(alignment: .leading, spacing: 10) {
            Label(result.ok ? String(localized: "Удалено") : String(localized: "Удалить не удалось"),
                  systemImage: result.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.headline)
                .foregroundStyle(color)
            Text(verbatim: result.text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            // «Понятно» — как плитки действий: белый фон, контур и надпись цвета итога (решение владельца 20.11).
            Button(action: onDone) {
                Text("Понятно")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.systemBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color, lineWidth: 1.5))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("result.done")
        }
        .padding(CardInset.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(color, lineWidth: 1.5))
        .padding(1)   // рамка не обрезается краем строки списка
    }
}


/// Итог удаления одной ошибки — на месте её строки (решение владельца 20.11): код, название, метка, причина и
/// «Понятно» в рамке цвета итога (удалена — зелёная, не удалена — красная, появилась снова — оранжевая), белый фон.
struct InlineClearResult: View {
    let code: DTC
    let outcome: ClearOutcome
    let time: Date?
    let onDone: () -> Void

    var body: some View {
        let color = OutcomeText.color(outcome)
        let chip = OutcomeText.chip(outcome, time: time)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: code.display).font(.body.monospaced().weight(.semibold))
                Spacer(minLength: 8)
                Chip(color: color) {
                    HStack(spacing: 3) { Image(systemName: chip.icon).imageScale(.small); Text(verbatim: chip.text) }
                }
            }
            if let t = DTCDescriptions.text(code.code, russian: AppLanguage.isRussian) {
                Text(verbatim: t).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            if let why = OutcomeText.explanation(outcome) {
                Text(verbatim: why).font(.subheadline).foregroundStyle(color)
            }
            Button(action: onDone) {
                Text("Понятно")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.systemBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color, lineWidth: 1.5))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            .accessibilityIdentifier("result.done")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.systemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(color, lineWidth: 1.5))
    }
}
