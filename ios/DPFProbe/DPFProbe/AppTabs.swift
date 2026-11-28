import SwiftUI

/// Нижнее меню приложения (решение владельца 21.11.2026, «Поездки» — 22.11.2026): DPF · Поездки · Состояние · Ошибки.
/// «Состояние» отключается в настройках (тогда внизу только DPF и «Ошибки»).
/// Меню закреплено внизу всегда; число текущих ошибок — красный кружок на вкладке «Ошибки»
/// (значка двигателя в шапке больше нет).
struct AppTabs: View {
    @ObservedObject var model: ProbeModel
    /// Скриншоты с Mac: `-openDiagnostics` — сразу вкладка «Ошибки», `-openState` — «Состояние».
    @State private var tab: AppTab = {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-openDiagnostics") { return .errors }
        if args.contains("-openState") { return .state }
        if args.contains("-openTrips") { return .trips }
        return .dpf
    }()

    enum AppTab: Hashable { case dpf, trips, state, errors }

    var body: some View {
        TabView(selection: $tab) {
            ContentView(model: model)
                .tabItem { Label("DPF", systemImage: "aqi.medium") }
                .tag(AppTab.dpf)
            TripsTab(model: model)
                .tabItem { Label("Поездки", systemImage: "road.lanes") }
                .tag(AppTab.trips)
            if model.stateTabEnabled {
                HealthTab(model: model)
                    .tabItem { Label("Состояние", systemImage: "stethoscope") }
                    .tag(AppTab.state)
            }
            CarDiagnosticsView(model: model, inTab: true)
                .tabItem { Label("Ошибки", systemImage: "engine.combustion") }
                .badge(model.badgeCount)
                .tag(AppTab.errors)
        }
        // Открытая вкладка «Состояние» — показатели читаются чаще (раз в 10 с).
        .onChange(of: tab, initial: true) { _, t in model.stateTabVisible = (t == .state) && model.stateTabEnabled }
        // Вкладку выключили в настройках, пока она была открыта, — на главный экран.
        .onChange(of: model.stateTabEnabled) { _, on in if !on, tab == .state { tab = .dpf } }
    }
}
