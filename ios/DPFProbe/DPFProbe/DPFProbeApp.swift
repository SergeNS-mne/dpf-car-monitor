import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // CBCentralManager создаётся здесь же, при запуске: так iOS может восстановить Bluetooth-связь,
        // если сама перезапустила приложение в фоне.
        let restored = launchOptions?[.bluetoothCentrals] as? [String] ?? []
        ProbeModel.shared.appLaunched(restoredCentrals: restored,
                                      launchedInBackground: application.applicationState == .background)
        return true
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        ProbeModel.shared.memoryWarning()
    }

    func applicationWillTerminate(_ application: UIApplication) {
        ProbeModel.shared.willTerminate()
    }
}

@main
struct DPFProbeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance") private var appearance: AppAppearance = .system

    var body: some Scene {
        WindowGroup {
            // Нижнее меню DPF · Состояние · Ошибки (21.11.2026).
            AppTabs(model: ProbeModel.shared)
                .preferredColorScheme(appearance.colorScheme)
        }
        .onChange(of: scenePhase) { _, phase in
            ProbeModel.shared.scenePhaseChanged(phase)
        }
    }
}
