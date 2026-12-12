import UIKit

/// Системное окно «Поделиться» поверх самого верхнего экрана — средствами UIKit, а не SwiftUI `.sheet`.
///
/// 12.12.2026 (сборки до 21): окно, обёрнутое в `.sheet` внутри «Настроек → Служебное», открывалось и сразу
/// закрывалось вместе с «Настройками» — архив журнала собирался (`log_export_done`), но отправить его было нельзя
/// (у владельца и у тестировщика, дома без связи с машиной тоже). Теперь окно показывает сам UIKit от верхнего экрана.
@MainActor
enum SharePresenter {
    /// `done(activity, completed)` — куда отправили (nil — закрыли без выбора) и завершилась ли отправка.
    static func present(_ items: [Any], done: ((String?, Bool) -> Void)? = nil) {
        guard let top = topViewController() else { done?(nil, false); return }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { activity, completed, _, _ in done?(activity?.rawValue, completed) }
        // На iPad окно — всплывающее, ему нужна точка привязки; на iPhone не используется.
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
    }

    /// Самый верхний показанный экран активного окна (например, «Настройки», открытые поверх главного).
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
