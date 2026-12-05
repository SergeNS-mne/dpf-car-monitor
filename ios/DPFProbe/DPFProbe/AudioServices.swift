import AVFoundation
import Foundation
import UserNotifications

/// Как сообщать о регенерации.
enum AlertMode: String, CaseIterable, Identifiable {
    case voice, tone, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .voice: return String(localized: "Голос")
        case .tone: return String(localized: "Звуковой сигнал")
        case .off: return String(localized: "Выключено")
        }
    }
}

/// Каким каналом Bluetooth идёт голос и сигнал (решение владельца 05.12.2026).
/// Магнитола играет «музыкальный» канал, только когда в ней выбран звук с телефона; при радио его не слышно.
/// Громкую связь (как звонок) магнитола пускает поверх любого источника, но звук глуше и начинается позже.
enum AlertChannel: String, CaseIterable, Identifiable {
    /// Как музыка и навигатор (A2DP): на громкости мультимедиа.
    case media
    /// Как звонок (HFP): машина приглушает радио на время фразы. Если устройства громкой связи нет — как мультимедиа.
    case handsFree
    var id: String { rawValue }
    var title: String {
        switch self {
        case .media: return String(localized: "Мультимедиа")
        case .handsFree: return String(localized: "Громкая связь")
        }
    }
}

/// Звук для режима «Звуковой сигнал». Файлы — DPFProbe/Sounds (генерируются design/make_sounds.py).
enum AlertTone: String, CaseIterable, Identifiable {
    case triple, chime, alarm
    var id: String { rawValue }
    var title: String {
        switch self {
        case .triple: return String(localized: "Тройной сигнал")
        case .chime: return String(localized: "Колокольчик")
        case .alarm: return String(localized: "Тревога")
        }
    }
    var url: URL? { Bundle.main.url(forResource: "tone_\(rawValue)", withExtension: "wav") }
}

/// Голосовые фразы и уведомления. Ведёт журнал: была ли фраза реально произнесена.
@MainActor
final class Speaker: NSObject {
    private let synth = AVSpeechSynthesizer()
    var mode: AlertMode = .voice { didSet { if mode == .off { cancelPendingChecks() } } }
    var tone: AlertTone = .triple
    var channel: AlertChannel = .media
    var onEvent: ((String, [String: Any]) -> Void)?

    /// Пауза перед звуком по громкой связи: магнитоле нужно 1–2 с, чтобы открыть канал «звонка» и приглушить радио,
    /// иначе начало фразы теряется.
    static let handsFreeLead: TimeInterval = 1.5

    /// Включить звук для оповещения выбранным каналом. Громкая связь — только если к телефону подключено устройство
    /// громкой связи (машина); иначе — как мультимедиа. Возвращает канал, которым звук пойдёт на самом деле.
    private func activateAlertSession(voice: Bool) throws -> AlertChannel {
        let s = AVAudioSession.sharedInstance()
        if channel == .handsFree {
            // Не вышло (нет устройства громкой связи или iOS отказала в фоне) — звук как мультимедиа, а не тишина.
            do {
                try s.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .duckOthers])
                try s.setActive(true)
                if let hfp = s.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) {
                    try s.setPreferredInput(hfp)
                    return .handsFree
                }
                onEvent?("hands_free_unavailable", ["reason": "no_hfp_device"])
            } catch {
                onEvent?("hands_free_unavailable", ["reason": "error", "error": "\(error)"])
            }
            try? s.setPreferredInput(nil)
        }
        try s.setCategory(.playback, mode: voice ? .voicePrompt : .default,
                          options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try s.setActive(true)
        return .media
    }

    /// Куда сейчас идёт звук (для журнала): типы выходов, например `BluetoothA2DPOutput`, `BluetoothHFP`, `Speaker`.
    private var routeOutputs: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
    }

    /// Запрещён ли микрофон. Громкая связь в iOS — канал «звонка» с микрофоном; приложение ничего не записывает,
    /// но без разрешения iOS может не открыть этот канал.
    var microphoneDenied: Bool { AVAudioApplication.shared.recordPermission == .denied }

    /// Спросить разрешение на микрофон, если ещё не спрашивали (вызывать при открытом приложении — из настроек).
    func requestMicrophoneIfNeeded(completion: @escaping @MainActor (Bool) -> Void) {
        let p = AVAudioApplication.shared.recordPermission
        guard p == .undetermined else {
            onEvent?("microphone_status", ["granted": p == .granted])
            completion(p == .granted)
            return
        }
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor [weak self] in
                self?.onEvent?("microphone_permission", ["granted": granted])
                completion(granted)
            }
        }
    }

    /// Лучший установленный голос на языке приложения (улучшенный/премиум, если скачан в настройках iPhone):
    /// русский интерфейс — русский голос (Милена), английский — английский, по региону iPhone (en-GB, en-US…).
    static let bestVoice: AVSpeechSynthesisVoice? = {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let best: ([AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? = { $0.max { $0.quality.rawValue < $1.quality.rawValue } }
        if AppLanguage.isRussian {
            return best(all.filter { $0.language == "ru-RU" }) ?? AVSpeechSynthesisVoice(language: "ru-RU")
        }
        let regional = "en-" + (Locale.current.region?.identifier ?? "US")
        return best(all.filter { $0.language == regional })
            ?? best(all.filter { $0.language == "en-US" })
            ?? best(all.filter { $0.language.hasPrefix("en") })
            ?? AVSpeechSynthesisVoice(language: "en-US")
    }()

    // MARK: Состояние оповещений — по номеру каждого оповещения, без общих флагов и без снятия по часам

    /// Одно звуковое оповещение (голос или сигнал). Закрывается только своими событиями или своим сторожем.
    private struct AlertAudio {
        let text: String            // текст для запасного баннера
        let details: String?
        /// Запасной баннер — только для оповещений из announce(), не для «Прослушать звук».
        let allowFallback: Bool
        let startedAt = Date()
        var remainingUtterances = 0 // голос: сколько фраз ещё не закончилось
        var player: AVAudioPlayer?  // сигнал: свой проигрыватель
        var audible = false         // звук реально пошёл
        var fallbackSent = false    // запасной баннер со звуком уже отправлен
        var finished = false
    }

    private var alertSeq = 0
    private var alerts: [Int: AlertAudio] = [:]
    private var utteranceTokens: [ObjectIdentifier: Int] = [:]
    private var playerTokens: [ObjectIdentifier: Int] = [:]
    /// Отложенные проверки «прозвучало ли» и сторожа — отменяются при выключении оповещений и остановке мониторинга.
    private var audibleChecks: [Task<Void, Never>] = []
    /// Оповещение, не закрытое дольше этого, считается закончившимся (страховка, не зависящая от обработчиков iOS).
    private static let staleAlertAfter: TimeInterval = 60

    override init() {
        super.init()
        synth.delegate = self
        UNUserNotificationCenter.current().delegate = self
    }

    /// Разрешены ли уведомления (nil — ещё не спрашивали).
    private(set) var notificationsAllowed: Bool?
    var onNotificationsStatus: ((Bool?) -> Void)?

    /// Узнать состояние разрешения и, если ещё не спрашивали, запросить. Вызывать при открытом приложении.
    func requestNotificationPermission(completion: (() -> Void)? = nil) {
        Task { @MainActor [weak self] in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            let allowed: Bool
            if status == .notDetermined {
                do {
                    allowed = try await center.requestAuthorization(options: [.alert, .sound])
                    self?.onEvent?("notifications_permission", ["granted": allowed])
                } catch {
                    allowed = false
                    self?.onEvent?("notifications_permission", ["granted": false, "error": "\(error)"])
                }
            } else {
                allowed = status == .authorized || status == .provisional || status == .ephemeral
                self?.onEvent?("notifications_status", ["allowed": allowed, "status": status.rawValue])
            }
            self?.setStatus(allowed)
            completion?()
        }
    }

    private func setStatus(_ allowed: Bool) {
        notificationsAllowed = allowed
        onNotificationsStatus?(allowed)
    }

    /// Оповещение в выбранном режиме:
    /// голос — фраза голосом + тихий баннер; сигнал — свой звук + тихий баннер; выключено — ничего.
    /// Если звук не удалось запустить или он так и не зазвучал — баннер со звуком уведомления.
    /// `spoken` — вариант текста для синтезатора речи (например, «ДПФ» кириллицей вместо «DPF»).
    /// `repeatVoice` — для важных событий звук дважды. `voiceDelay` — пауза перед звуком (после звука плашки).
    /// `details` — строки с показателями для баннера.
    func announce(_ text: String, spoken: String? = nil, notification: Bool, repeatVoice: Bool = false,
                  voiceDelay: TimeInterval = 0, details: String? = nil) {
        let lead = channel == .handsFree ? Self.handsFreeLead : 0
        switch mode {
        case .off:
            onEvent?("alert_suppressed", ["text": text])
        case .voice:
            let token = speak(spoken ?? text, times: repeatVoice ? 2 : 1, initialDelay: voiceDelay,
                              bannerText: text, details: details)
            if notification || token == nil { notify(text, details: details, sound: token == nil) }
            if let token { verifyAudible(token, after: voiceDelay + lead + 4) }
        case .tone:
            let token = playTone(times: repeatVoice ? 2 : 1, delay: voiceDelay, bannerText: text, details: details)
            if notification || token == nil { notify(text, details: details, sound: token == nil) }
            if let token { verifyAudible(token, after: voiceDelay + lead + 0.8) }
        }
    }

    /// Фраза голосом выбранным каналом: навигатор и музыка приглушаются, чужая речь ставится на паузу.
    /// Чуть медленнее — разборчивее. По громкой связи — с паузой `handsFreeLead` перед фразой.
    /// Возвращает номер оповещения или nil, если звук сейчас недоступен (например, телефонный звонок).
    @discardableResult
    func speak(_ text: String, times: Int = 1, initialDelay: TimeInterval = 0,
               bannerText: String? = nil, details: String? = nil) -> Int? {
        let used: AlertChannel
        do {
            used = try activateAlertSession(voice: true)
        } catch {
            onEvent?("speech_session_error", ["error": "\(error)", "channel": channel.rawValue])
            restoreAfterAlertAudio()
            return nil
        }
        alertSeq += 1
        let token = alertSeq
        let n = max(1, times)
        let lead = used == .handsFree ? Self.handsFreeLead : 0
        alerts[token] = AlertAudio(text: bannerText ?? text, details: details, allowFallback: bannerText != nil,
                                   remainingUtterances: n)
        let voice = Self.bestVoice
        for i in 0..<n {
            let u = AVSpeechUtterance(string: text)
            u.voice = voice
            u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.9
            u.volume = 1
            u.preUtteranceDelay = i > 0 ? 1.2 : initialDelay + lead
            utteranceTokens[ObjectIdentifier(u)] = token
            synth.speak(u)
        }
        onEvent?("speech_requested", ["token": token, "text": text, "times": n,
                                      "voice": voice?.name ?? "?", "voice_quality": voice?.quality.rawValue ?? -1,
                                      "channel": used.rawValue, "route": routeOutputs])
        scheduleAudioWatchdog(token, after: initialDelay + lead + Double(n) * 6 + 3)
        return token
    }

    /// Сигнал тем же каналом, что и голос (мультимедиа или громкая связь), звучит в беззвучном режиме,
    /// навигатор приглушается. Возвращает номер оповещения или nil, если проиграть не удалось.
    @discardableResult
    func playTone(_ which: AlertTone? = nil, times: Int = 2, delay: TimeInterval = 0,
                  bannerText: String? = nil, details: String? = nil) -> Int? {
        let tone = which ?? self.tone
        guard let url = tone.url else {
            onEvent?("tone_missing", ["tone": tone.rawValue])
            return nil
        }
        do {
            let used = try activateAlertSession(voice: false)
            let delay = delay + (used == .handsFree ? Self.handsFreeLead : 0)
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.volume = 1
            p.numberOfLoops = max(0, times - 1)
            p.prepareToPlay()
            // Задержка через часы аудиоустройства — без таймера, работает и в фоне.
            let ok = delay > 0 ? p.play(atTime: p.deviceCurrentTime + delay) : p.play()
            onEvent?("tone_started", ["tone": tone.rawValue, "times": times, "ok": ok,
                                      "channel": used.rawValue, "route": routeOutputs])
            guard ok else {
                restoreAfterAlertAudio()
                return nil
            }
            alertSeq += 1
            let token = alertSeq
            alerts[token] = AlertAudio(text: bannerText ?? "", details: details, allowFallback: bannerText != nil,
                                       player: p)
            playerTokens[ObjectIdentifier(p)] = token
            scheduleAudioWatchdog(token, after: delay + p.duration * Double(max(1, times)) + 3)
            return token
        } catch {
            onEvent?("tone_error", ["error": "\(error)", "channel": channel.rawValue])
            restoreAfterAlertAudio()
            return nil
        }
    }

    /// Идёт ли сейчас голос или сигнал (включая паузу перед ним) — по незакрытым оповещениям.
    var isAlertAudioActive: Bool {
        let now = Date()
        return synth.isSpeaking || alerts.values.contains {
            !$0.finished && now.timeIntervalSince($0.startedAt) < Self.staleAlertAfter
        }
    }

    /// Закрыть оповещения, которые висят дольше страховочного срока (сторож мог не отработать в фоне).
    private func sweepStaleAlerts() {
        let now = Date()
        for (token, a) in alerts where !a.finished && now.timeIntervalSince(a.startedAt) >= Self.staleAlertAfter {
            onEvent?("alert_stale_closed", ["token": token])
            a.player?.stop()
            finishAlert(token)
        }
    }

    /// Отменить отложенные проверки (выключили оповещения или мониторинг).
    func cancelPendingChecks() {
        audibleChecks.forEach { $0.cancel() }
        audibleChecks.removeAll()
        for (token, a) in alerts where !a.finished { a.player?.stop(); finishAlert(token) }
    }

    /// Если к сроку звук этого оповещения так и не пошёл — баннер со звуком уведомления.
    private func verifyAudible(_ token: Int, after seconds: TimeInterval) {
        audibleChecks.removeAll { $0.isCancelled }
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, mode != .off, var a = alerts[token] else { return }
            if a.player?.isPlaying == true { a.audible = true }
            guard a.allowFallback, !a.audible, !a.fallbackSent else { alerts[token] = a; return }
            a.fallbackSent = true
            alerts[token] = a
            onEvent?("alert_not_audible", ["token": token, "text": a.text])
            notify(a.text, details: a.details, sound: true)
        }
        audibleChecks.append(task)
    }

    /// Сторож своего оповещения: если обработчик окончания не пришёл — подождать ещё до двух раз,
    /// затем остановить именно этот звук, при необходимости отправить запасной баннер и закрыть оповещение.
    private func scheduleAudioWatchdog(_ token: Int, after seconds: TimeInterval, attempt: Int = 0) {
        audibleChecks.removeAll { $0.isCancelled }
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, var a = alerts[token], !a.finished else { return }
            let isSpeech = a.player == nil
            let stillPlaying = isSpeech ? (synth.isSpeaking && a.remainingUtterances > 0) : (a.player?.isPlaying == true)
            if stillPlaying && attempt < 2 {
                scheduleAudioWatchdog(token, after: 10, attempt: attempt + 1)
                return
            }
            if stillPlaying {
                onEvent?("alert_audio_forced_stop", ["token": token])
                if isSpeech {
                    // Очередь речи общая: останавливаем, только если это последнее речевое оповещение.
                    let newerSpeech = alerts.contains { $0.key > token && $0.value.player == nil && !$0.value.finished }
                    if !newerSpeech { synth.stopSpeaking(at: .immediate) }
                } else {
                    a.player?.stop()
                }
            }
            if a.allowFallback && !a.audible && !a.fallbackSent && mode != .off {
                a.fallbackSent = true
                alerts[token] = a
                notify(a.text, details: a.details, sound: true)
            }
            finishAlert(token)
        }
        audibleChecks.append(task)
    }

    /// Закрыть оповещение: освободить проигрыватель, подчистить старые записи, вернуть звук навигатора.
    private func finishAlert(_ token: Int) {
        guard var a = alerts[token], !a.finished else { return }
        if let p = a.player { playerTokens.removeValue(forKey: ObjectIdentifier(p)) }
        a.player = nil
        a.finished = true
        alerts[token] = a
        // Храним только последние закрытые записи — для проверок «прозвучало ли».
        let closed = alerts.filter { $0.value.finished }.keys.sorted()
        if closed.count > 10 { closed.prefix(closed.count - 10).forEach { alerts.removeValue(forKey: $0) } }
        restoreAfterAlertAudio()
    }

    /// Вызывается из цикла опроса: закрыть зависшие оповещения (сторож мог не отработать в фоне).
    func tick() {
        sweepStaleAlerts()
    }

    /// После голоса или сигнала: снять приглушение навигатора и музыки (они возвращаются к своей громкости).
    private func restoreAfterAlertAudio() {
        guard !isAlertAudioActive else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: Пауза для Car Scanner

    private static let releaseEndID = "release_end"

    /// Уведомление со звуком в конце паузы: приложение в фоне не просыпается само (тихого звука нет,
    /// адаптер отпущен — Bluetooth не будит), поэтому мониторинг возвращается по нажатию на уведомление
    /// или при любом открытии приложения.
    func scheduleReleaseEnd(at date: Date) {
        let c = UNMutableNotificationContent()
        c.title = String(localized: "Пауза для Car Scanner закончилась")
        c.body = String(localized: "Нажмите, чтобы вернуть мониторинг сажевого фильтра.")
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        let r = UNNotificationRequest(identifier: Self.releaseEndID, content: c, trigger: trigger)
        UNUserNotificationCenter.current().add(r) { [weak self] error in
            Task { @MainActor in
                self?.onEvent?("release_end_scheduled", ["in_s": Int(date.timeIntervalSinceNow), "error": error.map { "\($0)" } ?? ""])
            }
        }
    }

    /// Мониторинг вернулся (кнопкой, открытием, по Bluetooth) — уведомление больше не нужно.
    func cancelReleaseEnd() {
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: [Self.releaseEndID])
        c.removeDeliveredNotifications(withIdentifiers: [Self.releaseEndID])
    }

    /// Баннер: без `details` — «Сажевый фильтр» / событие; с `details` — событие в заголовке, показатели ниже.
    func notify(_ text: String, details: String? = nil, sound: Bool) {
        let c = UNMutableNotificationContent()
        if let details, !details.isEmpty {
            c.title = text
            c.body = details
        } else {
            c.title = String(localized: "Сажевый фильтр")
            c.body = text
        }
        c.sound = sound ? .default : nil
        let r = UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(r) { [weak self] error in
            Task { @MainActor in
                self?.onEvent?("notification_posted", ["text": text, "sound": sound, "error": error.map { "\($0)" } ?? ""])
            }
        }
    }

    fileprivate func utteranceStarted(_ key: ObjectIdentifier) {
        guard let token = utteranceTokens[key] else { return }
        alerts[token]?.audible = true
    }

    fileprivate func utteranceEnded(_ key: ObjectIdentifier) {
        guard let token = utteranceTokens.removeValue(forKey: key), var a = alerts[token] else {
            restoreAfterAlertAudio()
            return
        }
        a.remainingUtterances -= 1
        alerts[token] = a
        if a.remainingUtterances <= 0 { finishAlert(token) }
    }

    fileprivate func playerEnded(_ id: ObjectIdentifier, ok: Bool) {
        guard let token = playerTokens[id] else { return }
        if ok { alerts[token]?.audible = true }
        finishAlert(token)
    }
}

extension Speaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        let key = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.utteranceStarted(key)
            self?.onEvent?("speech_started", ["text": text])
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let text = utterance.speechString
        let key = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.onEvent?("speech_finished", ["text": text])
            self?.utteranceEnded(key)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.onEvent?("speech_cancelled", [:])
            self?.utteranceEnded(key)
        }
    }
}

extension Speaker: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let id = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            self?.onEvent?("tone_finished", ["ok": flag])
            self?.playerEnded(id, ok: flag)
        }
    }
}

extension Speaker: UNUserNotificationCenterDelegate {
    /// Показывать уведомление и когда приложение открыто.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
