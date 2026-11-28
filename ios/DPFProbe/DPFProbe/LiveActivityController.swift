import ActivityKit
import Foundation
import UIKit

/// Запуск и обновление Live Activity. Запустить можно только с открытым приложением,
/// обновлять — и из фона, пока приложение работает.
@MainActor
final class LiveActivityController {
    private var activity: Activity<ProbeActivityAttributes>?
    private var lastUpdate = Date.distantPast
    private var lastState: ProbeActivityAttributes.ContentState?
    var onEvent: ((String, [String: Any]) -> Void)?

    /// Есть ли живая плашка (система закрывает её сама через ~8 ч или если пользователь смахнул).
    var isActive: Bool {
        if activity == nil { attachExisting() }
        guard let a = activity else { return false }
        switch a.activityState {
        case .active, .stale: return true
        default:
            activity = nil
            return false
        }
    }

    /// Не чаще раза в 5 секунд, если не было смены состояния связи.
    private let minInterval: TimeInterval = 5

    func start(state: ProbeActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            onEvent?("live_activity_disabled", [:])
            return
        }
        for old in Activity<ProbeActivityAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        do {
            activity = try Activity.request(
                attributes: ProbeActivityAttributes(title: "DPF Probe"),
                content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)),
                pushType: nil)
            lastState = state
            onEvent?("live_activity_started", [:])
        } catch {
            onEvent?("live_activity_error", ["error": "\(error)"])
        }
    }

    /// После перезапуска приложения подхватить уже показанную плашку.
    func attachExisting() {
        guard activity == nil,
              let a = Activity<ProbeActivityAttributes>.activities.first(where: { $0.activityState == .active || $0.activityState == .stale })
        else { return }
        activity = a
        onEvent?("live_activity_attached", [:])
    }

    func update(_ state: ProbeActivityAttributes.ContentState, force: Bool) {
        guard let activity else { return }
        let linkChanged = lastState?.ok != state.ok
        guard force || linkChanged || Date().timeIntervalSince(lastUpdate) >= minInterval else { return }
        guard state != lastState else { return }
        lastUpdate = Date()
        lastState = state
        // staleDate: если обновления перестанут приходить, iOS пометит плашку устаревшей.
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
        Task { await activity.update(content) }
    }

    /// Важное событие (начало/конец регенерации): плашка сама разворачивается в Dynamic Island
    /// и на экране блокировки, со звуком. Штатная функция Live Activity, работает и из фона.
    func alert(_ state: ProbeActivityAttributes.ContentState, title: String, body: String) {
        guard let activity else {
            onEvent?("live_activity_alert_skipped", ["reason": "no_activity"])
            return
        }
        lastUpdate = Date()
        lastState = state
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30))
        let config = AlertConfiguration(title: LocalizedStringResource(stringLiteral: title),
                                        body: LocalizedStringResource(stringLiteral: body),
                                        sound: .default)
        Task { await activity.update(content, alertConfiguration: config) }
        onEvent?("live_activity_alert", ["title": title, "body": body])
    }

    /// Убрать все плашки приложения сразу (мониторинг не идёт, а плашка осталась).
    func endAll() {
        activity = nil
        let all = Activity<ProbeActivityAttributes>.activities
        guard !all.isEmpty else { return }
        for a in all { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        onEvent?("live_activity_ended_orphans", ["count": all.count])
    }

    /// `immediate` — убрать плашку сразу (машину заглушили), иначе iOS оставит её на экране блокировки ещё на время.
    func end(state: ProbeActivityAttributes.ContentState, immediate: Bool = false) {
        guard let activity else { return }
        self.activity = nil
        let policy: ActivityUIDismissalPolicy = immediate ? .immediate : .default
        // Машину заглушили — через несколько секунд iOS приостановит приложение; просим время, чтобы плашка
        // успела закрыться, иначе она повиснет на экране блокировки до следующего пробуждения.
        let bg = UIApplication.shared.beginBackgroundTask(withName: "live_activity_end")
        Task {
            await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: policy)
            onEvent?("live_activity_end_done", [:])
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) }
        }
        onEvent?("live_activity_ended", ["immediate": immediate])
    }
}
