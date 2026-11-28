import Foundation

/// Язык интерфейса. Его выбирает iOS: язык iPhone или пункт «Язык» в настройках приложения
/// (Настройки → Приложения → DPF Car Monitor). Переводы — в файлах Localizable.xcstrings: исходный язык
/// русский, английский — перевод; при любом другом языке iPhone показывается английский.
enum AppLanguage {
    /// "ru" или "en" — какую локализацию iOS выбрала для этого процесса.
    static var code: String { Bundle.main.preferredLocalizations.first ?? "en" }
    static var isRussian: Bool { code.hasPrefix("ru") }
}
