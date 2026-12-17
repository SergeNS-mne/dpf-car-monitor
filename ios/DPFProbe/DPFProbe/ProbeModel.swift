import Foundation
import ProbeCore
import SwiftUI

/// Главный объект проверки: держит связь, опрашивает адаптер в выбранном режиме,
/// считает пропуски, говорит голосом и обновляет Live Activity.
@MainActor
final class ProbeModel: ObservableObject {
    static let shared = ProbeModel()

    /// Опрос «без пауз»: следующий запрос — сразу после ответа адаптера. Каждый ответ приходит по Bluetooth
    /// и будит приложение, поэтому в фоне оно работает без тихого звука и таймеров (правила App Store).
    /// Проверено 19.11.2026 дома эмулятором адаптера: опрос в фоне непрерывный, круг ≈ 1,3 с.
    static let pollModeName = "chain"

    // MARK: Настройки (сохраняются между запусками)

    /// Команды опроса — всегда из профиля машины (решение владельца 12.12.2026: поле «Команды опроса» убрано,
    /// сохранённый когда-то свой список больше не учитывается — иначе изменённый список уже не вернуть).
    var commandsText: String { Self.defaultPollText }
    /// Как сообщать о начале и конце активной регенерации.
    @Published var alertMode: AlertMode {
        didSet { defaults.set(alertMode.rawValue, forKey: "alertMode"); speaker.mode = alertMode }
    }
    /// Звук для режима «Звуковой сигнал».
    @Published var alertTone: AlertTone {
        didSet { defaults.set(alertTone.rawValue, forKey: "alertTone"); speaker.tone = alertTone }
    }
    /// Канал звука оповещения: мультимедиа (как музыка) или громкая связь (как звонок — слышно и при радио).
    @Published var alertChannel: AlertChannel {
        didSet {
            guard alertChannel != oldValue else { return }
            defaults.set(alertChannel.rawValue, forKey: "alertChannel")
            speaker.channel = alertChannel
            log.write("alert_channel", ["channel": alertChannel.rawValue])
            if alertChannel == .handsFree {
                speaker.requestMicrophoneIfNeeded { [weak self] granted in self?.microphoneDenied = !granted }
            }
        }
    }
    /// Громкая связь выбрана, а микрофон запрещён: iOS может не открыть канал «звонка».
    @Published private(set) var microphoneDenied = false

    // MARK: Состояние

    @Published private(set) var running = false
    @Published private(set) var linkState: BLELink.State = .idle
    @Published private(set) var candidates: [BLELink.Candidate] = []
    @Published private(set) var lastValueText = "—"
    @Published private(set) var lastRaw = ""
    @Published private(set) var lastSuccessAt: Date?
    @Published private(set) var samples = 0
    @Published private(set) var failures = 0
    @Published private(set) var gaps = 0
    @Published private(set) var maxGap: TimeInterval = 0
    @Published private(set) var disconnects = 0
    @Published private(set) var adapterInfo = ""
    @Published private(set) var commandProblems: [String] = []
    @Published private(set) var message = ""
    /// Машина заглушена: адаптер пропал сразу после «обороты 0, скорость 0» (`EngineStopDetector`)
    /// или адаптера нет дольше `parkAfter`. Плашка закрыта, приложение засыпает;
    /// заявка на подключение остаётся, и iOS разбудит приложение, когда адаптер появится.
    @Published private(set) var parked = false
    static let parkAfter: TimeInterval = 180
    private var parkTask: Task<Void, Never>?
    /// Последние обороты и скорость до пропажи адаптера: заглушили или сбой связи на ходу.
    /// Таймер `parkAfter` в фоне без тихого звука не срабатывает (iOS приостанавливает приложение), поэтому
    /// «заглушили» решаем сразу, в момент пропажи адаптера, пока приложение ещё работает.
    private var engineStop = EngineStopDetector()
    /// Зажигание выключено, а адаптер на связи: к блокам больше не обращаемся, ждём (см. `idleAfterIgnitionOff`).
    /// После `ignitionOffWatch` — полная тишина: опрос вернётся, когда адаптер пропадёт и появится снова
    /// или когда откроют приложение.
    private var adapterIdle = false
    /// Сколько ждать повторного запуска после выключения зажигания (остановка у заправки, магазина).
    static let ignitionOffWatch: TimeInterval = 300
    /// Пауза для Car Scanner: до какого времени адаптер отпущен (nil — не отпущен).
    @Published private(set) var releasedUntil: Date? {
        didSet { defaults.set(releasedUntil, forKey: "releasedUntil") }   // переживает выгрузку приложения
    }
    /// Car Scanner ещё держит адаптер — ждём, пока отпустит.
    @Published private(set) var waitingForOtherApp = false
    /// На сколько минут отпускать адаптер (настройка).
    @Published var releaseMinutes: Int {
        didSet { defaults.set(releaseMinutes, forKey: "releaseMinutes") }
    }
    static let releaseChoices = [5, 10, 15, 20, 30, 45, 60]
    private var releaseTask: Task<Void, Never>?
    /// Подсказку «нажмите, чтобы показать плашку» шлём не чаще раза за поездку.
    private var wakeHintSent = false
    /// Во время паузы для Car Scanner другое приложение подключалось к адаптеру (по событиям Bluetooth).
    private var otherAppConnectedDuringRelease = false
    /// Когда отпустили адаптер: события в первые секунды — это наше собственное отключение, не Car Scanner
    /// (19.11 iOS прислала «подключился» и «отключился» в ту же секунду, что мы отпустили адаптер).
    private var releaseStartedAt: Date?
    /// Поток чужих ответов адаптера — с ним сейчас говорит другое приложение (Car Scanner).
    private var foreignReplies = ForeignReplyDetector()
    /// Пауза поставлена самим приложением (другое приложение уже держало адаптер): вернуться, как только
    /// оно отключится, не дожидаясь конца паузы.
    private var autoRelease = false
    /// Разрешены ли уведомления (nil — ещё не спрашивали). Без них не работает «Звуковой сигнал» и баннеры.
    @Published private(set) var notificationsAllowed: Bool?

    // DPF
    /// Подтверждённое состояние регенерации (после защиты от дребезга).
    @Published private(set) var regen: RegenState = .unknown
    /// Последнее прочитанное состояние (без подтверждения).
    @Published private(set) var regenLastRead: RegenState = .unknown
    @Published private(set) var triggerPercent: Double?
    @Published private(set) var avgDistanceKm: Int?
    /// Средний интервал между регенерациями по времени работы двигателя, мин (018B, байты D,E).
    @Published private(set) var avgIntervalMin: Int?
    /// Масса сажи за поездку — мини-график на главном экране. После остановки и при выключенном мониторинге остаётся
    /// график последней поездки (решение владельца 06.12.2026); хранится в файле, переживает перезапуск приложения.
    @Published private(set) var sootHistory: [SootPoint] = ProbeModel.loadSootHistory()
    /// Сажа с последней регенерации по пробегу — окошко у мини-графика (решение владельца 28.11.2026). Точка — раз в 30 с
    /// вместе с чтением `0434`; хранится в файле, поэтому окошко открывается сразу. После прожига начинается заново.
    @Published private(set) var sootCycle: [SootByKm.Point] = ProbeModel.loadSootCycle()
    /// Демо-данные для проверки дизайна без машины (запуск с аргументом `-demoDPF`).
    @Published private(set) var demo = false
    /// Температуры выхлопа (0178) и давление на фильтре (017A), скорость (010D).
    @Published private(set) var exhaust: ExhaustTemps?
    @Published private(set) var dpfPressure: DPFPressure?
    @Published private(set) var speedKmh: Double?
    /// История активных регенераций (новые первыми), хранится на телефоне.
    @Published private(set) var regenHistory: [RegenRecord] = []
    /// Текущая активная регенерация (время начала, максимум температуры, пробег) — пока идёт.
    @Published private(set) var currentRegen: RegenRecord?
    /// С какого момента идёт текущая регенерация (пассивная или активная) — для таймера на экране.
    @Published private(set) var regenPhaseStartedAt: Date?
    /// Пробег после последней регенерации по счётчику ЭБУ (`220434`), км. Сохраняется: при заглушенной машине
    /// на экране последнее прочитанное значение.
    @Published private(set) var kmSinceRegen: Double? = UserDefaults.standard.object(forKey: ProbeModel.kmSinceRegenKey) as? Double
    static let kmSinceRegenKey = "kmSinceRegen"
    /// Для экрана и плашки (решение владельца 27.11): во время активной регенерации — пробег за закончившийся цикл
    /// (от прошлой регенерации до начала этой, «Пробег от предыдущей»), он не меняется до конца прожига.
    /// ЭБУ сбрасывает счётчик постепенно — 27.11 за прожиг читалось 801 → 317 → 0 км, — эти числа не показываем.
    /// После конца прожига счётчик перечитывается сразу и идёт от нуля.
    var kmSinceRegenShown: Double? {
        regen == .active ? (currentRegen?.kmFromPrevious ?? kmSinceRegen) : kmSinceRegen
    }
    /// Читаем раз в 30 с (решение владельца 27.11: на трассе это ≈ 1 км, число на экране растёт по километру)
    /// и сразу после конца активной регенерации. До 27.11 — раз в 5 мин, число прыгало на 8–10 км.
    static let kmSinceRegenInterval: TimeInterval = 30
    private var kmSinceRegenReadAt: Date?

    // MARK: Вкладка «Состояние»
    /// Последние показатели «Состояния» и когда прочитаны (хранятся: при заглушенной машине видно последнее).
    @Published private(set) var health: HealthSnapshot = ProbeModel.loadJSON(HealthSnapshot.self, "healthSnapshot") ?? HealthSnapshot()
    @Published private(set) var healthUpdatedAt: Date? = UserDefaults.standard.object(forKey: "healthUpdatedAt") as? Date
    @Published private(set) var suspensionHistory: [SuspensionSample] = ProbeModel.loadJSON([SuspensionSample].self, "suspensionHistory") ?? []
    @Published private(set) var oilHistory: [OilLevelSample] = ProbeModel.loadOilHistory()
    /// История уровня до 21.11 писалась и на ходу (занижено) — один раз очищаем.
    private static func loadOilHistory() -> [OilLevelSample] {
        if !UserDefaults.standard.bool(forKey: "oilHistoryV2") {
            UserDefaults.standard.removeObject(forKey: "oilLevelHistory")
            UserDefaults.standard.set(true, forKey: "oilHistoryV2")
        }
        var h = loadJSON([OilLevelSample].self, "oilLevelHistory") ?? []
        // Один раз: убрать замеры 22.11, снятые в первые секунды после пуска (142 мм / 7,2 л — не уровень).
        if !UserDefaults.standard.bool(forKey: "oilHistoryV3") {
            h.removeAll { OilLevelReading.isStartupArtifact22Nov(levelMM: $0.levelMM, date: $0.date) }
            storeJSON(h, "oilLevelHistory")
            if let s = loadJSON(OilLevelSample.self, "oilSettled"),
               OilLevelReading.isStartupArtifact22Nov(levelMM: s.levelMM, date: s.date) {
                if let last = h.last { storeJSON(last, "oilSettled") } else { UserDefaults.standard.removeObject(forKey: "oilSettled") }
            }
            UserDefaults.standard.set(true, forKey: "oilHistoryV3")
        }
        return h
    }
    /// Последний верный уровень масла — замер после 3 мин стоянки (`OilLevelReading`). На ходу уровень не показываем.
    /// Объявлен после `oilHistory`: чистка истории (`loadOilHistory`) идёт раньше и правит и его.
    @Published private(set) var oilSettled: OilLevelSample? = ProbeModel.loadJSON(OilLevelSample.self, "oilSettled")
    /// С каких пор двигатель работает (первые обороты, которые увидело приложение); nil — не работает.
    private var engineRunningSince: Date?
    /// Уровень масла при пуске (24.11): история по пускам, мм.
    @Published private(set) var oilStartHistory: [OilStartSample] = ProbeModel.loadJSON([OilStartSample].self, "oilStartHistory") ?? []

    // MARK: Уровень масла по методике JLR — автозамер (`reports/OIL_LEVEL_JLR_SPEC.md`, редакция 2 от 05.12.2026)
    /// Автозамеры на зажигании без пуска, до 100 (`OilJLR`).
    @Published private(set) var oilJLRHistory: [OilJLRSample] = ProbeModel.loadJSON([OilJLRSample].self, "oilJLRHistory") ?? []
    /// Последний момент, когда приложение видело работающий двигатель: время остановки, если саму остановку не видело.
    private var lastEngineRunSeenAt: Date? = UserDefaults.standard.object(forKey: "lastEngineRunSeenAt") as? Date
    /// Остановка, за которую замер уже сохранён: один замер на стоянку.
    private var oilJLRSavedForStop: Date? = UserDefaults.standard.object(forKey: "oilJLRSavedForStop") as? Date
    /// Автозамер в этом подключении: ждём, пока блок двигателя ответит «обороты 0» (`OilJLR.AutoWatch`).
    private var oilJLRWatch = OilJLR.AutoWatch()
    /// Когда адаптер настроен в этом подключении — `wait_s` у `oil_level_jlr`.
    private var oilJLRConnectedAt: Date?

    /// В этом подключении приложение видело двигатель заглушённым (обороты 0 или блок молчит на 010C).
    private var engineOffSeen = false
    /// Пуск, который приложение видело (до него двигатель был заглушён), и снят ли уже замер при пуске.
    private var engineStartObserved: Date?
    private var oilStartTaken = false
    /// Когда двигатель последний раз заглушили — для «стоял N мин» у замера при пуске.
    private var lastEngineOffAt: Date? = UserDefaults.standard.object(forKey: "lastEngineOffAt") as? Date
    /// Уровень прочитан слишком рано после пуска — прочитать группу «Масло» ещё раз в это время.
    private var oilRecheckAt: Date?
    /// Подвеска при пуске (25.11, `SuspensionStart`): история по пускам.
    @Published private(set) var suspensionStartHistory: [SuspensionStartSample] =
        ProbeModel.loadJSON([SuspensionStartSample].self, "suspensionStartHistory") ?? []
    /// Последний замер подвески (хранится): к следующему подключению это замер «перед стоянкой».
    private var suspensionLastPoint: SuspensionPoint? = ProbeModel.loadJSON(SuspensionPoint.self, "suspensionLastPoint")
    /// Замер «перед стоянкой», взятый при подключении, — до того как новые замеры перезапишут последний.
    private var suspensionBeforeStop: SuspensionPoint?
    /// Прочитать подвеску первой при подключении; текущее чтение — замер при пуске.
    private var suspensionStartPending = false
    private var suspensionReadIsStart = false
    /// Замер при пуске и наблюдение за высотой после пуска (секунды от пуска, высота перед, зад).
    private var suspensionStartPoint: (point: SuspensionPoint, engineRunS: Int?, runningAtConnect: Bool)?
    /// Когда началось текущее подключение — для замера при пуске на уже заведённой машине.
    private var sessionConnectedAt = Date()
    private var suspensionWatch: [(s: Double, front: Int, rear: Int)] = []
    private var suspensionLastReadAt: Date?
    /// С какого момента машина стоит (по датчику скорости и оборотам). Хранится: стоянка с заглушенным двигателем
    /// тоже считается, и первый замер после запуска верный.
    private var stillSince: Date? = UserDefaults.standard.object(forKey: "oilStillSince") as? Date
    /// Вкладка открыта на экране — читаем чаще (раз в 10 с вместо 60 с).
    @Published var stateTabVisible = false
    /// Вкладка «Состояние» включена в настройках (решение владельца 21.11). Выключена — вкладки нет,
    /// но показатели всё равно читаются (реже, раз в 5 мин) и пишутся в журнал для разбора; история копится.
    // MARK: Замена масла (решение владельца 22.11.2026)
    /// Свой интервал замены масла включён (Настройки → «Замена масла»). Выключен — как у машины (ТО по счётчику ЭБУ).
    @Published var ownOilIntervalOn: Bool = UserDefaults.standard.bool(forKey: "ownOilIntervalOn") {
        didSet {
            UserDefaults.standard.set(ownOilIntervalOn, forKey: "ownOilIntervalOn")
            log.write("own_oil_interval", ["on": ownOilIntervalOn, "km": ownOilIntervalKm ?? -1])
        }
    }
    /// Свой интервал, км; запоминается и при выключенном переключателе.
    @Published var ownOilIntervalKm: Int? = UserDefaults.standard.object(forKey: "ownOilIntervalKm") as? Int {
        didSet {
            if let v = ownOilIntervalKm { UserDefaults.standard.set(v, forKey: "ownOilIntervalKm") }
            else { UserDefaults.standard.removeObject(forKey: "ownOilIntervalKm") }
            log.write("own_oil_interval", ["on": ownOilIntervalOn, "km": ownOilIntervalKm ?? -1])
        }
    }
    /// Последнее ТО и счётчик «до ТО» машины (`OilService`).
    @Published private(set) var oilService: OilService.State = ProbeModel.loadJSON(OilService.State.self, "oilService") ?? OilService.State()

    /// Для какого рынка выпущена машина — от этого интервал ТО (Россия 13 000, по умолчанию; Европа 26 000).
    @Published var carMarket: OilService.Market = OilService.Market(rawValue: UserDefaults.standard.string(forKey: "carMarket") ?? "") ?? .russia {
        didSet {
            guard carMarket != oldValue else { return }
            UserDefaults.standard.set(carMarket.rawValue, forKey: "carMarket")
            carMarketAutoSwitched = carMarketAutoSwitching
            UserDefaults.standard.set(carMarketAutoSwitched, forKey: "carMarketAuto")
            log.write("car_market", ["market": carMarket.rawValue, "interval_km": serviceIntervalKm ?? -1,
                                     "auto": carMarketAutoSwitching])
        }
    }
    /// Переключение «Россия» → «Европа» сделала программа (счётчик больше 13 000), а не владелец — в Настройках
    /// пишется почему. Владелец выбрал рынок сам — false.
    @Published private(set) var carMarketAutoSwitched = UserDefaults.standard.bool(forKey: "carMarketAuto")
    private var carMarketAutoSwitching = false

    /// Действующий свой интервал: переключатель включён и число в допустимых пределах.
    var ownOilInterval: Int? {
        guard ownOilIntervalOn, let v = ownOilIntervalKm, OilService.ownIntervalRange.contains(v) else { return nil }
        return v
    }
    /// Интервал машины для расчёта; nil — счётчик больше 34 000, интервал неизвестен.
    var serviceIntervalKm: Int? { OilService.intervalKm(oilService, market: carMarket) }
    /// Пробег последнего ТО указан вручную.
    var lastServiceManual: OilService.Record? { oilService.last }
    /// Пройдено с последнего ТО, км.
    var serviceSinceKm: Int? {
        OilService.sinceServiceKm(oilService, market: carMarket, remainingKm: health.serviceKm, odometerKm: health.odometerKm)
    }
    /// Пробег последнего ТО (указанный или по расчёту).
    var serviceOdometerKm: Int? {
        OilService.serviceOdometerKm(oilService, market: carMarket, remainingKm: health.serviceKm, odometerKm: health.odometerKm)
    }
    /// Осталось до замены по своему интервалу, км (может быть меньше нуля — замена просрочена).
    var ownOilRemainingKm: Int? {
        OilService.ownRemainingKm(oilService, market: carMarket, ownIntervalKm: ownOilInterval,
                                  remainingKm: health.serviceKm, odometerKm: health.odometerKm)
    }
    /// Машина сократила свой интервал (возможно, топливо в масле), км.
    var serviceShortenedKm: Int? { OilService.shortenedKm(oilService, remainingKm: health.serviceKm, odometerKm: health.odometerKm) }

    /// Владелец указал пробег ТО вручную (или исправил).
    func saveLastService(odometerKm km: Int, date: Date?) {
        var st = oilService
        let kind = st.last == nil ? "set" : "fix"
        OilService.enter(&st, odometerKm: km, date: date, now: Date())
        oilService = st
        saveJSON(st, "oilService")
        log.write("last_service", ["kind": kind, "odometer_km": km, "has_date": date != nil])
    }

    /// Владелец вернул расчёт по счётчику вместо ручной записи.
    func clearLastService() {
        var st = oilService
        OilService.clearManual(&st)
        oilService = st
        saveJSON(st, "oilService")
        log.write("last_service", ["kind": "clear", "odometer_km": -1, "has_date": false])
    }

    /// Новое чтение группы «Масло»: заметить новое ТО (скачок счётчика), наибольший счётчик (интервал больше 13 000 —
    /// машина не российская) и точку отсчёта для сокращения интервала.
    private func noteService() {
        guard !demo, !RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName) else { return }
        var st = oilService
        let ev = OilService.update(&st, remainingKm: health.serviceKm, odometerKm: health.odometerKm, now: Date())
        guard st != oilService else { return }
        oilService = st
        saveJSON(st, "oilService")
        if ev != .none {
            log.write("oil_service", ["kind": ev.rawValue, "remaining_km": health.serviceKm ?? -1,
                                      "odometer_km": health.odometerKm ?? -1, "interval_km": serviceIntervalKm ?? -1])
        }
        if OilService.shouldSwitchToWest(st, market: carMarket) {
            carMarketAutoSwitching = true
            carMarket = .west
            carMarketAutoSwitching = false
        }
    }

    @Published var stateTabEnabled: Bool = UserDefaults.standard.object(forKey: "stateTabEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(stateTabEnabled, forKey: "stateTabEnabled")
            if !stateTabEnabled { stateTabVisible = false }
            log.write("state_tab_enabled", ["on": stateTabEnabled])
        }
    }
    private var healthQueue: [HealthGroup] = []
    /// Профиль машины. С 29.11.2026 (решение владельца, после проверки на Маке, эмуляторе и двух поездках без
    /// единого расхождения) «Состояние» читается и считается по профилю; встроенные `HealthGroup`/`HealthDecoder`
    /// считают те же ответы «в тени» как страховка, расхождения — в журнал (`profile_mismatch`).
    /// nil — файл профиля не прочитался: работаем по встроенному списку, как до профилей.
    /// С 03.12.2026 (сборка 1.0 (10), три поездки на сборке 9 без единого расхождения) по профилю считается и главный
    /// экран DPF; встроенные разборщики — в тени (`shadowCheckDPF`).
    private static let loadedProfile: VehicleProfile? = VehicleProfiles.load(VehicleProfiles.l494_2017_306DT)
    private let vehicleProfile: VehicleProfile? = ProbeModel.loadedProfile
    /// Группы «Состояния»: из профиля, иначе встроенные.
    private var activeHealthGroups: [HealthGroup] { vehicleProfile?.healthGroups ?? HealthGroup.all }
    /// Сколько расхождений уже записано за запуск (не засорять журнал, если профиль ошибается систематически).
    private var profileMismatchLogged = 0
    /// То же для главного экрана — свой счётчик, чтобы расхождения DPF не скрыли расхождения «Состояния».
    private var dpfMismatchLogged = 0
    private var healthPassStartedAt: Date?
    /// Блоки, которые в этой сессии не ответили (нет TPMS, нет пневмоподвески) — больше не спрашиваем.
    private var healthAbsent: Set<String> = []
    /// Непроверенные команды профиля, на которые блок ответил «нет такого параметра» (`7F 22 31`), — до перезапуска
    /// больше не спрашиваем (заслонка второй турбины `03F0`/`03F1` у машины с одной турбиной, 06.12.2026).
    private var healthCmdAbsent: Set<String> = []
    /// Прошлое чтение «задано → факт» разошлось больше чем на 10 пунктов (два подряд — «проверить»).
    @Published private(set) var vaneStatus: HealthStatus = .noData
    @Published private(set) var egrStatus: HealthStatus = .noData
    /// Расхождение «задано → факт» в прошлом чтении (два подряд выше порога — статус).
    private var vanePrevDev: Double? {
        get { Self.recentDeviation("vanePrevDev") }
        set { Self.storeDeviation(newValue, "vanePrevDev") }
    }
    private var egrPrevDev: Double? {
        get { Self.recentDeviation("egrPrevDev") }
        set { Self.storeDeviation(newValue, "egrPrevDev") }
    }
    /// Прошлое расхождение хранится, чтобы перезапуск приложения iOS не сбрасывал оценку; старше 10 мин — не в счёт.
    private static func recentDeviation(_ key: String) -> Double? {
        guard let a = UserDefaults.standard.array(forKey: key) as? [Double], a.count == 2,
              Date().timeIntervalSince1970 - a[1] < 600 else { return nil }
        return a[0]
    }
    private static func storeDeviation(_ v: Double?, _ key: String) {
        if let v { UserDefaults.standard.set([v, Date().timeIntervalSince1970], forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }
    /// Байпас охладителя EGR на прогретом двигателе: команда и температура газов (последние 60 чтений).
    @Published private(set) var bypassSamples: [BypassSample] = ProbeModel.loadJSON([BypassSample].self, "bypassSamples") ?? []
    /// Своя норма уровня масла, мм — медиана прогретых замеров прошлых поездок (без текущей; `OilLevelRule`).
    var oilBaselineMM: Double? {
        var h = oilHistory
        if oilTripInHistory, !h.isEmpty { h.removeLast() }
        return HealthHistory.oilBaselineMM(h)
    }
    /// Верные замеры этой поездки — в историю идёт медиана прогретых (решение владельца 12.12.2026), а не первый.
    private var oilTripReadings: [OilLevelSample] = []
    /// Значение этой поездки уже в истории (последний элемент) — обновляется с каждым прогретым замером.
    private var oilTripInHistory = false

    static func loadJSON<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(T.self, from: d)
    }
    private func saveJSON<T: Encodable>(_ value: T, _ key: String) { Self.storeJSON(value, key) }
    private static func storeJSON<T: Encodable>(_ value: T, _ key: String) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(value) { UserDefaults.standard.set(d, forKey: key) }
    }
    /// Началась активная регенерация — на ближайшем круге прочитать `0434` и одометр (пробег от предыдущей).
    private var regenStartCountersPending = false
    /// Через 90 с после конца активной регенерации — снова `0434`: сбросился ли счётчик (засчитал ли ЭБУ).
    private var regenEndCheck: (start: Date, due: Date)?
    private var regenTracker = RegenTracker(exhaustPositions: ProbeModel.loadedProfile?.exhaustSensors)
    /// Перепад на холостом ходу (медиана последних замеров без регенерации), кПа, и когда замерен.
    @Published private(set) var idleDeltaKPa: Double?
    /// Перепад неправдоподобен несколько опросов подряд (сбой датчика или ответа) — показываем, а не прячем.
    @Published private(set) var dpSensorFault = false
    private var implausibleDpCount = 0
    @Published private(set) var idleDeltaAt: Date?
    private var idleSamples: [Double] = []
    /// Нуль датчика перепада по методике JLR (23.11): `017A` после остановки и `03DB` при включённом зажигании.
    @Published private(set) var dpZero: DPFZero.State = ProbeModel.loadJSON(DPFZero.State.self, "dpZero") ?? DPFZero.State()
    private var zeroSamples: [Double] = []
    private var sawEngineRunning = false
    private var dpZeroVoltsPending = false
    /// Датчик перепада неисправен или вне допуска JLR — перепад не оцениваем.
    var dpSensorProblem: Bool { dpSensorFault || dpZero.outOfSpec }
    /// Запись регенерации (по времени начала), которой ещё нужен перепад на холостых «после».
    private var awaitingIdleAfter: Date?
    @Published private(set) var soot: SootReading?
    @Published private(set) var dpfUpdatedAt: Date?

    /// Последние показатели DPF на момент остановки (решение владельца 28.11.2026): после выключения мониторинга или
    /// когда машина заглушена экран показывает только то, что за стоянку не меняется — сажу, заполнение, пробег
    /// между регенерациями; «сейчас»-показатели (состояние регенерации, выхлоп, перепад, температуры) убираются.
    /// Хранится между запусками; эмулятор и демо сюда не пишут — их учебные цифры после выключения исчезают.
    struct StoppedDPF: Codable, Equatable {
        var sootHex: String
        var grams: Double?
        var at: Date
        var triggerPercent: Double?
        var avgDistanceKm: Int?
        var avgIntervalMin: Int?
    }
    @Published private(set) var lastStopDPF: StoppedDPF? = ProbeModel.loadJSON(StoppedDPF.self, "lastStopDPF")
    /// Показатели «сейчас» действительны: идёт демо или адаптер на связи и машина не заглушена.
    /// Ждём адаптер, обрыв связи, машина заглушена, мониторинг выключен — показываем последние значения.
    var dpfLive: Bool { demo || (running && !parked && linkState == .ready) }

    /// Почему показатели не «сейчас» — заголовок вместо состояния регенерации.
    var offlineTitle: String {
        if !running { return String(localized: "Мониторинг выключен") }
        if parked { return String(localized: "Двигатель заглушен") }
        return String(localized: "Нет связи с машиной")
    }

    /// Последние значения, когда связи нет: сначала прочитанные в этой сессии, иначе сохранённые при прошлой остановке.
    var lastSootGrams: Double? { soot?.grams ?? (soot == nil ? lastStopDPF?.grams : nil) }
    var lastSootAt: Date? { soot != nil ? dpfUpdatedAt : lastStopDPF?.at }
    var lastTriggerPercent: Double? { triggerPercent ?? lastStopDPF?.triggerPercent }
    var lastAvgDistanceKm: Int? { avgDistanceKm ?? lastStopDPF?.avgDistanceKm }
    var lastAvgIntervalMin: Int? { avgIntervalMin ?? lastStopDPF?.avgIntervalMin }
    private var onEmulator: Bool { RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName) }

    /// Запомнить последние показатели машины перед остановкой (не для демо и эмулятора).
    private func rememberStopDPF() {
        saveSootHistory(force: true)
        guard !demo, !onEmulator, let s = soot, let at = dpfUpdatedAt else { return }
        let v = StoppedDPF(sootHex: s.hex, grams: s.grams, at: at, triggerPercent: triggerPercent,
                           avgDistanceKm: avgDistanceKm, avgIntervalMin: avgIntervalMin)
        guard v != lastStopDPF else { return }
        lastStopDPF = v
        saveJSON(v, "lastStopDPF")
    }
    @Published private(set) var rpm: Double?
    /// Температуры: ОЖ (0105), масло двигателя (015C), масло АКПП (22 1E69 к коробке).
    @Published private(set) var coolantC: Double?
    @Published private(set) var oilC: Double?
    @Published private(set) var atfC: Double?
    /// Сырой ответ коробки — пока формула не сверена с Car Scanner.
    @Published private(set) var atfHex: String?
    /// Напряжение бортсети (`ATRV`, адаптер меряет сам), В. Цвет и метка — по этому же значению.
    @Published private(set) var boardV: Double?
    /// Как часто спрашивать напряжение: раз в столько кругов опроса (круг ≈ 1,3 с).
    private static let boardVEveryCycles = 5

    /// Оценка напряжения — по текущему значению (цифра и цвет всегда совпадают) и по тому, работает ли двигатель.
    var boardVLevel: VoltageNorms.Level? {
        guard let v = boardV else { return nil }
        return VoltageNorms.level(v, engineRunning: VoltageNorms.isEngineRunning(rpm: rpm))
    }

    private func noteBoardVoltage(_ v: Double) {
        boardV = v
    }

    /// Двигатель (7E0): DPF, температуры выхлопа, перепад, обороты, скорость, ОЖ, масло;
    /// коробка (7E1): температура масла АКПП (заводской запрос Car Scanner).
    /// Встроенный список — запасной, если профиль не прочитался; основной — `defaultPollText` из профиля.
    static let defaultCommands = "ATSH7E0\n018B\n22061F\n0178\n017A\n010C\n010D\n0105\n015C\nATSH7E1\n221E69"
    /// Список основного опроса по умолчанию — из профиля машины.
    static var defaultPollText: String { loadedProfile?.dpfPollText ?? defaultCommands }
    /// Как часто читать пробег с регенерации (0434) — из профиля.
    private var kmSinceRegenEvery: TimeInterval {
        vehicleProfile?.dpfCommand(DistanceSinceRegen.command)?.everySeconds ?? Self.kmSinceRegenInterval
    }
    /// Был свой список команд (не как в профиле) — записать в журнал при запуске, что он сброшен.
    private var pendingCommandsReset = false

    let log = EventLog()
    let link = BLELink()
    let speaker = Speaker()
    let activity = LiveActivityController()
    private lazy var elm = ELMSession(link: link)

    private let defaults = UserDefaults.standard
    private var gapTracker: GapTracker
    private var pollTask: Task<Void, Never>?
    private var linkLossAnnounced = false
    private var consecutiveTimeouts = 0
    private var forcedReconnects: [Date] = []
    private var regenFSM = RegenStateMachine(confirmCount: 2)

    /// Пропуск опроса — нет ответа дольше этого (круг «без пауз» ≈ 1,3 с).
    private let gapThreshold: TimeInterval = 6

    var commands: [String] {
        commandsText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// AT-команды формата — один раз в начале сессии; адреса блоков (`ATSH…`) и запросы — по кругу.
    private var pollPlan: PollPlan { PollPlan(commands: commands) }

    var savedAdapterName: String {
        defaults.string(forKey: "adapterName") ?? ""
    }

    /// Адаптер, с которым работаем сейчас (выбран последним).
    var currentAdapterID: UUID? { link.savedPeripheralID }

    /// Адаптеры, которые когда-либо выбирали (настоящий vLinker, эмулятор на Mac…): переключаться между ними
    /// можно без поиска — iOS помнит устройство и подключится, когда оно окажется рядом. Новые сверху.
    struct KnownAdapter: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var lastChosen: Date
    }
    @Published private(set) var knownAdapters: [KnownAdapter] = []
    private static let knownAdaptersKey = "knownAdapters"

    private func loadKnownAdapters() {
        if let data = defaults.data(forKey: Self.knownAdaptersKey),
           let list = try? JSONDecoder().decode([KnownAdapter].self, from: data) {
            knownAdapters = list
        }
        // Выбранный до появления списка адаптер — первым в список.
        if let id = link.savedPeripheralID, !knownAdapters.contains(where: { $0.id == id }) {
            let name = savedAdapterName.isEmpty ? String(localized: "Адаптер") : savedAdapterName
            knownAdapters.insert(KnownAdapter(id: id, name: name, lastChosen: Date()), at: 0)
            saveKnownAdapters()
        }
    }

    private func saveKnownAdapters() {
        if let data = try? JSONEncoder().encode(knownAdapters) { defaults.set(data, forKey: Self.knownAdaptersKey) }
    }

    private func remember(id: UUID, name: String) {
        knownAdapters.removeAll { $0.id == id }
        knownAdapters.insert(KnownAdapter(id: id, name: name, lastChosen: Date()), at: 0)
        saveKnownAdapters()
    }

    private init() {
        let d = UserDefaults.standard
        // Свой список команд из прежних версий больше не нужен — опрос всегда по профилю.
        if let stored = d.string(forKey: "commandsText") {
            d.removeObject(forKey: "commandsText")
            if stored != Self.defaultPollText { pendingCommandsReset = true }
        }
        // Старая настройка «голос вкл/выкл» переносится: выключенный голос → «Звуковой сигнал».
        if let m = AlertMode(rawValue: d.string(forKey: "alertMode") ?? "") {
            alertMode = m
        } else {
            alertMode = (d.object(forKey: "voiceEnabled") as? Bool ?? true) ? .voice : .tone
        }
        alertTone = AlertTone(rawValue: d.string(forKey: "alertTone") ?? "") ?? .triple
        alertChannel = AlertChannel(rawValue: d.string(forKey: "alertChannel") ?? "") ?? .media
        if let h = Self.loadHistory() {
            regenHistory = h
            historyLoaded = true
        }
        releaseMinutes = d.object(forKey: "releaseMinutes") as? Int ?? 15
        d.removeObject(forKey: "speakEveryMin")
        // Режимы «Таймер» и «Таймер + тихий звук» убраны 19.11.2026 — опрос только «без пауз».
        d.removeObject(forKey: "pollMode")
        d.removeObject(forKey: "intervalSec")
        gapTracker = GapTracker(threshold: 6)
        gapTracker.threshold = gapThreshold
        speaker.mode = alertMode
        speaker.tone = alertTone
        speaker.channel = alertChannel
        microphoneDenied = alertChannel == .handsFree && speaker.microphoneDenied

        let sink: (String, [String: Any]) -> Void = { [weak self] e, f in self?.log.write(e, f) }
        link.onEvent = sink
        elm.onEvent = { [weak self] e, f in
            self?.log.write(e, f)
            // Опоздавший ответ на свою же оборванную команду — не чужой (журнал тестировщика 17.12.2026).
            if e == "elm_unsolicited", f["own_late"] as? Bool != true { self?.foreignReplySeen() }
        }
        speaker.onEvent = sink
        activity.onEvent = sink
        link.onConnectionEvent = { [weak self] connected in self?.otherAppConnectionEvent(connected) }
        speaker.onNotificationsStatus = { [weak self] allowed in self?.notificationsAllowed = allowed }
        link.onState = { [weak self] s in self?.linkStateChanged(s) }
        link.onData = { [weak self] d in self?.elm.receive(d) }
        link.onCandidate = { [weak self] c in self?.candidateSeen(c) }
        loadKnownAdapters()
        loadReports()
        backfillSootCycleIfNeeded()
        backfillSootTripIfNeeded()
        loadDemoDiagnosticsIfRequested()
        validateCommands()
    }

    // MARK: Жизненный цикл

    // MARK: История сажи

    struct SootPoint: Identifiable, Codable {
        let date: Date
        let grams: Double
        var id: Date { date }
    }

    /// Мини-график — текущая поездка (решение владельца 28.11; до этого — последние 30 мин). Стоянка дольше 10 мин
    /// (как перерыв в списке поездок) начинает график заново; заправка с заглушённым двигателем — нет.
    static let sootHistoryTripGap: TimeInterval = TripAccumulator.parkedGapSeconds
    /// Точка не чаще раза в 10 с (ответ сажи — раз в 2–3 с); последняя точка всегда свежая.
    static let sootHistoryStep: TimeInterval = 10
    static let sootHistoryMaxPoints = 1500

    private func appendSoot(_ g: Double, at t: Date = Date()) {
        if let last = sootHistory.last, t.timeIntervalSince(last.date) > Self.sootHistoryTripGap { sootHistory.removeAll() }
        if sootHistory.count >= 2, t.timeIntervalSince(sootHistory[sootHistory.count - 2].date) < Self.sootHistoryStep {
            sootHistory[sootHistory.count - 1] = SootPoint(date: t, grams: g)
        } else {
            sootHistory.append(SootPoint(date: t, grams: g))
        }
        // Очень длинная поездка: прореживаем через точку, первая и последняя остаются.
        if sootHistory.count > Self.sootHistoryMaxPoints {
            let last = sootHistory.last!
            sootHistory = sootHistory.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
            if sootHistory.last?.date != last.date { sootHistory.append(last) }
        }
        // В файл — не чаще раза в минуту и при остановке (`saveSootHistory(force:)`): iOS может выгрузить приложение.
        saveSootHistory(force: false)
    }

    private static var sootHistoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("sootTrip.json")
    }
    private var sootHistorySavedAt: Date?

    private static func loadSootHistory() -> [SootPoint] {
        guard let d = try? Data(contentsOf: sootHistoryURL) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode([SootPoint].self, from: d)) ?? []
    }

    /// Демо и эмулятор в файл не пишут — после них на экране снова настоящая последняя поездка.
    private func saveSootHistory(force: Bool) {
        guard !demo, !onEmulator else { return }
        let now = Date()
        if !force, let t = sootHistorySavedAt, now.timeIntervalSince(t) < 60 { return }
        sootHistorySavedAt = now
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let d = try? enc.encode(sootHistory) else { return }
        let url = Self.sootHistoryURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Сажа с регенерации по пробегу

    private static var sootCycleURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("sootCycle.json")
    }

    private static func loadSootCycle() -> [SootByKm.Point] {
        guard let d = try? Data(contentsOf: sootCycleURL) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode([SootByKm.Point].self, from: d)) ?? []
    }

    private func saveSootCycle() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let d = try? enc.encode(sootCycle) else { return }
        let url = Self.sootCycleURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Точка цикла: пробег от регенерации только что прочитан, сажа — последний ответ не старше 90 с.
    private func noteSootKm(_ km: Double) {
        guard let g = soot?.grams, let at = dpfUpdatedAt, Date().timeIntervalSince(at) <= SootByKm.maxSootAgeSeconds else { return }
        if SootByKm.append(&sootCycle, km: (km * 100).rounded() / 100, grams: (g * 1000).rounded() / 1000, at: Date()) {
            saveSootCycle()
        }
    }

    static let sootCycleBackfillKey = "sootCycleBackfilled"
    static let sootTripBackfillKey = "sootTripBackfilled"

    /// Один раз после обновления до сборки 15: файла с графиком ещё нет (до сборки 14 график жил только в памяти) —
    /// последняя поездка берётся из журналов на телефоне (`soot_g`), чтобы график был на экране сразу (06.12.2026).
    private func backfillSootTripIfNeeded() {
        guard !demo, !UserDefaults.standard.bool(forKey: Self.sootTripBackfillKey) else { return }
        let step = Self.sootHistoryStep, maxPoints = Self.sootHistoryMaxPoints
        Task.detached(priority: .utility) {
            var files: [[SootTrip.Point]] = []
            for url in EventLog.allFiles().prefix(12) {   // от новых к старым; последней поездке хватает последних файлов
                guard let d = try? Data(contentsOf: url),
                      let data = url.pathExtension == "gz" ? Gzip.decompress(d) : d else { continue }
                let pts = SootTrip.points(lines: SootByKm.relevantLines(data))
                files.append(pts)
                // Этот файл уже не склеился с поездкой — дальше только старые поездки.
                if let last = pts.last, let start = SootTrip.lastTrip(newestFirst: files).first, last.date < start.date { break }
            }
            let trip = SootTrip.thin(SootTrip.lastTrip(newestFirst: files), step: step, maxPoints: maxPoints)
            await MainActor.run {
                UserDefaults.standard.set(true, forKey: Self.sootTripBackfillKey)
                // Пока читали журналы, могла начаться поездка — её точки важнее.
                guard self.sootHistory.isEmpty, !self.demo, trip.count >= 2 else {
                    self.log.write("soot_trip_backfill", ["points": trip.count, "used": false])
                    return
                }
                self.sootHistory = trip.map { SootPoint(date: $0.date, grams: $0.grams) }
                self.saveSootHistory(force: true)
                self.log.write("soot_trip_backfill", ["points": trip.count, "used": true,
                                                      "from": trip.first.map { ISO8601DateFormatter().string(from: $0.date) } ?? ""])
            }
        }
    }

    /// Один раз после обновления: начало текущего цикла — из журналов на телефоне (в фоне, дальше — только своё).
    private func backfillSootCycleIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.sootCycleBackfillKey) else { return }
        Task.detached(priority: .utility) {
            var b = SootByKm.Builder()
            for url in EventLog.allFiles().reversed() {   // от старых к новым
                guard let d = try? Data(contentsOf: url),
                      let data = url.pathExtension == "gz" ? Gzip.decompress(d) : d else { continue }
                b.addTrip(SootByKm.relevantLines(data))
            }
            let found = b.points
            await MainActor.run {
                self.sootCycle = SootByKm.merge(backfill: found, stored: self.sootCycle)
                self.saveSootCycle()
                UserDefaults.standard.set(true, forKey: Self.sootCycleBackfillKey)
                self.log.write("soot_cycle_backfill", ["points": found.count, "total": self.sootCycle.count,
                                                       "km": self.sootCycle.last.map { $0.km } ?? -1])
            }
        }
    }

    /// Изменение массы сажи за поездку (мини-график): (граммы, минуты). nil — данных мало.
    var sootTrend: (grams: Double, minutes: Double)? {
        guard let a = sootHistory.first, let b = sootHistory.last else { return nil }
        let minutes = b.date.timeIntervalSince(a.date) / 60
        guard minutes >= 1 else { return nil }
        return (b.grams - a.grams, minutes)
    }

    // MARK: Демо (только для проверки дизайна)

    enum DemoKind: String, CaseIterable, Identifiable {
        case inactive, passive, active
        var id: String { rawValue }
        var title: String {
            switch self {
            case .inactive: return String(localized: "Нет регенерации")
            case .passive: return String(localized: "Пассивная")
            case .active: return String(localized: "Активная")
            }
        }
    }

    /// Какое демо показано (nil — обычный режим). Не сохраняется: после перезапуска всегда обычный режим.
    @Published private(set) var demoKind: DemoKind?

    /// `-demoDiagnostics` — запуск с Mac: примерные отчёты диагностики (только в памяти, не сохраняются) —
    /// для скриншотов экрана «Диагностика». Коды — как в отчёте ThinkCar этой машины 11.06.2026, VIN вымышленный.
    private func loadDemoDiagnosticsIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-demoDiagnostics") else { return }
        loadDemoDiagnostics()
        // Скриншоты с Mac: `-demoClearResult` — итог неудачного удаления текущей ошибки двигателя (проверка вёрстки).
        // Скриншоты с Mac: `-demoClearResult` — в блоке кузова удалили весь блок: B1030-01 удалена, U3003-16 блок видит
        // снова (не удалена); итог — на месте ошибок блока. `-demoClearDone` — то же после «Понятно» (метки у кодов).
        let args = ProcessInfo.processInfo.arguments
        // `-demoTwoLive` — две текущие ошибки двигателя до удаления.
        if args.contains("-demoTwoLive") {
            liveEngineFaults = [LiveEngineFault(code: DTC(code: "P2463"), pending: false, firstSeen: Date().addingTimeInterval(-900)),
                                LiveEngineFault(code: DTC(code: "P0401"), pending: false, firstSeen: Date().addingTimeInterval(-600))]
        }
        if args.contains("-demoClearResult") || args.contains("-demoClearDone"),
           let mi = reports[0].modules.firstIndex(where: { $0.info.request == 0x726 }) {
            var m = reports[0].modules[mi]
            m.clearedAt = Date().addingTimeInterval(-30)
            m.clearTargets = nil
            m.returnedAfterClear = m.dtcs.filter { $0.code == "U3003" }
            reports[0].modules[mi] = m
            // Текущие ошибки двигателя: были P2463 и P0401; удаляли — P0401 удалена, P2463 блок видит снова.
            var e = DiagnosticReport.Module(info: ModuleCatalog.module(request: 0x7E0)!, answered: true,
                                            dtcs: [DTC(code: "P2463"), DTC(code: "P0401")])
            e.clearedAt = Date().addingTimeInterval(-20)
            e.returnedAfterClear = [DTC(code: "P2463", failureType: 0x00, status: 0x2F)]
            reports.insert(DiagnosticReport(date: Date().addingTimeInterval(-20), vin: reports[0].vin, modules: [e], express: true), at: 0)
            liveEngineFaults = [LiveEngineFault(code: DTC(code: "P2463"), pending: false, firstSeen: Date().addingTimeInterval(-900))]
            liveClearOrder = ["P2463", "P0401"]
            if args.contains("-demoClearResult") { clearResult = Self.clearSummary([e], scope: .live) }
        }
    }

    /// Настоящие отчёты и текущие ошибки на время демо: демо показывает примерные, по выходе — возвращаем свои.
    private var stashedDiagnostics: (reports: [DiagnosticReport], live: [LiveEngineFault], mil: Bool)?

    /// Демо «Ошибок» — диагностика машины владельца 21.11.2026 по журналу iPhone (только в памяти, VIN вымышленный):
    /// 11:42 — 6 кодов в 5 блоках; 12:08 при заглушенном двигателе удалены коды блоков 726, 733, 754, 7B3,
    /// блок 7A4 отказал («занят, повторите»); 12:10 повторная проверка — осталась B1D9F-11 в 7A4.
    /// Двигатель и коробка без ошибок, лампа Check Engine не горит.
    private func loadDemoDiagnostics() {
        func mod(_ r: UInt16, _ part: String, _ sw: String, _ codes: [DTC] = []) -> DiagnosticReport.Module {
            .init(info: ModuleCatalog.module(request: r)!, answered: true, dtcs: codes,
                  partNumber: part.isEmpty ? nil : part, software: sw.isEmpty ? nil : sw)
        }
        let scan = Date(timeIntervalSince1970: 1_795_250_526)    // 21.11.2026 11:42 МСК
        let cleared = Date(timeIntervalSince1970: 1_795_252_104)  // 12:08
        let rescan = Date(timeIntervalSince1970: 1_795_252_222)   // 12:10
        let b1d9f = DTC(code: "B1D9F", failureType: 0x11, status: 0x2A)
        let modules: [DiagnosticReport.Module] = [
            mod(0x7E0, "HPLA-12C520-PAC", "HY32-14C204-PAC"),
            mod(0x7E1, "HPLA-7000-EC", "HK62-7J104-FCE"),
            mod(0x7E6, "HPLA-14F447-AE", "HPLA-14C036-AE"),
            mod(0x792, "HPLA-14B596-ADA", "HPLA-14D024-BA"),
            mod(0x737, "HY32-14D374-AA", "HPLA-14C028-AB"),
            mod(0x720, "HPLA-10849-EE", "HPLA-14C026-AD"),
            mod(0x726, "HPLA-14F041-BG", "HK52-14C184-AC", [DTC(code: "B1C45", failureType: 0x67, status: 0x28)]),
            mod(0x797, "HPLA-3F818-AA", "DPLA-14C309-AA"),
            mod(0x732, "HK62-7E453-AC", "HK62-14C561-AC"),
            mod(0x706, "HPLA-19H406-AG", "HPLA-14F397-AG"),
            mod(0x710, "HPLA-14F392-HB", "HPLA-14E093-JK"),
            mod(0x730, "HK62-14F499-AD", "HPLA-14C217-AD"),
            mod(0x731, "HPLA-19H440-BD", "HPLA-14C104-AC"),
            mod(0x733, "GPLA-14F498-AA", "HPLA-14D519-AB", [DTC(code: "B1406", failureType: 0x88, status: 0x2C)]),
            mod(0x736, "HK52-15C859-AD", "HK52-14C090-AD"),
            mod(0x740, "HPLA-14D618-AD", "HPLA-14C064-AD"),
            mod(0x741, "HPLA-14D617-AD", "HPLA-14C108-AD"),
            mod(0x742, "HPLA-14D620-AD", "HPLA-14C068-AD"),
            mod(0x743, "HPLA-14D619-AD", "HPLA-14C112-AD"),
            mod(0x754, "", "", [DTC(code: "B1A01", failureType: 0x12, status: 0x28),
                                DTC(code: "B1D98", failureType: 0x01, status: 0x28)]),
            mod(0x7A4, "HPLA-19C164-ADC", "HK62-14C526-AD", [b1d9f]),
            mod(0x7B2, "HK62-19G468-BB", "GX63-14F230-AB"),
            mod(0x7B3, "HPLA-19C211-AF", "LK72-19C204-BB", [DTC(code: "B14B6", failureType: 0x13, status: 0x6C)]),
            mod(0x716, "HPLA-14F041-BG", "HK62-14F530-BM"),
            mod(0x7A7, "HPLA-18A802-AC", "HPLA-14D017-AB"),
        ]
        var first = DiagnosticReport(
            date: scan,
            vin: "SALWA2FK7HA234567",
            modules: modules,
            snapshot: {   // 21.11 11:42: холодный двигатель на холостых
                var s = DiagnosticReport.Snapshot()
                s.sootGrams = 6.54; s.fillPercent = 40; s.regen = String(localized: "Нет"); s.exhaustMaxC = 100
                s.deltaKPa = 0.9; s.oilC = 4; s.coolantC = 10; s.atfC = 5; s.boardVolts = 14.6; s.rpm = 704
                return s
            }())
        // Удаление 12:08: четыре блока удалили коды, 7A4 отказал.
        for i in first.modules.indices where [0x726, 0x733, 0x754, 0x7B3].contains(first.modules[i].info.request) {
            first.modules[i].clearedAt = cleared
            first.modules[i].returnedAfterClear = []
            first.modules[i].clearTargets = nil
        }
        if let i = first.modules.firstIndex(where: { $0.info.request == 0x7A4 }) {
            first.modules[i].clearFailures = [b1d9f.display: .refused]
        }
        var second = DiagnosticReport(date: rescan, vin: first.vin, modules: modules.map { m in
            var m = m
            m.dtcs = m.info.request == 0x7A4 ? [b1d9f] : []
            return m
        }, snapshot: {   // 21.11 12:10: прогретый двигатель на холостых
            var s = DiagnosticReport.Snapshot()
            s.sootGrams = 6.88; s.fillPercent = 41; s.regen = String(localized: "Нет"); s.exhaustMaxC = 136
            s.deltaKPa = 0.9; s.oilC = 87; s.coolantC = 86; s.atfC = 41; s.boardVolts = 14.7; s.rpm = 660
            return s
        }())
        second.id = UUID()
        reports = [second, first]
        liveEngineFaults = []
        engineMIL = false
    }

    /// `-demoDPF active|passive|inactive` — запуск с Mac сразу в демо (для скриншотов).
    private func loadDemoIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-demoDPF") else { return }
        startDemo(DemoKind(rawValue: i + 1 < args.count ? args[i + 1] : "passive") ?? .passive)
        // Только для проверки дизайна с Mac: свои температуры масла, ОЖ, АКПП («-demoTemps 135,60,105»).
        if let j = args.firstIndex(of: "-demoTemps"), j + 1 < args.count {
            let v = args[j + 1].split(separator: ",").map { Double($0) }
            if v.count >= 3, let o = v[0], let c = v[1], let a = v[2] {
                demoTemps = (o, c, a)
                oilC = o; coolantC = c; atfC = a
            }
            // Четвёртое число — напряжение бортсети: «-demoTemps 135,60,105,11.6».
            if v.count >= 4, let volts = v[3] {
                demoVolts = volts
                        noteBoardVoltage(volts)
            }
        }
        // Только для проверки дизайна с Mac: показать живую активность с примерными данными.
        if args.contains("-demoLiveActivity") {
            demoActivity = true
            activity.start(state: activityState())
        }
    }

    /// Живая активность запущена демо-режимом (служебный параметр запуска), а не мониторингом.
    private var demoActivity = false
    /// Свои температуры для демо (служебный параметр) — переживают смену примера каждые 3 с.
    private var demoTemps: (oil: Double, coolant: Double, atf: Double)?
    private var demoVolts: Double?

    /// Показать демо. Только при выключенном мониторинге — чтобы примерные данные не смешались с настоящими.
    func startDemo(_ kind: DemoKind) {
        guard !running else { return }
        let switching = demo
        if demo { clearDisplayedData() }
        if !switching && stashedDiagnostics == nil {
            stashedDiagnostics = (reports, liveEngineFaults, engineMIL)
            reports = []
            loadDemoDiagnostics()
        }
        demoKind = kind
        loadDemo(kind.rawValue, logIt: !switching)
        if demoActivity { activity.update(activityState(), force: true) }
    }

    /// Демо само чередует пассивную и активную регенерацию, чтобы было видно, как меняется экран.
    func cycleDemo() {
        guard demo, !running else { return }
        startDemo(demoKind == .passive ? .active : .passive)
    }

    /// Выйти из демо: удалить примерные данные, вернуть настоящую историю регенераций.
    func exitDemo() {
        guard demo else { return }
        if demoActivity {
            demoActivity = false
            activity.end(state: activityState(), immediate: true)
        }
        clearDisplayedData()
        demo = false
        demoKind = nil
        sootHistory = Self.loadSootHistory()   // график последней настоящей поездки
        if let saved = stashedDiagnostics {
            reports = saved.reports
            liveEngineFaults = saved.live
            engineMIL = saved.mil
            stashedDiagnostics = nil
        }
        if let h = Self.loadHistory() {
            regenHistory = h
            historyLoaded = true
        } else {
            regenHistory = []
            historyLoaded = false
        }
        kmSinceRegen = UserDefaults.standard.object(forKey: Self.kmSinceRegenKey) as? Double
        health = Self.loadJSON(HealthSnapshot.self, "healthSnapshot") ?? HealthSnapshot()
        healthUpdatedAt = UserDefaults.standard.object(forKey: "healthUpdatedAt") as? Date
        suspensionHistory = Self.loadJSON([SuspensionSample].self, "suspensionHistory") ?? []
        oilHistory = Self.loadJSON([OilLevelSample].self, "oilLevelHistory") ?? []
        oilSettled = Self.loadJSON(OilLevelSample.self, "oilSettled")
        oilJLRHistory = Self.loadJSON([OilJLRSample].self, "oilJLRHistory") ?? []
        bypassSamples = Self.loadJSON([BypassSample].self, "bypassSamples") ?? []
        log.write("demo_exited")
    }

    private func clearDisplayedData() {
        regen = .unknown
        regenLastRead = .unknown
        regenFSM = RegenStateMachine(confirmCount: 2)
        triggerPercent = nil
        avgDistanceKm = nil
        avgIntervalMin = nil
        rpm = nil
        soot = nil
        sootHistory = []
        dpfUpdatedAt = nil
        exhaust = nil
        dpfPressure = nil
        speedKmh = nil
        coolantC = nil
        oilC = nil
        atfC = nil
        atfHex = nil
        boardV = nil
        idleDeltaKPa = nil
        dpSensorFault = false
        implausibleDpCount = 0
        idleDeltaAt = nil
        idleSamples = []
        currentRegen = nil
        regenPhaseStartedAt = nil
    }

    /// Демо «Состояния» — значения из поездки 21.11.2026 (прогретый холостой ход).
    private func loadDemoHealth(now: Date) {
        var s = HealthSnapshot()
        s.oilLevelMM = 120; s.oilVolumeL = 5.7; s.serviceKm = 10_896
        s.headC = 85; s.fuelC = 24; s.ecuVolts = 14.8
        s.vaneDesired = 80.0; s.vaneActual = 79.9; s.boostDesiredKPa = 103.2; s.boostActualKPa = 101.3
        s.mafGs = 16.6; s.chargeAirC = 29
        s.egrDesired = 4.7; s.egrActual = 3.9; s.bypassCommand = 99.6; s.bypassPosition = 94.9; s.egrGasC = 77
        s.injectorTrimsMg = [0.17, 0.88, 0.20, -0.47, -0.22, -0.56]; s.railDesiredMPa = 27.72; s.railActualMPa = 28.90
        s.overheatsATF = 0; s.overheatsOil = 0; s.overheatsCoolant = 0
        s.rideMode = 1; s.heightFront = 100; s.heightRear = 114; s.springsRaw = [214, 187, 197, 210]
        health = s
        vaneStatus = .ok
        egrStatus = .ok
        healthUpdatedAt = now.addingTimeInterval(-60)
        suspensionHistory = [   // пробы 21.11: 11:41 и 11:56 на ровном месте, 12:11 — на уклоне
            SuspensionSample(date: now.addingTimeInterval(-1_800), springs: [201, 193, 200, 196], heightFront: 93, heightRear: 120),
            SuspensionSample(date: now.addingTimeInterval(-900), springs: [195, 191, 197, 198], heightFront: 90, heightRear: 119),
            SuspensionSample(date: now, springs: [214, 187, 197, 210], heightFront: 100, heightRear: 114),
        ]
        oilHistory = [OilLevelSample(date: now, levelMM: 120, volumeL: 5.7, oilC: 87)]   // 21.11 12:11, масло 87 °C
        oilSettled = oilHistory.last
        // Уровень по JLR в демо — уровни при пуске из журналов 01–03.12 (мм, масло °C): утром ниже, после поездки выше.
        let jlr: [(Int, Double, Int, Double)] = [(135, 6.8, 2519, -2), (143, 7.2, 20, 76), (140, 7.1, 18, 88), (137, 6.9, 2475, 2)]
        oilJLRHistory = jlr.enumerated().map { i, v in
            OilJLRSample(date: now.addingTimeInterval(Double(i - jlr.count) * 86_400 / 2), levelMM: v.0, volumeL: v.1,
                         standingMin: v.2, oilC: v.3, odometerKm: 152_340 + i * 60, stopExact: true)
        }
        // Байпас 21.11 на прогретом двигателе: открыт — медиана 57 °C, закрыт — 47 °C.
        bypassSamples = [48, 48, 50, 53, 57, 59, 61, 70, 79].map { BypassSample(date: now, open: true, gasC: Double($0)) }
            + [46, 46, 47, 47, 47, 48, 50, 53, 64].map { BypassSample(date: now, open: false, gasC: Double($0)) }
    }

    /// Демо на настоящих данных машины владельца (журналы iPhone):
    /// без регенерации — 21.11.2026 12:11, прогретый холостой ход; пассивная — 21.11 11:53, 68 км/ч;
    /// активная — 18.11.2026 17:43, 99 км/ч (температуры масла/ОЖ/АКПП тогда не читались — взяты с 21.11 13:05, горячий двигатель).
    /// История регенераций — настоящая регенерация 18.11 (4,4 мин, 3,5 → 2,3 г, 662 °C, 9,6 км).
    private static let demoSootIdle: [Double] = [   // 21.11 11:41–12:11, раз в 30 с
        6.538, 6.538, 6.549, 6.56, 6.56, 6.56, 6.569, 6.569, 6.569, 6.58, 6.58, 6.58, 6.589, 6.589, 6.589, 6.609,
        6.628, 6.639, 6.65, 6.67, 6.679, 6.689, 6.689, 6.699, 6.718, 6.729, 6.74, 6.74, 6.76, 6.769, 6.769, 6.779,
        6.789, 6.799, 6.799, 6.808, 6.808, 6.819, 6.819, 6.83, 6.83, 6.83, 6.839, 6.839, 6.839, 6.839, 6.839, 6.85,
        6.85, 6.85, 6.85, 6.85, 6.859, 6.859, 6.859, 6.859, 6.859, 6.87, 6.87, 6.87, 6.889]
    private static let demoSootActive: [Double] = [   // 18.11 17:40:30–17:43:30, активная регенерация
        3.55, 3.55, 3.55, 3.55, 3.55, 3.55, 3.55, 3.55, 3.54, 3.54, 3.54, 3.54, 3.54, 3.54, 3.54, 3.54, 3.54, 3.54,
        3.54, 3.54, 3.54, 3.54, 3.54, 3.54, 3.54, 3.54, 3.55, 3.55, 3.55, 3.55, 3.55, 3.55, 3.55, 3.55, 3.54, 3.54,
        3.53, 3.52, 3.5, 3.49, 3.48, 3.46, 3.45, 3.44, 3.44, 3.43, 3.4, 3.39, 3.38, 3.36, 3.35, 3.31, 3.31, 3.29,
        3.28, 3.26, 3.24, 3.22, 3.2, 3.19, 3.17]

    private func loadDemo(_ kind: String, logIt: Bool = true) {
        demo = true
        regen = kind == "active" ? .active : (kind == "inactive" ? .inactive : .passive)
        regenLastRead = regen
        avgDistanceKm = 710
        avgIntervalMin = 824
        let now = Date()
        let series: [Double]
        switch kind {
        case "active":
            triggerPercent = 100; rpm = 1486.5; speedKmh = 99
            series = Self.demoSootActive
            exhaust = ExhaustTemps(data: [0x0D, 0x15, 0x5B, 0x01, 0x90, 0x1A, 0xE6, 0x1B, 0x2E])   // 18.11 17:43: 643 °C
            dpfPressure = DPFPressure(data: [0x01, 0x01, 0x22, 0, 0, 0, 0])                       // 2,9 кПа на ходу
            coolantC = 95; oilC = 99; atfC = 69
            regenPhaseStartedAt = now.addingTimeInterval(-3 * 60)
        case "inactive":
            triggerPercent = 40.8; rpm = 662.5; speedKmh = 0
            series = Self.demoSootIdle
            exhaust = ExhaustTemps(data: [0x0D, 0x06, 0xDB, 0x01, 0x90, 0x06, 0x39, 0x06, 0x37])   // 21.11 12:11: 136 °C
            dpfPressure = DPFPressure(data: [0x01, 0x00, 0x5A, 0, 0, 0, 0])                       // 0,9 кПа
            coolantC = 85; oilC = 87; atfC = 42
        default:   // пассивная
            triggerPercent = 40.4; rpm = 1287; speedKmh = 68
            series = Self.demoSootIdle.prefix(40).map { $0 }
            exhaust = ExhaustTemps(data: [0x0D, 0x10, 0x40, 0x01, 0x90, 0x0B, 0x71, 0x0A, 0xFF])   // 21.11 11:53: 376 °C
            dpfPressure = DPFPressure(data: [0x01, 0x00, 0xC8, 0, 0, 0, 0])                       // 2,0 кПа
            coolantC = 69; oilC = 41; atfC = 23
            regenPhaseStartedAt = now.addingTimeInterval(-2 * 60)
        }
        for (k, g) in series.enumerated() {
            appendSoot(g, at: now.addingTimeInterval(Double(k - series.count + 1) * 30))
        }
        soot = SootReading(raw: { let v = Int((series.last! * 655.36).rounded()); return [UInt8(v >> 8), UInt8(v & 0xFF)] }())
        dpfUpdatedAt = now
        if let d = demoTemps { oilC = d.oil; coolantC = d.coolant; atfC = d.atf }
        noteBoardVoltage(demoVolts ?? 14.7)
        idleDeltaKPa = 1.0
        idleDeltaAt = now.addingTimeInterval(-25 * 60)
        kmSinceRegen = 329
        loadDemoHealth(now: now)
        regenHistory = [
            // Настоящая активная регенерация 18.11.2026 17:41–17:45 (МСК).
            RegenRecord(start: Date(timeIntervalSince1970: 1_795_012_869), startObserved: true,
                        end: Date(timeIntervalSince1970: 1_795_013_135), endObserved: true,
                        sootStart: 3.54, sootEnd: 2.34, maxTempC: 662.2, distanceKm: 9.55,
                        idleDeltaBeforeKPa: 1.3, idleDeltaAfterKPa: 0.7),
        ]
        if kind == "active" {
            currentRegen = RegenRecord(start: now.addingTimeInterval(-3 * 60), startObserved: true, end: nil,
                                       endObserved: true, sootStart: 3.55, sootEnd: nil, maxTempC: 643, distanceKm: 4.4)
        }
        if logIt { log.write("demo_loaded", ["kind": kind]) }
    }

    /// Модель iPhone, как её называет iOS: «iPhone17,2» (16 Pro Max).
    static var deviceModel: String {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    func appLaunched(restoredCentrals: [String], launchedInBackground: Bool) {
        loadDemoIfRequested()
        log.write("app_launch", [
            "restored_by_bluetooth": !restoredCentrals.isEmpty,
            "launched_in_background": launchedInBackground,
            "mode": Self.pollModeName,
            "was_running": defaults.bool(forKey: "wasRunning"),
            // Телефон и размер текста (12.12.2026): по скриншотам тестировщика не было видно, маленький ли у него
            // экран или увеличен текст. Без имени владельца и идентификаторов — только модель и настройки экрана.
            "device": Self.deviceModel,
            "ios": UIDevice.current.systemVersion,
            "text_size": UIApplication.shared.preferredContentSizeCategory.rawValue,
            "screen_pt": Int(UIScreen.main.bounds.width),
        ])
        if let p = vehicleProfile {
            log.write("profile_loaded", ["id": p.id, "groups": p.groups.count,
                                         "commands": p.groups.reduce(0) { $0 + $1.commands.count },
                                         "same_as_builtin": p.healthGroups == HealthGroup.all,
                                         "dpf_same_as_builtin": p.dpfPollText == Self.defaultCommands])
        } else {
            log.write("profile_load_failed", ["id": VehicleProfiles.l494_2017_306DT])
        }
        if pendingCommandsReset {
            pendingCommandsReset = false
            log.write("poll_commands_reset")
        }
        link.activate()
        // Если до выгрузки проверка шла — продолжаем сами, в том числе после перезапуска системой в фоне.
        if defaults.bool(forKey: "wasRunning") {
            resume()
        } else if !demoActivity {
            // Мониторинг выключен — убрать оставшуюся плашку (например, от проверки демо).
            activity.endAll()
        }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        let name: String
        switch phase {
        case .active: name = "active"
        case .inactive: name = "inactive"
        case .background: name = "background"
        @unknown default: name = "unknown"
        }
        log.write("scene_phase", ["phase": name])
        // Микрофон для громкой связи могли разрешить или запретить в Настройках iPhone.
        if phase == .active { microphoneDenied = alertChannel == .handsFree && speaker.microphoneDenied }
        // Каждый раз при открытии: спросить разрешение на уведомления, если ещё не спрашивали,
        // и обновить его состояние (пользователь мог изменить его в Настройках).
        if phase == .active {
            log.compressClosedInBackground()   // файлы, закрытые при заблокированном телефоне
            if !demo {
                ensureHistoryLoaded()
                if historyDirty { persistHistory() }
            }
            checkReleaseExpired()
            // Ждём, пока Car Scanner отпустит адаптер, а владелец открыл DPF Monitor — проверить сразу,
            // не дожидаясь очередной 20-секундной проверки.
            if running, waitingForOtherApp, releasedUntil != nil { reclaimAdapter() }
            // Адаптер так и не уснул, опрос стоял в тишине (зажигание было выключено) — открыли приложение:
            // опрос с начала (если машину не завели, через несколько секунд снова «зажигание выключено»).
            if running, adapterIdle, linkState == .ready {
                adapterIdle = false
                if parked { wakeFromPark() }
                log.write("ecu_polling_resumed", ["reason": "app_opened"])
                pollTask?.cancel()
                pollTask = Task { [weak self] in await self?.runSession() }
            }
            speaker.requestNotificationPermission()
            // Плашку iOS разрешает запустить только при открытом приложении: запускаем при каждом открытии,
            // если мониторинг включён, а плашки нет (новая поездка, система закрыла старую через 8 ч и т. п.).
            // Только при связи с адаптером: без неё плашка висела бы устаревшей (21.11: 19:22–20:02).
            if running && !parked && linkState == .ready && !activity.isActive {
                activity.start(state: activityState())
            }
        }
    }

    func memoryWarning() { log.write("memory_warning") }
    func willTerminate() { log.write("app_will_terminate") }

    // MARK: Управление

    func scan() {
        candidates = []
        link.startScan()
    }

    func choose(_ c: BLELink.Candidate) {
        select(id: c.id, name: c.name, how: "scan")
    }

    /// Переключиться на запомненный адаптер — без поиска.
    func choose(_ k: KnownAdapter) {
        select(id: k.id, name: k.name, how: "known")
    }

    /// Убрать адаптер из списка (текущий убрать нельзя — сначала выбрать другой).
    func forget(_ k: KnownAdapter) {
        guard k.id != currentAdapterID else { return }
        knownAdapters.removeAll { $0.id == k.id }
        saveKnownAdapters()
        log.write("adapter_forgotten", ["name": k.name])
    }

    private func select(id: UUID, name: String, how: String) {
        guard !running else { return }
        defaults.set(name, forKey: "adapterName")
        link.select(id)
        remember(id: id, name: name)
        log.write("adapter_chosen", ["name": name, "how": how])
        message = String(localized: "Выбран адаптер \(name)")
        objectWillChange.send()
    }

    func start() {
        exitDemo()
        validateCommands()
        guard commandProblems.isEmpty else {
            message = String(localized: "Исправьте команды: они не прошли проверку безопасности")
            return
        }
        guard link.savedPeripheralID != nil else {
            message = String(localized: "Сначала найдите и выберите адаптер")
            return
        }
        speaker.requestNotificationPermission()
        // Плашка — когда адаптер на связи (сразу или в обработчике «связь готова»).
        if linkState == .ready { activity.start(state: activityState()) }
        defaults.set(true, forKey: "wasRunning")
        log.write("probe_start", ["mode": Self.pollModeName, "commands": commands.joined(separator: ",")])
        // Мониторинг включили, пока адаптер держит другое приложение (Car Scanner), — не подключаться параллельно,
        // а ждать, как при возврате после паузы (решение владельца 12.12.2026: 12.12 у тестировщика два приложения
        // говорили с адаптером одновременно — сотни неудачных запросов).
        if defaults.object(forKey: "releasedUntil") == nil, link.isDefinitelyHeldByAnotherApp() {
            running = true
            message = ""
            activity.attachExisting()
            releasedUntil = Date()
            autoRelease = true
            releaseStartedAt = nil
            link.watchConnectionEvents(true)
            log.write("start_waits_for_other_app")
            reclaimAdapter()
            return
        }
        resume()
    }

    private func resume() {
        // Перезапуск во время паузы для Car Scanner: продолжить паузу или, если она истекла, вернуть адаптер.
        if let until = defaults.object(forKey: "releasedUntil") as? Date {
            running = true
            message = ""
            activity.attachExisting()
            if Date() < until {
                releasedUntil = until
                link.watchConnectionEvents(true)
                releaseTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
                    guard !Task.isCancelled else { return }
                    self?.log.write("release_timer_fired", ["late_s": Int(-until.timeIntervalSinceNow)])
                    await self?.reclaimWhenFree()
                }
                log.write("release_restored", ["remaining_s": Int(until.timeIntervalSinceNow)])
            } else {
                releasedUntil = until
                reclaimAdapter()
            }
            return
        }
        running = true
        message = ""
        activity.attachExisting()
        link.wantConnection = true
        link.connectSaved()
        // Если адаптера нет (машина далеко или заглушена) — через 3 минуты уснуть, не тратя батарею.
        if linkState != .ready { scheduleParkIfStillDisconnected() }
    }

    /// Температуры — живые значения: после обрыва, паузы, сна или выключения старые цифры
    /// с цветом «норма» вводили бы в заблуждение.
    private func clearLiveTemps() {
        guard !demo else { return }
        coolantC = nil; oilC = nil; atfC = nil; atfHex = nil
        boardV = nil
    }

    func stop() {
        rememberStopDPF()
        if onEmulator, !demo {
            // Проверка на эмуляторе закончена: учебные цифры убрать, на «Состоянии» — снова настоящие замеры машины.
            clearDisplayedData()
            sootHistory = Self.loadSootHistory()
            health = Self.loadJSON(HealthSnapshot.self, "healthSnapshot") ?? HealthSnapshot()
            healthUpdatedAt = UserDefaults.standard.object(forKey: "healthUpdatedAt") as? Date
        }
        clearLiveTemps()
        defaults.set(false, forKey: "wasRunning")
        running = false
        parkTask?.cancel()
        parkTask = nil
        parked = false
        adapterIdle = false
        engineStop.reset()
        releaseTask?.cancel()
        releaseTask = nil
        releasedUntil = nil
        waitingForOtherApp = false
        autoRelease = false
        speaker.cancelReleaseEnd()
        link.watchConnectionEvents(false)
        pollTask?.cancel()
        pollTask = nil
        elm.cancelAll(reason: "stopped_by_user")
        speaker.cancelPendingChecks()
        link.disconnect()
        activity.end(state: activityState())
        log.write("probe_stop", summaryFields())
    }

    func resetCounters() {
        samples = 0; failures = 0; gaps = 0; maxGap = 0; disconnects = 0
        gapTracker.reset()
        log.write("counters_reset")
    }

    /// Прослушать выбранный звук (один раз).
    func previewTone() {
        speaker.playTone(alertTone, times: 1)
    }

    func speakTest() {
        speaker.requestNotificationPermission { [weak self] in
            guard let self else { return }
            // Так же, как настоящее событие: плашка (если мониторинг включён), затем голос.
            let plaque = alertMode != .off && activity.isActive
            if plaque {
                activity.alert(activityState(), title: String(localized: "Регенерация DPF"), body: String(localized: "Проверка оповещения"))
            }
            speaker.announce(String(localized: "Проверка. Началась регенерация DPF"),
                             spoken: String(localized: "Проверка. Началась регенерация ДПФ"),
                             notification: true, repeatVoice: true, voiceDelay: plaque ? 1.5 : 0,
                             details: dpfDetails())
        }
    }

    private func validateCommands() {
        commandProblems = commands.compactMap {
            if case .rejected(let why) = AppCommandPolicy.check($0) { return why }
            return nil
        }
    }

    private func candidateSeen(_ c: BLELink.Candidate) {
        if let i = candidates.firstIndex(where: { $0.id == c.id }) {
            candidates[i] = c
        } else {
            candidates.append(c)
        }
        candidates.sort { ($0.looksLikeOBD ? 0 : 1, -$0.rssi) < ($1.looksLikeOBD ? 0 : 1, -$1.rssi) }
    }

    // MARK: Связь

    private func linkStateChanged(_ s: BLELink.State) {
        linkState = s
        log.write("link_state", ["state": s.rawValue])
        switch s {
        case .ready:
            vinAutoTried = false
            // Настоящая связь с машиной — демо (если осталось включённым) выключаем, данные не смешиваем.
            if demo, running { exitDemo() }
            parkTask?.cancel()
            parkTask = nil
            if parked { wakeFromPark() }
            // Приложение открыто — плашку можно запустить сразу; в фоне — уведомление «нажмите».
            if running, !activity.isActive, EventLog.appState() == "active" { activity.start(state: activityState()) }
            sendWakeHintIfNeeded()
            pollTask?.cancel()
            pollTask = Task { [weak self] in await self?.runSession() }
        case .disconnected, .off:
            if errorScanRunning {
                errorScanTask?.cancel()
                finishErrorScan(reason: "link_lost")
            }
            // Решаем до сброса данных: адаптер пропал сразу после «обороты 0, скорость 0» — машину заглушили.
            let now = Date()
            let engineOff = engineStop.engineStoppedBeforeLoss(at: now)
            let stoppedAgo = engineStop.secondsSinceStopped(at: now)
            engineStop.reset()
            clearLiveTemps()
            if !engineOff { scheduleParkIfStillDisconnected() }
            pollTask?.cancel()
            pollTask = nil
            elm.cancelAll(reason: "link_lost")
            adapterIdle = false
            guard running else { break }
            disconnects += 1
            regenLost(reason: "link_lost")
            if engineOff, !parked, releasedUntil == nil {
                // Сразу, без трёхминутного ожидания: через несколько секунд iOS приостановит приложение.
                enterPark(reason: "engine_off", fields: ["rpm0_age_s": ((stoppedAgo ?? 0) * 10).rounded() / 10])
            } else {
                activity.update(activityState(), force: true)
            }
        default:
            break
        }
    }

    /// Данных от блоков больше не будет (адаптер пропал или выключили зажигание). Обрыв ≠ конец регенерации:
    /// состояние становится «неизвестно». Машину заглушили — это нормально, молчим; предупреждаем,
    /// только если связь пропала во время активной регенерации.
    private func regenLost(reason: String) {
        let wasActive = regenFSM.wasActiveBeforeLoss
        if wasActive { regenTracker.linkLost(at: Date()) }
        regenFSM.linkLost()
        regen = .unknown
        if wasActive && !linkLossAnnounced {
            linkLossAnnounced = true
            speaker.announce(String(localized: "Потеряна связь с адаптером во время регенерации DPF"),
                             spoken: String(localized: "Потеряна связь с адаптером во время регенерации ДПФ"),
                             notification: true, details: dpfDetails(lastKnown: true))
        }
        log.write("regen_link_lost", ["was_active": wasActive, "reason": reason])
    }

    // MARK: Ошибки двигателя во время мониторинга

    /// Ошибка двигателя, замеченная во время мониторинга (без диагностики).
    struct LiveEngineFault: Identifiable, Equatable {
        let code: DTC
        /// Ещё не подтверждена (из `07`) — подтверждённые приходят из `03`.
        let pending: Bool
        let firstSeen: Date
        var id: String { code.code + (pending ? "·p" : "") }
    }

    /// Текущие ошибки двигателя — значок в шапке оранжевый, на экране «Диагностика» блок «Текущие ошибки».
    @Published private(set) var liveEngineFaults: [LiveEngineFault] = []
    /// Двигатель зажёг лампу Check Engine (0101).
    @Published private(set) var engineMIL = false
    /// Раз в столько кругов опроса (≈ 13 с) — проверка 0101.
    static let engineCheckEveryCycles = 10

    /// Один код пробы: команда, что это и формула-подсказка для разбора журнала.
    struct CodeProbeItem {
        let cmd: String
        let name: String
        let formula: String
        init(_ cmd: String, _ name: String, _ formula: String = "") {
            self.cmd = cmd; self.name = name; self.formula = formula
        }
    }

    /// Блок кодов: одна тема и один адрес ЭБУ. Порядок блоков — по полезности для этой машины
    /// (раздел 8 файла «ИДЕИ И РЕКОМЕНДАЦИИ DPF Monitor.md»). Только чтение (`01`, `22`).
    struct CodeProbeBlock {
        let id: String
        let title: String
        let header: String
        let items: [CodeProbeItem]
    }

    static let codeProbeBlocks: [CodeProbeBlock] = [
        CodeProbeBlock(id: "dpf", title: "Сажевый фильтр и регенерация", header: "7E0", items: [
            .init("22061F", "Масса сажи", "(A*256+B)/655.36 г"),
            .init("220598", "Макс. загрузка сажей, open loop", "A*256+B %"),
            .init("220434", "Пробег после регенерации", "4 байта; м или /655.35 км"),
            .init("220614", "Пробег после регенерации (Ford)", "(A*256+B)/10 км"),
            .init("22060E", "Режим двигателя (Ford)", "A: 1 прогрев, 2 регенерация"),
            .init("220440", "Признак регенерации (Ford)", "бит 4 байта B"),
            .init("22F48B", "Средний пробег между регенерациями (Ford)", "(256*F)+G"),
            .init("22057B", "Загрузка сажей (Ford)", "A %"),
            .init("22D922", "Перепад на DPF, измеренный", "A кПа"),
            .init("220405", "Перепад на DPF", "A со знаком, кПа"),
            .init("2203DB", "Датчик перепада, напряжение", "(A*256+B)/204.8 В"),
            .init("220417", "Свободный объём DPF", "A/10 л"),
            .init("22DE11", "Пробег после замены DPF", "A*65536+B*256+C"),
            .init("2203F4", "Выхлоп банк 1 датчик 1", "A*5 °C"),
            .init("2203F5", "Выхлоп банк 1 датчик 2", "A*5 °C"),
            .init("2203F6", "Выхлоп банк 1 датчик 3", "A*5 °C"),
            .init("2203F7", "Выхлоп банк 2 датчик 1", "A*5 °C"),
            .init("2203F8", "Выхлоп банк 2 датчик 2", "A*5 °C"),
            .init("2205CA", "Вход турбины A, температура", "A*5 °C"),
            .init("220635", "Сажа DPF (OBDb, другой номер)", "уточнить"),
            .init("220430", "Объёмный расход выхлопа (OBDb)", "уточнить"),
        ]),
        CodeProbeBlock(id: "oil", title: "Масло и обслуживание", header: "7E0", items: [
            .init("2203E6", "Уровень масла", "A мм"),
            .init("2203F2", "Объём масла расчётный", "A/10 л"),
            .init("2203F3", "Температура масла в поддоне", "A-40 °C"),
            .init("221310", "Температура масла расчётная", "(A*256+B)/100-40 °C"),
            .init("220415", "Давление масла", "A*256+B кПа"),
            .init("22054C", "Разжижение масла (Ford)", "A %"),
            .init("22054B", "Ресурс масла (Ford)", "A %"),
            .init("220396", "Пробег до ТО", "A*256+B км"),
            .init("22DD01", "Одометр", "A*65536+B*256+C км"),
        ]),
        CodeProbeBlock(id: "egr", title: "EGR", header: "7E0", items: [
            .init("0169", "EGR: задано, факт, ошибка (OBD)", "стандарт J1979"),
            .init("016B", "Температура EGR (OBD)", "стандарт J1979"),
            .init("2203FB", "EGR банк 1, задано", "A*100/255 %"),
            .init("22052E", "EGR банк 1, положение", "A*100/255 %"),
            .init("220525", "EGR банк 2, задано", "A*100/255 %"),
            .init("22052F", "EGR банк 2, положение", "A*100/255 %"),
            .init("220374", "Датчик положения EGR, напряжение", "уточнить"),
            .init("2203C5", "Байпас охладителя EGR, скважность", "A*100/255 %"),
            .init("22046A", "Байпас охладителя EGR, ожидаемое", "A*100/255 %"),
            .init("220406", "Байпас охладителя EGR, фактическое", "A*100/255 %"),
            .init("2205D3", "EGR НД, клапан, команда", "A*100/255 %"),
            .init("2205CD", "EGR НД, клапан, положение", "уточнить"),
            .init("2205D2", "EGR НД, заслонка выпуска, команда", "A*100/255 %"),
            .init("2205CC", "EGR НД, заслонка выпуска, положение", "A*100/255 %"),
            .init("2205C6", "EGR НД, давление / температура", "(A*256+B)/100 кПа; A*5 °C"),
            .init("2205C8", "EGR НД, давление (руководство)", "уточнить"),
        ]),
        CodeProbeBlock(id: "air", title: "Воздух и наддув", header: "7E0", items: [
            .init("0110", "ДМРВ, расход воздуха (OBD)", "(A*256+B)/100 г/с"),
            .init("0166", "ДМРВ A/B (OBD)", "стандарт J1979"),
            .init("0170", "Наддув: задано/факт (OBD)", "стандарт J1979"),
            .init("010B", "Давление во впуске (OBD)", "A кПа"),
            .init("010F", "Температура воздуха на впуске (OBD)", "A-40 °C"),
            .init("0133", "Атмосферное давление (OBD)", "A кПа"),
            .init("22052C", "Давление во впуске банк 1", "уточнить"),
            .init("22051C", "Температура наддувочного воздуха", "A-40 °C"),
            .init("220532", "Привод наддува банк 1, команда", "уточнить"),
            .init("2203DF", "Турбина банк 1, задано", "уточнить"),
            .init("220342", "Турбина банк 1, положение", "уточнить"),
            .init("2203E0", "Турбина банк 2, задано", "уточнить"),
            .init("220347", "Турбина банк 2, положение", "уточнить"),
            .init("22033E", "Наддув, сырое значение (OBDb)", "уточнить"),
            .init("2203DD", "Привод наддува, выход регулятора (OBDb)", "уточнить"),
            .init("220520", "Воздух после интеркулера банк 1 (OBDb)", "уточнить"),
            .init("220543", "Воздух на впуске банк 2 (OBDb)", "уточнить"),
            .init("220599", "Перегрев турбины, признак (OBDb)", "уточнить"),
        ]),
        CodeProbeBlock(id: "fuel", title: "Топливо и форсунки", header: "7E0", items: [
            .init("22061B", "Поправки топлива по цилиндрам 1–6", "6 x (A*256+B со знаком)/100 мг/ход"),
            .init("221670", "Давление в рампе", "(A*256+B)*7.8125 кПа"),
            .init("0123", "Давление в рампе (OBD)", "(A*256+B)*10 кПа"),
            .init("2203DC", "Давление в рампе, задано", "уточнить"),
            .init("220522", "Температура топлива A", "A-40 °C"),
            .init("220429", "Температура топлива", "(16 бит со знаком)*39/2500 °C"),
            .init("22168E", "Температура топливной рампы (OBDb)", "уточнить"),
            .init("2216C1", "Уровень топлива в баке (OBDb)", "уточнить"),
        ]),
        CodeProbeBlock(id: "engine", title: "Двигатель: температуры и питание", header: "7E0", items: [
            .init("22051D", "Температура ГБЦ", "A-40 °C"),
            .init("220489", "Температура ОЖ, датчик 2", "уточнить"),
            .init("22F442", "Напряжение блока", "(A*256+B)/1000 В"),
            .init("221172", "Напряжение АКБ (OBDb)", "уточнить"),
            .init("221E00", "Расчётный момент двигателя (OBDb)", "уточнить"),
            .init("2205A4", "Клапан масляного насоса, положение (OBDb)", "уточнить"),
            .init("2205D9", "Форсунки охлаждения поршней, клапан (OBDb)", "уточнить"),
            .init("2205DA", "Привод помпы ОЖ, положение (OBDb)", "уточнить"),
            .init("2205D6", "Доп. насос ОЖ, задано (OBDb)", "уточнить"),
            .init("2205DD", "Температура цилиндра (OBDb)", "уточнить"),
        ]),
        CodeProbeBlock(id: "adblue", title: "AdBlue (SCR)", header: "7E0", items: [
            .init("2205C1", "Уровень AdBlue в баке", "уточнить, мм"),
            .init("2205FC", "AdBlue впрыснуто всего", "уточнить, кг"),
        ]),
        CodeProbeBlock(id: "gearbox", title: "Коробка передач", header: "7E1", items: [
            .init("221E69", "Температура АКПП", "A-40 °C"),
            .init("221F12", "Температура гидротрансформатора", "A*2-40 °C"),
            .init("221E65", "Счётчик перегревов АКПП", "A"),
            .init("221E66", "Счётчик перегревов масла двигателя", "A"),
            .init("221E71", "Счётчик перегревов ОЖ", "A"),
            .init("221E85", "Давление заполнения муфт A–E", "по 2 байта, мбар"),
            .init("221E7E", "Время заполнения муфт A–E", "по 2 байта, мс"),
            .init("221E12", "Передача заданная", "A"),
            .init("221E1F", "Передача включённая", "A"),
            .init("221E68", "Обороты выходного вала", "A*32 об/мин"),
            .init("221E72", "Обороты турбины", "A*32 об/мин"),
            .init("221E7C", "Ограничение оборотов; пробег", "A*25; A*65536+B*256+C км"),
            .init("22201C", "Раздатка: повышенная/пониженная", "бит 0"),
            .init("22DD04", "Температура в салоне; момент на валу турбины", "A-40 °C; A*256+B"),
            .init("22D9E0", "Момент двигателя (коробка, OBDb)", "уточнить"),
            .init("221E6A", "1E6A (OBDb, без названия)", "уточнить"),
        ]),
        CodeProbeBlock(id: "suspension", title: "Пневмоподвеска (блок 7D3, OBDb)", header: "7D3", items: [
            .init("223B01", "Положение по высоте", "уточнить"),
            .init("222B12", "Смещение высоты", "уточнить"),
            .init("223B03", "Давление ПП", "уточнить"),
            .init("223B04", "Давление ЛП", "уточнить"),
            .init("223B05", "Давление ПЗ", "уточнить"),
            .init("223B06", "Давление ЛЗ", "уточнить"),
        ]),
        CodeProbeBlock(id: "suspension2", title: "Пневмоподвеска (блок 710, OBDb)", header: "710", items: [
            .init("223B03", "Давление ПП", "уточнить"),
            .init("223B04", "Давление ЛП", "уточнить"),
            .init("223B05", "Давление ПЗ", "уточнить"),
            .init("223B06", "Давление ЛЗ", "уточнить"),
            .init("223B3C", "Высота подвески", "уточнить"),
            .init("223B71", "Высота спереди", "уточнить"),
            .init("223B72", "Высота сзади", "уточнить"),
            .init("223B4D", "Режим движения", "уточнить"),
        ]),
        CodeProbeBlock(id: "wheels", title: "Скорости колёс (блок 7E6, OBDb)", header: "7E6", items: [
            .init("222B06", "Колесо ЛП", "уточнить"),
            .init("222B07", "Колесо ПП", "уточнить"),
            .init("222B08", "Колесо ЛЗ", "уточнить"),
            .init("222B09", "Колесо ПЗ", "уточнить"),
        ]),
        CodeProbeBlock(id: "block792", title: "Блок 792 (OBDb, пробег)", header: "792", items: [
            .init("222A36", "Счётчик пробега", "уточнить"),
        ]),
        CodeProbeBlock(id: "tpms", title: "Шины (блок 751; у машины нет TPMS)", header: "751", items: [
            .init("222076", "Давление ЛП", "(A*256+B)*0.01373 бар"),
            .init("222077", "Давление ПП", "(A*256+B)*0.01373 бар"),
            .init("222078", "Давление ПЗ", "(A*256+B)*0.01373 бар"),
            .init("222079", "Давление ЛЗ", "(A*256+B)*0.01373 бар"),
            .init("222A0A", "Температура шины ЛП", "A-50 °C"),
            .init("222A0B", "Температура шины ПП", "A-50 °C"),
            .init("222A0C", "Температура шины ПЗ", "A-50 °C"),
            .init("222A0D", "Температура шины ЛЗ", "A-50 °C"),
        ]),
        CodeProbeBlock(id: "climate", title: "Климат", header: "733", items: [
            .init("229924", "Наружная температура", "A/2-40 °C"),
            .init("22995A", "Температура испарителя (OBDb)", "уточнить"),
            .init("229990", "Давление в кондиционере (OBDb)", "уточнить"),
        ]),
        CodeProbeBlock(id: "diff", title: "Задний дифференциал", header: "795", items: [
            .init("221E8A", "Температура масла дифференциала", "A-40 °C"),
            .init("221E88", "1E88 (OBDb, без названия)", "уточнить"),
            .init("221E89", "1E89 (OBDb, без названия)", "уточнить"),
        ]),
    ]

    /// Проба кодов (решение владельца 21.11): 3 раза за запуск приложения с промежутком 15 минут работы двигателя —
    /// по чтениям на разном пробеге видны единицы `0434` и как меняются показатели.
    static let codeProbeRuns = 3
    /// Выключена (решение владельца 23.11): проба сделала своё (`reports/CODE_PROBE_2026-11-21.md`), а каждый прогон
    /// на ~16 с останавливал слежение за регенерацией. Включить для новой пробы — флаг запуска с Mac `-codeProbe`.
    static let codeProbeEnabled = ProcessInfo.processInfo.arguments.contains("-codeProbe")
    static let codeProbeInterval: TimeInterval = 15 * 60
    private var codeProbeCount = 0
    private var lastCodeProbeAt: Date?

    /// Прочитать каждый код один раз и записать ответ в журнал по блокам:
    /// `code_probe_block` (начало блока), `code_probe` (блок, код, название, формула, сырой ответ).
    private func runCodeProbe() async {
        let total = Self.codeProbeBlocks.reduce(0) { $0 + $1.items.count }
        log.write("code_probe_start", ["count": total, "blocks": Self.codeProbeBlocks.count, "rpm": rpm ?? -1,
                                       "run": codeProbeCount, "of": Self.codeProbeRuns])
        var header = ""
        for block in Self.codeProbeBlocks {
            if !running || Task.isCancelled { return }
            if block.header != header {
                let h = await elm.send("ATSH" + block.header, timeout: 2)
                header = h.ok ? block.header : ""
            }
            log.write("code_probe_block", ["block": block.id, "title": block.title, "ecu": block.header,
                                           "count": block.items.count, "header_ok": !header.isEmpty])
            guard !header.isEmpty else { continue }
            // Блока в машине может не быть: два «нет ответа» подряд — остаток блока пропускаем, чтобы проба
            // не держала опрос сажи. Отказ ЭБУ (7F …) — это ответ, блок есть.
            var silent = 0
            for (n, item) in block.items.enumerated() {
                if !running || Task.isCancelled { return }
                let r = await elm.send(item.cmd, timeout: 2)
                log.write("code_probe", ["block": block.id, "ecu": header, "cmd": item.cmd, "name": item.name,
                                         "formula": item.formula, "ok": r.ok, "status": r.failure ?? "ok",
                                         "raw": r.raw.replacingOccurrences(of: "\r", with: " | ")])
                let noAnswer = r.failure != nil || r.raw.uppercased().contains("NO DATA")
                silent = noAnswer ? silent + 1 : 0
                if silent >= 2, n + 1 < block.items.count {
                    log.write("code_probe_skip", ["block": block.id, "ecu": header, "skipped": block.items.count - n - 1])
                    break
                }
            }
        }
        log.write("code_probe_done")
    }
    private var lastEngineCodeCount = -1

    private func nextHealthGroup() -> HealthGroup? {
        let now = Date()
        // Уровень масла прочитан слишком рано после пуска — повторить «Масло» вне очереди.
        if let t = oilRecheckAt, now >= t {
            oilRecheckAt = nil
            if (rpm ?? 0) >= EngineStopDetector.stoppedBelowRPM, let g = activeHealthGroups.first(where: { $0.id == "oil" }) { return g }
        }
        // Подвеска при пуске: сразу при подключении (даже при заглушённом двигателе), затем первые 3 мин после
        // пуска — раз в 10 с, чтобы видеть, как кузов выходит на высоту.
        if !healthAbsent.contains("suspension"), let sg = activeHealthGroups.first(where: { $0.id == "suspension" }) {
            if suspensionStartPending {
                suspensionStartPending = false
                suspensionReadIsStart = true
                return sg
            }
            if let sp = suspensionStartPoint, let st = engineStartObserved ?? (sp.runningAtConnect ? sessionConnectedAt : nil),
               now.timeIntervalSince(st) <= SuspensionStart.watchSeconds + SuspensionStart.watchInterval,
               suspensionLastReadAt.map({ now.timeIntervalSince($0) >= SuspensionStart.watchInterval }) ?? true {
                return sg
            }
        }
        // Вкладка открыта — раз в 10 с; включена — раз в минуту; выключена — раз в 5 мин, только для журнала.
        let interval: TimeInterval = !stateTabEnabled ? 300 : (stateTabVisible ? 10 : 60)
        if healthQueue.isEmpty, (rpm ?? 0) >= EngineStopDetector.stoppedBelowRPM,
           healthPassStartedAt.map({ now.timeIntervalSince($0) >= interval }) ?? true {
            healthQueue = activeHealthGroups.filter { !healthAbsent.contains($0.id) }
            healthPassStartedAt = now
        }
        return healthQueue.isEmpty ? nil : healthQueue.removeFirst()
    }

    /// Одна группа «Состояния» (только чтение). Сырые ответы — в журнал (`health_group`) для сверки формул.
    private func readHealthGroup(_ g: HealthGroup) async {
        var s = health
        var shadow = health
        var raw: [String: Any] = ["group": g.id, "ecu": g.header]
        var answered = 0
        for (i, cmd) in g.commands.enumerated() {
            if !running || Task.isCancelled { return }
            if healthCmdAbsent.contains(cmd) { continue }
            let r = await elm.send(cmd, timeout: 2)
            if let rep = r.reply, let d = OBD.positiveData(lines: rep.lines, request: HealthDecoder.request(cmd)) {
                answered += 1
                raw[cmd] = d.map { String(format: "%02X", $0) }.joined()
                // Показ — по профилю (если он есть и знает команду), встроенная формула — в тени для сверки.
                if let pc = vehicleProfile?.command(cmd) {
                    ProfileDecoder.apply(pc, data: d, to: &s)
                    HealthDecoder.apply(cmd, data: d, to: &shadow)
                } else {
                    HealthDecoder.apply(cmd, data: d, to: &s)
                    HealthDecoder.apply(cmd, data: d, to: &shadow)
                }
            } else {
                raw[cmd] = r.failure ?? (r.raw.uppercased().contains("NO DATA") ? "no_data" : "neg")
                // Непроверенная команда, которой у этой машины нет (отказ 31), — больше не спрашиваем: не тратить круг опроса.
                if vehicleProfile?.command(cmd).map({ $0.verified == nil }) == true,
                   r.reply.flatMap({ OBD.negativeCode(lines: $0.lines, service: 0x22) }) == 0x31 {
                    healthCmdAbsent.insert(cmd)
                    log.write("health_cmd_absent", ["group": g.id, "cmd": cmd])
                }
                // Отдельного блока (шины, подвеска) нет: первый запрос без ответа — больше не спрашиваем.
                if i == 0, g.header != "7E0", g.header != "7E1" {
                    // Замер при пуске мог прийтись на зажигание без двигателя — блок ещё не отвечает; не «узла нет».
                    if g.id == "suspension", suspensionReadIsStart {
                        suspensionReadIsStart = false
                        log.write("suspension_start_no_answer", ["rpm": Int(rpm ?? -1)])
                        return
                    }
                    healthAbsent.insert(g.id)
                    log.write("health_block_absent", ["group": g.id, "ecu": g.header])
                    return
                }
            }
        }
        log.write("health_group", raw)
        // Встроенная формула в тени: те же ответы — должно совпасть с профилем до знака.
        if vehicleProfile != nil, profileMismatchLogged < 20 {
            let diff = shadow.differences(from: s)
            if !diff.isEmpty {
                profileMismatchLogged += 1
                log.write("profile_mismatch", ["group": g.id, "fields": diff.joined(separator: ",")])
            }
        }
        guard answered > 0 else { return }
        // Статус «задано → факт» считается в момент чтения: только два расхождения подряд (порог в HealthRules).
        func zip2(_ a: Double?, _ b: Double?) -> (Double, Double)? { a.flatMap { x in b.map { (x, $0) } } }
        if g.id == "turbo" {
            vaneStatus = HealthRules.tracking(desired: s.vaneDesired, actual: s.vaneActual, previousDeviation: vanePrevDev)
            vanePrevDev = zip2(s.vaneDesired, s.vaneActual).map { abs($0 - $1) }
        }
        if g.id == "egr", !onEmulator, let c = s.bypassCommand, let t = s.egrGasC, (coolantC ?? 0) >= BypassSample.warmCoolantC {
            bypassSamples.append(BypassSample(date: Date(), open: c >= 50, gasC: t))
            if bypassSamples.count > 60 { bypassSamples.removeFirst(bypassSamples.count - 60) }
            saveJSON(bypassSamples, "bypassSamples")
        }
        if g.id == "egr" {
            egrStatus = HealthRules.tracking(desired: s.egrDesired, actual: s.egrActual, previousDeviation: egrPrevDev)
            egrPrevDev = zip2(s.egrDesired, s.egrActual).map { abs($0 - $1) }
        }
        health = s
        healthUpdatedAt = Date()
        // Эмулятор Мака отвечает учебными или повторёнными ответами — на экран да, в сохранённые замеры и историю нет.
        guard !onEmulator else { return }
        saveJSON(s, "healthSnapshot")
        UserDefaults.standard.set(healthUpdatedAt, forKey: "healthUpdatedAt")
        noteHealthHistory(group: g.id)
        if g.id == "oil" { noteService() }
    }

    /// История для оценки: подвеска — на стоянке на обычной высоте не чаще раза в 10 мин;
    /// масло — только после 3 мин стоянки (на ходу датчик занижает), в историю — раз за запуск двигателя.
    private func noteHealthHistory(group: String) {
        let now = Date()
        if group == "suspension" { noteSuspensionStart(now: now) }
        if group == "suspension", health.rideMode == 1, (speedKmh ?? 1) == 0,
           let b = health.springsRaw, b.allSatisfy(\.isFinite),
           suspensionHistory.last.map({ now.timeIntervalSince($0.date) >= 600 }) ?? true {
            suspensionHistory.append(SuspensionSample(date: now, springs: b, heightFront: health.heightFront,
                                                      heightRear: health.heightRear))
            if suspensionHistory.count > 60 { suspensionHistory.removeFirst(suspensionHistory.count - 60) }
            saveJSON(suspensionHistory, "suspensionHistory")
        }
        let runS = engineRunningSince.map { now.timeIntervalSince($0) }
        if group == "oil", let lvl = health.oilLevelMM, let start = engineStartObserved, !oilStartTaken {
            oilStartTaken = true
            let run = now.timeIntervalSince(start)
            // 0 — блок только проснулся, не уровень; и не больше одной записи за пуск (03.12.2026).
            if OilStartLevel.isStartReading(engineOffSeenBeforeStart: true, engineRunS: run), !demo,
               !RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName),
               OilStartLevel.shouldRecord(levelMM: lvl, lastRecordAt: oilStartHistory.last?.date, now: now) {
                let standing = lastEngineOffAt.flatMap { $0 < start ? Int(start.timeIntervalSince($0) / 60) : nil }
                let sample = OilStartSample(date: now, levelMM: lvl, standingMin: standing, oilC: oilC)
                oilStartHistory.append(sample)
                if oilStartHistory.count > 60 { oilStartHistory.removeFirst(oilStartHistory.count - 60) }
                saveJSON(oilStartHistory, "oilStartHistory")
                log.write("oil_level_at_start", ["level_mm": lvl, "engine_run_s": Int(run), "standing_min": standing ?? -1,
                                                 "oil_c": oilC ?? -99])
            }
        }
        if group == "oil", let lvl = health.oilLevelMM,
           OilLevelReading.isTooEarly(speedKmh: speedKmh, rpm: rpm, stillSince: stillSince, engineRunS: runS, now: now) {
            // Двигатель только завёлся — насос ещё не заполнил его маслом, уровень завышен. Прочитать ещё раз позже.
            log.write("oil_level_too_early", ["level_mm": lvl, "volume_l": health.oilVolumeL ?? -1,
                                              "engine_run_s": Int(runS ?? 0)])
            oilRecheckAt = engineRunningSince?.addingTimeInterval(OilLevelReading.minEngineRunSeconds + 1)
        }
        if group == "oil", let lvl = health.oilLevelMM,
           OilLevelReading.isSettled(speedKmh: speedKmh, rpm: rpm, stillSince: stillSince, engineRunS: runS, now: now) {
            let sample = OilLevelSample(date: now, levelMM: lvl, volumeL: health.oilVolumeL, oilC: oilC)
            oilSettled = sample
            saveJSON(sample, "oilSettled")
            let comparable = OilLevelRule.isComparable(sample)
            log.write("oil_level_settled", ["level_mm": lvl, "volume_l": health.oilVolumeL ?? -1,
                                            "still_s": Int(now.timeIntervalSince(stillSince ?? now)),
                                            "engine_run_s": Int(runS ?? -1), "rpm": Int(rpm ?? -1),
                                            "oil_c": oilC ?? -99, "comparable": comparable])
            // В историю — только прогретые замеры (масло от 50 °C), одно значение на поездку: медиана.
            guard comparable else { return }
            oilTripReadings.append(sample)
            guard let trip = OilLevelRule.tripSample(oilTripReadings) else { return }
            if oilTripInHistory, !oilHistory.isEmpty {
                oilHistory[oilHistory.count - 1] = trip
            } else {
                oilHistory.append(trip)
                oilTripInHistory = true
                if oilHistory.count > 60 { oilHistory.removeFirst(oilHistory.count - 60) }
            }
            saveJSON(oilHistory, "oilLevelHistory")
        }
    }

    private func readRegenCounters() async {
        if regenStartCountersPending, regenTracker.current != nil {
            regenStartCountersPending = false
            let before = kmSinceRegen
            let atStart = await readKmSinceRegen()
            let o = await elm.send(Odometer.command, timeout: 2)
            let odo = o.reply.flatMap { OBD.positiveData(lines: $0.lines, request: [0x22, 0xDD, 0x01]) }.flatMap(Odometer.km)
            let k = RegenCounter.kmFromPrevious(atStart: atStart, lastBefore: before)
            regenTracker.setStartCounters(kmFromPrevious: k, odometerKm: odo)
            currentRegen = regenTracker.current
            var f: [String: Any] = [:]
            if let atStart { f["km_at_start"] = (atStart * 100).rounded() / 100 }
            if let before { f["km_last_before"] = (before * 100).rounded() / 100 }
            if let odo { f["odometer_km"] = odo }
            log.write("regen_start_counters", f)
        }
        if let chk = regenEndCheck, Date() >= chk.due {
            regenEndCheck = nil
            let after = await readKmSinceRegen()
            guard let i = regenHistory.firstIndex(where: { $0.start == chk.start }) else { return }
            regenHistory[i].kmAfterEnd = after
            regenHistory[i].ecuCounted = RegenCounter.ecuCounted(startKm: regenHistory[i].kmFromPrevious, afterEndKm: after)
            persistHistory()
            log.write("regen_end_check", ["km_after": after.map { ($0 * 100).rounded() / 100 } ?? -1,
                                          "km_start": regenHistory[i].kmFromPrevious ?? -1,
                                          "counted": regenHistory[i].ecuCounted.map { $0 ? "yes" : "no" } ?? "unknown"])
        }
    }

    /// Один запрос `220434` (только чтение, ЭБУ двигателя). С эмулятора значение не сохраняем.
    @discardableResult
    private func readKmSinceRegen() async -> Double? {
        let r = await elm.send(DistanceSinceRegen.command, timeout: 2)
        guard r.ok, let reply = r.reply,
              let data = OBD.positiveData(lines: reply.lines, request: [0x22, 0x04, 0x34]),
              let km = dpfValues(DistanceSinceRegen.command, data: data).values.kmSinceRegen else {
            log.write("km_since_regen", ["status": r.failure ?? "unparsed", "raw": r.raw.replacingOccurrences(of: "\r", with: " | ")])
            return nil
        }
        log.write("km_since_regen", ["km": (km * 100).rounded() / 100])
        guard !demo, !RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName) else { return km }
        // Во время активной ЭБУ сбрасывает счётчик постепенно: значение только в журнал, хранимое остаётся
        // последним до прожига (на него опирается «Пробег от предыдущей», если приложение подключилось посреди прожига).
        guard regen != .active else { return km }
        noteStillByKm(km)
        noteSootKm(km)
        kmSinceRegen = km
        UserDefaults.standard.set(km, forKey: Self.kmSinceRegenKey)
        activity.update(activityState(), force: false)
        return km
    }

    /// Один запрос 0101; если число ошибок или лампа изменились (или кодов ещё нет) — прочитать коды 03.
    /// `readPending` — заодно 07 (ожидающие подтверждения). Только чтение, стандарт OBD.
    private func checkEngineFaults(readPending: Bool) async {
        let r = await elm.send("0101")
        guard r.ok, let reply = r.reply,
              let data = OBD.positiveData(lines: reply.lines, request: [0x01, 0x01]),
              let st = EngineMILStatus(data: data) else { return }
        let changed = st.milOn != engineMIL || st.codeCount != lastEngineCodeCount
        engineMIL = st.milOn
        lastEngineCodeCount = st.codeCount

        var stored = liveEngineFaults.filter { !$0.pending }.map(\.code)
        var pending = liveEngineFaults.filter(\.pending).map(\.code)
        if st.codeCount == 0 {
            stored = []
        } else if changed || stored.isEmpty {
            let c = await elm.send("03")
            if c.ok, let rep = c.reply, let d = OBD.positiveData(lines: rep.lines, request: [0x03]) { stored = DTC.parseOBD(d) }
        }
        if readPending || changed {
            let p = await elm.send("07")
            if p.ok, let rep = p.reply, let d = OBD.positiveData(lines: rep.lines, request: [0x07]) {
                pending = DTC.parseOBD(d).filter { pc in !stored.contains { $0.code == pc.code } }
            }
        }
        let now = Date()
        func seen(_ c: DTC, _ isPending: Bool) -> Date {
            liveEngineFaults.first { $0.code.code == c.code && $0.pending == isPending }?.firstSeen ?? now
        }
        let next = stored.map { LiveEngineFault(code: $0, pending: false, firstSeen: seen($0, false)) }
            + pending.map { LiveEngineFault(code: $0, pending: true, firstSeen: seen($0, true)) }
        if next.map(\.id) != liveEngineFaults.map(\.id) || changed {
            log.write("engine_faults", ["mil": st.milOn, "count": st.codeCount,
                                        "stored": stored.map(\.code).joined(separator: ","),
                                        "pending": pending.map(\.code).joined(separator: ",")])
        }
        liveEngineFaults = next
    }

    // MARK: Игнорируемые ошибки (для конкретной машины)

    /// Коды, которые владелец решил не показывать (постоянные, известные): для каждой машины по VIN отдельно.
    /// Хранятся на телефоне. Не делают значок оранжевым и не входят в красное число; в отчётах остаются с пометкой.
    @Published private(set) var ignoredByVIN: [String: [String]] =
        (UserDefaults.standard.dictionary(forKey: "ignoredCodesByVIN") as? [String: [String]]) ?? [:]
    private var vinKey: String { knownVIN ?? "unknown" }
    var ignoredCodes: Set<String> { Set(ignoredByVIN[vinKey] ?? []) }
    func isIgnored(_ d: DTC) -> Bool { ignoredCodes.contains(d.code) }

    func setIgnored(_ code: String, _ on: Bool) {
        var list = ignoredByVIN[vinKey] ?? []
        if on { if !list.contains(code) { list.append(code) } } else { list.removeAll { $0 == code } }
        ignoredByVIN[vinKey] = list.isEmpty ? nil : list.sorted()
        defaults.set(ignoredByVIN, forKey: "ignoredCodesByVIN")
        log.write("code_ignored", ["code": code, "on": on])
    }

    /// Текущие ошибки двигателя без игнорируемых — по ним значок и блок «Текущие ошибки».
    var visibleLiveFaults: [LiveEngineFault] { liveEngineFaults.filter { !isIgnored($0.code) } }

    /// Последнее удаление этой текущей ошибки двигателя (экспресс-отчёт за последние 12 ч): что из него вышло и когда —
    /// чтобы у вернувшейся ошибки было видно «удаляли — вернулась», а не просто «активна» (решение владельца 20.11).
    func lastLiveClear(_ code: DTC) -> (outcome: ClearOutcome, at: Date)? {
        guard let r = reports.first(where: { $0.express == true }), Date().timeIntervalSince(r.date) < 12 * 3600,
              let m = r.modules.first(where: { $0.info.request == 0x7E0 }),
              let d = m.dtcs.first(where: { $0.code == code.code }), let o = m.clearOutcome(d) else { return nil }
        return (o, m.clearedAt ?? r.date)
    }
    /// Последний отчёт полной диагностики (экспресс-отчёты удаления текущих ошибок — не в счёт).
    var latestFullReport: DiagnosticReport? { reports.first { $0.express != true } }
    /// Красное число на кнопке: ошибки последней полной диагностики, которые есть сейчас, без игнорируемых.
    /// Число на значке двигателя — только текущие ошибки двигателя, без скрытых владельцем (решение владельца 20.11):
    /// ровно то, что видно в «Текущих ошибках». Ошибки прошлых отчётов на значок не влияют.
    var badgeCount: Int { visibleLiveFaults.count }

    // MARK: Диагностика (чтение и удаление ошибок)

    /// Состояние блока во время диагностики.
    enum ModuleScanState: Equatable {
        case waiting, checking, responded, refused(UInt8), noResponse
    }

    struct ModuleScanResult: Identifiable, Equatable {
        let info: ModuleInfo
        var state: ModuleScanState = .waiting
        var dtcs: [DTC] = []
        var partNumber: String?
        var software: String?
        var systemName: String?
        var id: UInt16 { info.request }
    }

    @Published private(set) var errorScanRunning = false
    @Published private(set) var errorScanModules: [ModuleScanResult] = []
    @Published private(set) var errorScanCurrent: String?
    /// Отчёт только что законченной диагностики — экран открывает его сам.
    @Published var lastFinishedReportID: UUID?
    private var errorScanTask: Task<Void, Never>?
    private var scanOBD: [String: DiagnosticReport.OBD] = [:]
    private var scanVIN: String?
    private var scanSnapshot = DiagnosticReport.Snapshot()

    /// История отчётов, новые сверху. На телефоне (Application Support), не в журнале: в отчёте VIN.
    @Published private(set) var reports: [DiagnosticReport] = []
    private static let maxReports = 100
    private static var reportsURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("diagnostic-reports.json")
    }

    func loadReports() {
        guard reports.isEmpty, let data = try? Data(contentsOf: Self.reportsURL),
              let list = try? JSONDecoder().decode([DiagnosticReport].self, from: data) else { return }
        reports = list
    }

    private func saveReports() {
        // Примерные отчёты (запуск с Mac или демо-режим) на телефон не пишем.
        guard !ProcessInfo.processInfo.arguments.contains("-demoDiagnostics"), stashedDiagnostics == nil else { return }
        let dir = Self.reportsURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(reports) {
            try? data.write(to: Self.reportsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func deleteReport(_ id: UUID) {
        reports.removeAll { $0.id == id }
        saveReports()
    }

    func setNote(_ note: String, report id: UUID) {
        guard let i = reports.firstIndex(where: { $0.id == id }) else { return }
        reports[i].note = note
        saveReports()
    }

    func report(_ id: UUID) -> DiagnosticReport? { reports.first { $0.id == id } }
    func previousReport(before id: UUID) -> DiagnosticReport? {
        guard let i = reports.firstIndex(where: { $0.id == id }), i + 1 < reports.count else { return nil }
        return reports[i + 1]
    }

    /// VIN машины: прочитан при открытии «Диагностики» или в последней диагностике. Хранится только на телефоне
    /// (UserDefaults), в журнал не пишется.
    @Published private(set) var storedVIN: String? = UserDefaults.standard.string(forKey: "vehicleVIN")
    @Published private(set) var vinReading = false
    /// Последняя попытка прочитать VIN не удалась (блок не ответил) — показать это, а не «прочитается позже».
    @Published private(set) var vinReadFailed = false
    var knownVIN: String? {
        // В демо — VIN примерных отчётов (вымышленный), а не своей машины.
        if stashedDiagnostics != nil { return reports.first { $0.vin != nil }?.vin }
        return storedVIN ?? reports.first { $0.vin != nil }?.vin
    }

    private func rememberVIN(_ vin: String) {
        storedVIN = vin
        defaults.set(vin, forKey: "vehicleVIN")
    }

    /// Автоматическое чтение VIN уже было на этом подключении (сбрасывается при новом подключении).
    /// Без этого (журнал тестировщика 17.12.2026): машина VIN не отдала → конец чтения снова включал
    /// `canScanErrors` → экран «Ошибки» запускал чтение заново — круг раз в секунду, опрос не начинался.
    private var vinAutoTried = false

    /// Прочитать VIN сам — при открытии «Ошибок» или когда появилась связь: один раз за подключение.
    /// Не вышло — дальше только кнопкой ↻ (`readVIN()`).
    func readVINIfNeeded() {
        guard storedVIN == nil, !vinAutoTried, canScanErrors, !errorScanRunning else { return }
        vinAutoTried = true
        readVIN()
    }

    /// Прочитать VIN одним стандартным запросом к двигателю (`0902`) — сам один раз за подключение и по кнопке.
    /// Опрос на секунду встаёт на паузу.
    func readVIN() {
        guard canScanErrors, !errorScanRunning, !vinReading else { return }
        vinReading = true
        Task { [weak self] in
            guard let self else { return }
            await pausePolling(reason: "read_vin")
            for c in ["ATE0", "ATS0", "ATH0", "ATSH7E0"] { _ = await scanSend(c) }
            let v = await scanSend("0902", timeout: 4)
            var vin: String?
            if v.ok, let reply = v.reply, let data = OBD.positiveData(lines: reply.lines, request: [0x09, 0x02]) {
                vin = ModuleIdentification.vin([0x49, 0x02] + data)
            }
            if let vin { rememberVIN(vin) }
            vinReadFailed = vin == nil
            log.write("vin_read", ["read": vin != nil, "status": v.failure ?? v.reply?.status.rawValue ?? "?", "length": v.raw.count])
            vinReading = false
            resumePolling()
        }
    }

    /// Диагностика возможна, когда приложение на связи с машиной и опрос идёт (адаптер один на всех).
    /// Двигатель может работать: ошибки только читаются.
    var canScanErrors: Bool { connectedToCar && !clearing && !vinReading }

    /// На связи с машиной (опрос идёт). Не зависит от коротких пауз на чтение VIN/удаление — чтобы экран не «прыгал».
    var connectedToCar: Bool {
        running && linkState == .ready && !parked && !adapterIdle && releasedUntil == nil && !demo
    }

    /// Двигатель заглушен, зажигание включено: блоки отвечают, обороты 0, машина стоит.
    var engineOffIgnitionOn: Bool {
        guard let r = rpm else { return false }
        return r < EngineStopDetector.stoppedBelowRPM && (speedKmh ?? 0) < 1
    }

    /// Условие удаления — что сделать владельцу или что всё готово (подпись под кнопками «Удалить…»).
    var clearConditionText: String {
        if !connectedToCar { return String(localized: "Нужна связь с машиной: включите мониторинг, зажигание включено.") }
        if errorScanRunning || clearing { return String(localized: "Дождитесь окончания текущей операции.") }
        if !engineOffIgnitionOn { return String(localized: "Заглушите двигатель, зажигание оставьте включённым.") }
        return String(localized: "Двигатель заглушен, зажигание включено — можно удалять.")
    }

    /// Удалить можно только с заглушенным двигателем и включённым зажиганием, на связи, не во время диагностики.
    var canClearCodes: Bool { canScanErrors && !errorScanRunning && !clearing && engineOffIgnitionOn }

    // MARK: Уровень масла по методике JLR — автозамер

    /// Сразу после настройки адаптера, до круга опроса: на зажигании без пуска адаптер живёт 6–30 с (журналы 05.12.2026).
    /// Первый `010C` под адресом двигателя; ответ разбирает `oilJLRAfterRPM`. Возвращает выставленный адрес блока.
    private func autoOilJLR() async -> String? {
        guard !demo, !onEmulator, running, !Task.isCancelled else { return nil }
        let h = await elm.send("ATSH7E0")
        guard h.ok else { return nil }
        let r = await elm.send("010C")
        record(r, isPoll: true)
        await oilJLRAfterRPM(r)
        return "ATSH7E0"
    }

    /// Ответ на `010C` под адресом двигателя (до круга опроса и в каждом круге, пока решение не принято — `OilJLR.AutoWatch`).
    /// На зажигании без пуска блок просыпается через 4–50 с после адаптера (журналы 24.11–12.12.2026), поэтому
    /// решение — по первому ответу «обороты 0» за подключение. Обороты 0 и с остановки 15 мин и больше —
    /// один раз `2203E6`, `2203F2`, `015C`; адрес блока не меняется.
    private func oilJLRAfterRPM(_ r: ELMSession.Result) async {
        guard !demo, !onEmulator, running, !Task.isCancelled else { return }
        switch oilJLRWatch.noteRPM(answered: r.ok, rpm: r.ok ? rpm : nil) {
        case .done:
            return
        case .wait:
            if !oilJLRWatch.waitLogged {
                oilJLRWatch.waitLogged = true
                log.write("oil_level_jlr_wait", ["status": r.failure ?? r.reply?.status.rawValue ?? "?"])
            }
            return
        case .decide:
            break
        }
        guard let rpmNow = rpm else { return }
        let now = Date()
        let stop = OilJLR.stopMoment(lastEngineOffAt: lastEngineOffAt, lastRunSeenAt: lastEngineRunSeenAt)
        guard let decision = OilJLR.autoDecision(rpm: rpmNow, stop: stop.date, now: now, savedForStop: oilJLRSavedForStop)
        else { oilJLRWatch.noteResult(nil); return }
        let standing = OilJLR.standingMinutes(lastEngineOffAt: stop.date, now: now)
        var f: [String: Any] = ["rpm": Int(rpmNow), "standing_min": standing ?? -1, "stop_exact": stop.exact,
                                "wait_s": oilJLRConnectedAt.map { Int(now.timeIntervalSince($0)) } ?? -1,
                                "attempt": oilJLRWatch.attempts + 1, "sensor_alive": oilJLRWatch.sensorAlive]
        switch decision {
        case .alreadySaved:
            oilJLRWatch.noteResult(nil)
            return
        case .tooEarly:
            f["result"] = OilJLR.Result.tooEarly.rawValue
            log.write("oil_level_jlr", f)
            oilJLRWatch.noteResult(.tooEarly)
            return
        case .measure:
            break
        }
        var raw: [String: String] = [:]
        var s = HealthSnapshot()
        var levelAnswered = false
        for cmd in OilJLR.commands {
            let r = await elm.send(cmd, timeout: 2)
            if let rep = r.reply, let d = OBD.positiveData(lines: rep.lines, request: HealthDecoder.request(cmd)) {
                raw[cmd] = d.map { String(format: "%02X", $0) }.joined()
                if cmd == "2203E6" { levelAnswered = true }
                if let pc = vehicleProfile?.command(cmd) { ProfileDecoder.apply(pc, data: d, to: &s) }
                else { HealthDecoder.apply(cmd, data: d, to: &s) }
            } else {
                raw[cmd] = r.failure ?? (r.raw.uppercased().contains("NO DATA") ? "no_data" : "neg")
            }
        }
        let t = await elm.send("015C", timeout: 2)
        record(t, isPoll: true)
        let oil = t.ok ? OilJLR.oilTemperature(oilC) : nil
        let level = levelAnswered ? s.oilLevelMM : nil
        let result = OilJLR.result(levelMM: level)
        f["result"] = result.rawValue
        f["level_mm"] = level ?? -1
        f["volume_l"] = s.oilVolumeL ?? -1
        f["raw_03E6"] = raw["2203E6"] ?? ""
        f["raw_03F2"] = raw["2203F2"] ?? ""
        f["oil_c"] = oil ?? -99
        log.write("oil_level_jlr", f)
        _ = oilJLRWatch.noteOilTemp(oil)
        oilJLRWatch.noteResult(result)
        if result == .saved, let lvl = level {
            let sample = OilJLRSample(date: now, levelMM: lvl, volumeL: s.oilVolumeL, standingMin: standing, oilC: oil,
                                      odometerKm: health.odometerKm, stopExact: stop.date == nil ? nil : stop.exact)
            oilJLRHistory = OilJLR.appending(sample, to: oilJLRHistory)
            saveJSON(oilJLRHistory, "oilJLRHistory")
            oilJLRSavedForStop = stop.date
            UserDefaults.standard.set(stop.date, forKey: "oilJLRSavedForStop")
        }
    }

    /// `015C` в круге опроса: автозамер ответил 0 и ждёт, пока датчик масла оживёт (`OilJLR.AutoWatch.noteOilTemp`).
    /// Ожил при оборотах 0 — запись `oil_level_jlr_sensor`, на следующем `010C` замер повторяется.
    private func oilJLRSensorCheck() {
        guard let r = rpm, r < EngineStopDetector.stoppedBelowRPM else { return }
        let c = OilJLR.oilTemperature(oilC)
        guard oilJLRWatch.noteOilTemp(c), let c else { return }
        log.write("oil_level_jlr_sensor", ["oil_c": Int(c.rounded()),
                                           "wait_s": oilJLRConnectedAt.map { Int(Date().timeIntervalSince($0)) } ?? -1])
    }

    func startErrorScan() {
        guard canScanErrors, !errorScanRunning else { return }
        errorScanRunning = true
        errorScanModules = ModuleCatalog.all.map { ModuleScanResult(info: $0) }
        scanOBD = [:]
        scanVIN = nil
        scanSnapshot = currentSnapshot()
        errorScanCurrent = nil
        log.write("dtc_scan_start", ["modules": ModuleCatalog.all.count, "rpm": rpm ?? -1])
        errorScanTask = Task { [weak self] in
            await self?.pausePolling(reason: "error_scan")
            await self?.runErrorScan()
            self?.finishErrorScan(reason: Task.isCancelled ? "cancelled" : "done")
        }
    }

    func stopErrorScan() {
        guard errorScanRunning else { return }
        errorScanTask?.cancel()
    }

    private func currentSnapshot() -> DiagnosticReport.Snapshot {
        var s = DiagnosticReport.Snapshot()
        s.sootGrams = soot?.grams
        s.fillPercent = triggerPercent
        s.regen = regen == .unknown ? nil : regenTitle
        s.exhaustMaxC = exhaust?.maxCelsius
        s.deltaKPa = dpfPressure?.deltaKPa.map { DPFZero.corrected($0, state: dpZero) }
        s.oilC = oilC
        s.coolantC = coolantC
        s.atfC = atfC
        s.boardVolts = boardV
        s.rpm = rpm
        return s
    }

    /// Опрос — на паузу: адаптер отвечает одной программе и на одну команду за раз.
    /// Важно (найдено на эмуляторе 20.11): ответ на последнюю команду опроса ещё летит — если сразу слать свою
    /// команду, он придёт ей, и дальше весь обмен идёт со сдвигом на одну команду. Поэтому — дождаться, пока
    /// адаптер договорит, выбросить опоздавшее и проверить, что адаптер отвечает «в такт» (ATE0 → OK).
    private func pausePolling(reason: String) async {
        pollTask?.cancel()
        pollTask = nil
        elm.cancelAll(reason: reason)
        for attempt in 1...3 {
            try? await Task.sleep(for: .milliseconds(600))
            elm.discardPending()
            let r = await elm.send("ATE0", timeout: 2)
            let clean = r.raw.uppercased().filter { $0.isLetter || $0.isNumber }
            if r.failure == nil, clean == "OK" || clean == "ATE0OK" { return }
            log.write("elm_resync", ["reason": reason, "attempt": attempt, "got_length": r.raw.count])
        }
    }

    /// Опрос — обратно, если связь есть.
    private func resumePolling() {
        guard running, linkState == .ready, !adapterIdle, releasedUntil == nil else { return }
        pollTask?.cancel()
        pollTask = Task { [weak self] in await self?.runSession() }
    }

    private func finishErrorScan(reason: String) {
        guard errorScanRunning else { return }
        errorScanRunning = false
        errorScanCurrent = nil
        errorScanTask = nil
        let modules = errorScanModules.compactMap { m -> DiagnosticReport.Module? in
            switch m.state {
            case .waiting, .checking, .noResponse: return nil
            case .responded:
                return .init(info: m.info, answered: true, dtcs: m.dtcs, partNumber: m.partNumber,
                             software: m.software, systemName: m.systemName)
            case .refused(let nrc):
                return .init(info: m.info, answered: true, refusal: nrc, partNumber: m.partNumber,
                             software: m.software, systemName: m.systemName)
            }
        }
        var report = DiagnosticReport(vin: scanVIN, modules: modules,
                                      engineOBD: scanOBD["7E0"] ?? .init(), transmissionOBD: scanOBD["7E1"] ?? .init(),
                                      snapshot: scanSnapshot, interrupted: reason != "done")
        // Коды, которые раньше удаляли, а сейчас они снова есть, — «появилась снова» (оранжевая).
        report.markReappeared(history: reports)
        log.write("dtc_scan_done", [
            "reason": reason,
            "answered": modules.map(\.info.requestHex).joined(separator: ","),
            "codes": report.codeCount,
            "vin_read": scanVIN != nil,
        ])
        // Отчёт сохраняем, если хоть что-то ответило (остановили на первом блоке — пустой отчёт не нужен).
        if !modules.isEmpty || report.engineOBD.answered {
            reports.insert(report, at: 0)
            if reports.count > Self.maxReports { reports.removeLast(reports.count - Self.maxReports) }
            saveReports()
            lastFinishedReportID = report.id
        }
        scanVIN = nil
        resumePolling()
    }

    /// Команда диагностики: правило ErrorScanPolicy (или ClearCodesPolicy для удаления);
    /// если адаптер ещё занят последней командой опроса — подождать.
    private func scanSend(_ c: String, timeout: Double = 3,
                          policy: @escaping (String) -> CommandSafety.Verdict = ErrorScanPolicy.check) async -> ELMSession.Result {
        var r = await elm.send(c, timeout: timeout, policy: policy)
        var tries = 0
        while r.failure == "busy", tries < 10, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
            r = await elm.send(c, timeout: timeout, policy: policy)
            tries += 1
        }
        return r
    }

    private func scanText(_ r: ELMSession.Result, did: UInt16) -> String? {
        guard r.ok, let reply = r.reply,
              let data = OBD.positiveData(lines: reply.lines, request: [0x22, UInt8(did >> 8), UInt8(did & 0xFF)])
        else { return nil }
        return ModuleIdentification.text([0x62, UInt8(did >> 8), UInt8(did & 0xFF)] + data, did: did)
    }

    /// Сырой ответ для журнала (ошибки — не личные данные); всё, что похоже на ответ с VIN/идентификатором, — скрыто.
    private func scanRaw(_ r: ELMSession.Result) -> String {
        if IdentifierRedaction.looksLikeIdentifierResponse(r.raw) || ModuleIdentification.looksLikeVIN(r.raw) {
            return IdentifierRedaction.placeholder(forLength: r.raw.count)
        }
        return String(r.raw.prefix(400))
    }

    /// Адаптер — на один блок: адрес, приём только от него, управление потоком длинных ответов.
    private func selectModule(_ info: ModuleInfo, policy: @escaping (String) -> CommandSafety.Verdict = ErrorScanPolicy.check) async {
        for c in ["ATSH" + info.requestHex, "ATFCSH" + info.requestHex, "ATFCSD300000", "ATFCSM1",
                  "ATCRA" + info.responseHex] {
            _ = await scanSend(c, policy: policy)
        }
    }

    private func releaseModule() async {
        _ = await scanSend("ATAR")
        _ = await scanSend("ATFCSM0")
    }

    /// Чтение ошибок блока: 19 02 AF, при отказе — AC. (коды или nil, код отказа, результат).
    private func readModuleCodes() async -> (dtcs: [DTC]?, nrc: UInt8?, result: ELMSession.Result) {
        var r = await scanSend("1902AF")
        var nrc = r.reply.flatMap { OBD.negativeCode(lines: $0.lines, service: 0x19) }
        if nrc != nil {
            r = await scanSend("1902AC")
            nrc = r.reply.flatMap { OBD.negativeCode(lines: $0.lines, service: 0x19) }
        }
        let payload = r.reply.map { OBD.payloads($0.lines) }?.first { $0.count >= 3 && $0[0] == 0x59 && $0[1] == 0x02 }
        return (payload.flatMap { DTC.parseUDS($0) }, nrc, r)
    }

    private func runErrorScan() async {
        for c in ["ATE0", "ATS0", "ATH0"] { _ = await scanSend(c) }

        // 1. Стандарт OBD: двигатель и коробка — сохранённые, ожидающие, постоянные.
        for ecu in ["7E0", "7E1"] {
            guard !Task.isCancelled else { return }
            errorScanCurrent = ecu == "7E0" ? String(localized: "OBD: двигатель") : String(localized: "OBD: коробка")
            _ = await scanSend("ATSH" + ecu)
            var codes = DiagnosticReport.OBD()
            for (svc, byte) in [("03", UInt8(0x03)), ("07", UInt8(0x07)), ("0A", UInt8(0x0A))] {
                let r = await scanSend(svc)
                var found: [DTC] = []
                if r.ok, let reply = r.reply, let data = OBD.positiveData(lines: reply.lines, request: [byte]) {
                    codes.answered = true
                    found = DTC.parseOBD(data)
                }
                switch svc {
                case "03": codes.stored = found
                case "07": codes.pending = found
                default: codes.permanent = found
                }
                log.write("dtc_obd", ["ecu": ecu, "svc": svc, "status": r.failure ?? r.reply?.status.rawValue ?? "?",
                                      "codes": found.map(\.display).joined(separator: ","), "raw": scanRaw(r)])
            }
            scanOBD[ecu] = codes
        }

        // 2. VIN — стандартный запрос к двигателю. Только в отчёт, в журнал — нет.
        guard !Task.isCancelled else { return }
        errorScanCurrent = "VIN"
        _ = await scanSend("ATSH7E0")
        let v = await scanSend("0902", timeout: 4)
        if v.ok, let reply = v.reply, let data = OBD.positiveData(lines: reply.lines, request: [0x09, 0x02]) {
            scanVIN = ModuleIdentification.vin([0x49, 0x02] + data)
            if let vin = scanVIN { rememberVIN(vin) }
        }
        log.write("dtc_vin", ["read": scanVIN != nil, "status": v.failure ?? v.reply?.status.rawValue ?? "?",
                              "length": v.raw.count])

        // 3. Каждый блок по адресу из перехвата Car Scanner. Перебора нет: только адреса из таблицы.
        for i in errorScanModules.indices {
            guard !Task.isCancelled, linkState == .ready else { return }
            let info = errorScanModules[i].info
            errorScanModules[i].state = .checking
            errorScanCurrent = info.name(russian: AppLanguage.isRussian)
            await selectModule(info)
            let (dtcs, nrc, r) = await readModuleCodes()
            var fields: [String: Any] = ["addr": info.requestHex, "status": r.failure ?? r.reply?.status.rawValue ?? "?",
                                         "raw": scanRaw(r), "latency_ms": r.latencyMs]
            if let dtcs {
                errorScanModules[i].state = .responded
                errorScanModules[i].dtcs = dtcs
                fields["codes"] = dtcs.map(\.display).joined(separator: ",")
            } else if let nrc {
                errorScanModules[i].state = .refused(nrc)
                fields["nrc"] = String(format: "%02X", nrc)
            } else {
                errorScanModules[i].state = .noResponse
            }
            if errorScanModules[i].state != .noResponse {
                let part = scanText(await scanSend("22F113"), did: 0xF113)
                let sw = scanText(await scanSend("22F188"), did: 0xF188)
                let sys = scanText(await scanSend("22F197"), did: 0xF197)
                errorScanModules[i].partNumber = part
                errorScanModules[i].software = sw
                errorScanModules[i].systemName = sys
                for (k, val) in [("part", part), ("software", sw), ("system", sys)] {
                    if let val, !ModuleIdentification.looksLikeVIN(val) { fields[k] = val }
                }
            }
            await releaseModule()
            log.write("dtc_module", fields)
        }
        _ = await scanSend("ATSH7E0")
    }

    // Удаление

    @Published private(set) var clearing = false {
        didSet { if !clearing { clearingCodes = [] } }
    }
    /// Какие коды удаляются сейчас (`display` и код без типа) — у каждого виден индикатор «Удаляю…».
    @Published private(set) var clearingCodes: Set<String> = []
    @Published private(set) var clearingCurrent: String?

    /// Удалить ошибки блоков последнего отчёта: по очереди каждому блоку из списка (не «всем сразу» по 7DF).
    /// Только при заглушенном двигателе и включённом зажигании; коды уже сохранены в отчёте. После удаления —
    /// повторное чтение: что вернулось сразу, то неисправно прямо сейчас.
    func clearCodes(modules requests: [UInt16]) {
        guard canClearCodes, let report = latestFullReport, !requests.isEmpty else { return }
        clearing = true
        clearingCodes = Set(report.modules.filter { requests.contains($0.info.request) }.flatMap { m in
            m.dtcs.filter { m.clearOutcome($0) != .erased }.flatMap { [$0.display, $0.code] } })
        clearResult = nil
        log.write("dtc_clear_start", ["modules": requests.map { String(format: "%03X", $0) }.joined(separator: ","),
                                      "rpm": rpm ?? -1])
        Task { [weak self] in
            guard let self else { return }
            await pausePolling(reason: "clear_codes")
            var updated = report
            var touched: [Int] = []
            for c in ["ATE0", "ATS0", "ATH0"] { _ = await scanSend(c) }
            for req in requests {
                guard linkState == .ready, let mi = updated.modules.firstIndex(where: { $0.info.request == req }) else { continue }
                let (back, failure) = await clearModule(updated.modules[mi].info)
                if let failure {
                    // Не удалено: все коды блока, которые сейчас в нём есть, — «не удалена» с причиной.
                    var f = updated.modules[mi].clearFailures ?? [:]
                    for d in updated.modules[mi].dtcs where updated.modules[mi].clearOutcome(d) != .erased { f[d.display] = failure }
                    updated.modules[mi].clearFailures = f
                } else {
                    updated.modules[mi].clearedAt = Date()
                    updated.modules[mi].returnedAfterClear = back ?? []
                    updated.modules[mi].clearTargets = nil   // весь блок
                    updated.modules[mi].clearFailures = nil
                }
                touched.append(mi)
            }
            clearResult = Self.clearSummary(touched.map { updated.modules[$0] },
                                            scope: requests.count > 1 ? .all : .module(requests[0]))
            _ = await scanSend("ATSH7E0")
            if let i = reports.firstIndex(where: { $0.id == updated.id }) {
                reports[i] = updated
                saveReports()
            }
            // Двигатель: в «Текущих ошибках» остаются коды, которые блок видит после удаления (или все, если не удалось).
            let engineNow: [DTC]? = updated.modules.first { $0.info.request == 0x7E0 && requests.contains(0x7E0) }.map { m in
                (m.clearFailures ?? [:]).isEmpty ? (m.returnedAfterClear ?? []) : m.dtcs
            }
            finishClearing(engineNow: engineNow)
        }
    }

    /// Итог последнего удаления — показывается на месте того, что удаляли (текущие ошибки двигателя, карточка блока,
    /// кнопка «Удалить все ошибки»), в рамке: зелёной — всё удалено, красной — нет (решение владельца 20.11).
    struct ClearResult: Equatable {
        enum Scope: Equatable { case live, module(UInt16), all }
        let scope: Scope
        let text: String
        let ok: Bool
        /// Какие коды удаляли (`display`) — у каждого итог на его месте.
        var codes: [String] = []
    }
    @Published var clearResult: ClearResult? {
        didSet { if clearResult != oldValue { resultDismissed = [] } }
    }
    /// Коды, у которых итог уже убрали «Понятно».
    @Published var resultDismissed: Set<String> = []
    /// Порядок текущих ошибок до удаления — чтобы удалённая показывала итог на своём месте.
    @Published var liveClearOrder: [String] = []

    /// «Понятно» у одного кода; когда убраны все — итога больше нет.
    func dismissResult(_ display: String) {
        resultDismissed.insert(display)
        if let r = clearResult, Set(r.codes).isSubset(of: resultDismissed) { clearResult = nil }
    }

    /// Итог удаления для окна: «Удалено 2 из 3. Не удалены: B1A01-12 — блок продолжает видеть неисправность…».
    static func clearSummary(_ mods: [DiagnosticReport.Module], only: String? = nil, scope: ClearResult.Scope) -> ClearResult {
        var total = 0, erased = 0
        var failed: [(String, ClearFailure)] = []
        for m in mods {
            for d in m.dtcs where only == nil || d.display == only {
                total += 1
                switch m.clearOutcome(d) {
                case .erased?: erased += 1
                case .failed(let f)?: failed.append((d.display, f))
                default: break
                }
            }
        }
        var parts: [String] = []
        if only == nil || erased > 0 { parts.append(String(localized: "Удалено: \(erased) из \(total).")) }
        for f in Set(failed.map(\.1)).sorted(by: { $0.rawValue < $1.rawValue }) {
            let list = failed.filter { $0.1 == f }.map(\.0).joined(separator: ", ")
            parts.append(String(localized: "Не удалены: \(list) — \(ClearFailureText.reason(f))."))
        }
        let codes = mods.flatMap { m in m.dtcs.filter { only == nil || $0.display == only }.map(\.display) }
        return ClearResult(scope: scope, text: parts.joined(separator: " "), ok: failed.isEmpty && erased == total, codes: codes)
    }

    /// Удалить одну ошибку блока: `14` + номер ошибки (3 байта). Если блок не умеет по одной — сообщение
    /// «удаляет только все ошибки сразу». После — повторное чтение блока.
    func clearSingleCode(module request: UInt16, code: DTC) {
        guard canClearCodes, let report = latestFullReport,
              let mi = report.modules.firstIndex(where: { $0.info.request == request }),
              let num = code.udsNumber else { return }
        clearing = true
        clearingCodes = [code.display, code.code]
        clearResult = nil
        log.write("dtc_clear_start", ["modules": String(format: "%03X", request), "code": code.display, "rpm": rpm ?? -1])
        Task { [weak self] in
            guard let self else { return }
            await pausePolling(reason: "clear_one")
            var updated = report
            let info = updated.modules[mi].info
            clearingCurrent = info.name(russian: AppLanguage.isRussian)
            for c in ["ATE0", "ATS0", "ATH0"] { _ = await scanSend(c) }
            await selectModule(info, policy: ClearCodesPolicy.check)
            let cmd = "14" + num.map { String(format: "%02X", $0) }.joined()
            let r = await scanSend(cmd, timeout: 4, policy: ClearCodesPolicy.check)
            let positive = r.reply.map { OBD.payloads($0.lines) }?.contains { $0.first == 0x54 } ?? false
            let nrc = r.reply.flatMap { OBD.negativeCode(lines: $0.lines, service: 0x14) }
            await releaseModule()
            if positive {
                await selectModule(info)
                let (now, _, _) = await readModuleCodes()
                await releaseModule()
                updated.modules[mi].clearedAt = Date()
                updated.modules[mi].returnedAfterClear = now ?? []
                updated.modules[mi].clearTargets = Array(Set((updated.modules[mi].clearTargets ?? []) + [code.display])).sorted()
                updated.modules[mi].clearFailures?[code.display] = nil
            } else {
                // Отказ запоминаем в отчёте: «не удалена» у кода; если блок не умеет по одной — дальше для него
                // только «Все ошибки блока».
                let failure: ClearFailure = nrc == nil ? .noAnswer
                    : [0x11, 0x12, 0x31].contains(nrc!) ? .singleUnsupported : .refused
                if failure == .singleUnsupported { updated.modules[mi].singleClearUnsupported = true }
                var f = updated.modules[mi].clearFailures ?? [:]
                f[code.display] = failure
                updated.modules[mi].clearFailures = f
            }
            clearResult = Self.clearSummary([updated.modules[mi]], only: code.display, scope: .module(request))
            var fields: [String: Any] = ["addr": info.requestHex, "code": code.display, "positive": positive]
            if let nrc { fields["nrc"] = String(format: "%02X", nrc) }
            log.write("dtc_clear_one", fields)
            _ = await scanSend("ATSH7E0")
            if let i = reports.firstIndex(where: { $0.id == updated.id }) {
                reports[i] = updated
                saveReports()
            }
            finishClearing(engineNow: request == 0x7E0 ? (updated.modules[mi].returnedAfterClear ?? updated.modules[mi].dtcs) : nil)
        }
    }

    /// Удалить текущие ошибки двигателя (замеченные во время мониторинга) — без полной диагностики.
    /// Те же условия и команды, что у «Удалить ошибки блока»; результат сохраняется экспресс-отчётом в истории.
    /// `only` — удалить одну текущую ошибку (`14` + номер, тип 00); `nil` — все ошибки двигателя.
    func clearLiveEngineFaults(only: DTC? = nil) {
        guard canClearCodes, !liveEngineFaults.isEmpty, let info = ModuleCatalog.module(request: 0x7E0) else { return }
        if let only {
            clearLiveSingle(only, info: info)
            return
        }
        clearing = true
        clearingCodes = Set(liveEngineFaults.map(\.code.code))
        clearResult = nil
        liveClearOrder = liveEngineFaults.map(\.code.code)
        let codes = liveEngineFaults.map(\.code)
        let snapshot = currentSnapshot()
        log.write("dtc_clear_start", ["modules": "7E0", "rpm": rpm ?? -1, "express": true])
        Task { [weak self] in
            guard let self else { return }
            await pausePolling(reason: "clear_live")
            for c in ["ATE0", "ATS0", "ATH0"] { _ = await scanSend(c) }
            let (back, failure) = await clearModule(info)
            _ = await scanSend("ATSH7E0")
            var m = DiagnosticReport.Module(info: info, answered: true, dtcs: codes)
            if let failure {
                m.clearFailures = Dictionary(uniqueKeysWithValues: codes.map { ($0.display, failure) })
            } else {
                m.clearedAt = Date()
                m.returnedAfterClear = back ?? []
            }
            clearResult = Self.clearSummary([m], scope: .live)
            let rep = DiagnosticReport(vin: knownVIN, modules: [m], snapshot: snapshot, express: true)
            reports.insert(rep, at: 0)
            saveReports()
            // Не удалось — все текущие ошибки остаются; удалось — остаются только те, что блок видит при повторном чтении.
            finishClearing(engineNow: failure != nil ? codes : (back ?? []))
        }
    }

    /// Одна текущая ошибка двигателя: `14` + номер (тип 00), повторное чтение блока. Удалена — уходит из «Текущих ошибок»
    /// в отчёт об удалении; не удалена — остаётся с причиной; остальные текущие ошибки не трогаются.
    private func clearLiveSingle(_ code: DTC, info: ModuleInfo) {
        guard let num = DTC(code: code.code, failureType: 0x00).udsNumber else { return }
        clearing = true
        clearingCodes = [code.code]
        clearResult = nil
        liveClearOrder = liveEngineFaults.map(\.code.code)
        let snapshot = currentSnapshot()
        log.write("dtc_clear_start", ["modules": "7E0", "code": code.code, "rpm": rpm ?? -1, "express": true])
        Task { [weak self] in
            guard let self else { return }
            await pausePolling(reason: "clear_live_one")
            for c in ["ATE0", "ATS0", "ATH0"] { _ = await scanSend(c) }
            clearingCurrent = info.name(russian: AppLanguage.isRussian)
            await selectModule(info, policy: ClearCodesPolicy.check)
            let cmd = "14" + num.map { String(format: "%02X", $0) }.joined()
            let r = await scanSend(cmd, timeout: 4, policy: ClearCodesPolicy.check)
            let positive = r.reply.map { OBD.payloads($0.lines) }?.contains { $0.first == 0x54 } ?? false
            let nrc = r.reply.flatMap { OBD.negativeCode(lines: $0.lines, service: 0x14) }
            await releaseModule()
            await selectModule(info)
            let (now, _, _) = await readModuleCodes()
            await releaseModule()
            _ = await scanSend("ATSH7E0")
            var m = DiagnosticReport.Module(info: info, answered: true, dtcs: [code])
            if positive {
                m.clearedAt = Date()
                m.clearTargets = [code.display]
                m.returnedAfterClear = now ?? []
            } else {
                let failure: ClearFailure = nrc == nil ? .noAnswer : [0x11, 0x12, 0x31].contains(nrc!) ? .singleUnsupported : .refused
                m.clearFailures = [code.display: failure]
            }
            var fields: [String: Any] = ["addr": "7E0", "code": code.display, "positive": positive]
            if let nrc { fields["nrc"] = String(format: "%02X", nrc) }
            log.write("dtc_clear_one", fields)
            clearResult = Self.clearSummary([m], scope: .live)
            reports.insert(DiagnosticReport(vin: knownVIN, modules: [m], snapshot: snapshot, express: true), at: 0)
            saveReports()
            // В «Текущих ошибках» остаются коды, которые блок видит после удаления (остальные текущие — тоже).
            finishClearing(engineNow: now ?? liveEngineFaults.map(\.code))
        }
    }

    /// Удалить один блок: 14FFFFFF (+ 04 у двигателя и коробки), затем повторное чтение — что вернулось сразу.
    private func clearModule(_ info: ModuleInfo) async -> (back: [DTC]?, failure: ClearFailure?) {
        clearingCurrent = info.name(russian: AppLanguage.isRussian)
        await selectModule(info, policy: ClearCodesPolicy.check)
        let r = await scanSend("14FFFFFF", timeout: 4, policy: ClearCodesPolicy.check)
        let positive = r.reply.map { OBD.payloads($0.lines) }?.contains { $0.first == 0x54 } ?? false
        let nrc = r.reply.flatMap { OBD.negativeCode(lines: $0.lines, service: 0x14) }
        await releaseModule()
        // Двигатель и коробка — ещё и стандартная очистка OBD (её коды и стоп-кадры).
        var obdCleared: Bool?
        if info.request == 0x7E0 || info.request == 0x7E1 {
            _ = await scanSend("ATSH" + info.requestHex)
            let o = await scanSend("04", timeout: 4, policy: ClearCodesPolicy.check)
            obdCleared = o.reply.map { OBD.payloads($0.lines) }?.contains { $0.first == 0x44 } ?? false
        }
        await selectModule(info)
        let (back, _, _) = await readModuleCodes()
        await releaseModule()
        var fields: [String: Any] = ["addr": info.requestHex, "positive": positive,
                                     "returned": (back ?? []).map(\.display).joined(separator: ",")]
        if let nrc { fields["nrc"] = String(format: "%02X", nrc) }
        if let obdCleared { fields["obd_cleared"] = obdCleared }
        log.write("dtc_clear", fields)
        // Блок не подтвердил удаление и стандартная очистка OBD тоже не прошла — не удалено: отказ или молчание.
        if positive || obdCleared == true { return (back, nil) }
        return (back, nrc != nil ? .refused : .noAnswer)
    }

    /// `engineNow` — коды двигателя при повторном чтении после удаления (`nil` — двигатель не удаляли): из «Текущих
    /// ошибок» уходят только те, которых там нет; неудалённые остаются (раньше список очищался целиком, и неудалённая
    /// ошибка пропадала до следующего опроса — найдено владельцем 20.11).
    private func finishClearing(engineNow: [DTC]?) {
        clearing = false
        clearingCurrent = nil
        if let engineNow {
            liveEngineFaults = liveEngineFaults.filter { f in engineNow.contains { $0.code == f.code.code } }
            if liveEngineFaults.isEmpty { engineMIL = false }
            lastEngineCodeCount = -1
        }
        log.write("dtc_clear_done")
        resumePolling()
    }


    // MARK: Пауза для Car Scanner

    /// Пришёл ответ без нашего запроса. Поток таких ответов — с адаптером говорит другое приложение:
    /// уйти на паузу, как по кнопке, и сказать об этом (решение владельца 12.12.2026).
    private func foreignReplySeen() {
        guard running, releasedUntil == nil, linkState == .ready else { foreignReplies.reset(); return }
        guard foreignReplies.note(at: ProcessInfo.processInfo.systemUptime) else { return }
        log.write("foreign_replies_detected", ["threshold": foreignReplies.threshold,
                                               "window_s": Int(foreignReplies.window)])
        releaseForCarScanner(auto: true)
        speaker.notify(String(localized: "С адаптером работает другое приложение (Car Scanner). DPF Car Monitor поставил мониторинг на паузу и вернётся, когда адаптер освободится."),
                       sound: false)
    }

    /// Отпустить адаптер на `releaseMinutes`: отключиться, чтобы Car Scanner мог подключиться.
    /// По окончании — вернуться, но только если адаптер не занят другим приложением.
    /// `auto` — пауза поставлена самим приложением (поток чужих ответов), а не кнопкой.
    func releaseForCarScanner(auto: Bool = false) {
        guard running, releasedUntil == nil else { return }
        foreignReplies.reset()
        autoRelease = auto
        let until = Date().addingTimeInterval(Double(releaseMinutes) * 60)
        releasedUntil = until
        clearLiveTemps()
        parkTask?.cancel(); parkTask = nil
        pollTask?.cancel(); pollTask = nil
        elm.cancelAll(reason: "released_for_other_app")
        if regenFSM.wasActiveBeforeLoss { regenTracker.linkLost(at: Date()) }
        regenFSM.linkLost()
        regen = .unknown
        link.disconnect()
        // В фоне приложение уснёт (адаптер отпущен — Bluetooth не будит, тихого звука нет): по окончании
        // паузы — уведомление, по нажатию мониторинг вернётся. Страховка: события Bluetooth о том,
        // что Car Scanner отключился от адаптера, будят приложение (см. otherAppConnectionEvent).
        otherAppConnectedDuringRelease = false
        releaseStartedAt = Date()
        speaker.scheduleReleaseEnd(at: until)
        link.watchConnectionEvents(true)
        activity.update(activityState(), force: true)
        log.write("released_for_car_scanner", ["minutes": releaseMinutes, "auto": auto])
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            // В фоне таймер срабатывает, только когда iOS сама разбудит приложение, — пишем, насколько позже.
            self?.log.write("release_timer_fired", ["late_s": Int(-until.timeIntervalSinceNow)])
            await self?.reclaimWhenFree()
        }
    }

    /// Событие Bluetooth во время паузы: другое приложение (Car Scanner) подключилось к адаптеру или отключилось.
    /// Отключилось после окончания паузы — вернуть мониторинг сразу, без нажатия на уведомление
    /// (в том числе когда машину заглушили: тогда iOS разбудит приложение при следующем запуске).
    /// Своё отключение в начале паузы (первые 10 с) не считается; сначала должно прийти «другое приложение подключилось».
    private func otherAppConnectionEvent(_ connected: Bool) {
        guard running, let until = releasedUntil else { return }
        let own = releaseStartedAt.map { Date().timeIntervalSince($0) < 10 } ?? false
        log.write("release_connection_event", ["connected": connected, "expired": Date() >= until, "own_disconnect": own])
        if own { return }
        if connected {
            otherAppConnectedDuringRelease = true
        } else if autoRelease || (otherAppConnectedDuringRelease && Date() >= until) {
            reclaimAdapter()
        }
    }

    /// Пауза истекла, а таймер не сработал (приложение было приостановлено или выгружено) — вернуть адаптер.
    private func checkReleaseExpired() {
        guard running, let until = releasedUntil, Date() >= until, releaseTask == nil || releaseTask!.isCancelled else { return }
        log.write("release_expired_on_wake")
        reclaimAdapter()
    }

    /// Вернуть адаптер сейчас (кнопка) или по окончании паузы.
    func reclaimAdapter() {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in await self?.reclaimWhenFree() }
    }

    /// Подключиться снова, но не параллельно с другим приложением: пока адаптер занят — ждать.
    private func reclaimWhenFree() async {
        while running, releasedUntil != nil, link.isHeldByAnotherApp(), !Task.isCancelled {
            // Bluetooth ещё не готов (первые доли секунды после запуска приложения iOS): занят ли адаптер,
            // пока неизвестно — ждём молча и коротко, без уведомления «адаптер занят» (ложное 14.12.2026).
            if !link.isBluetoothReady {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            if !waitingForOtherApp {
                waitingForOtherApp = true
                log.write("adapter_held_by_other_app")
                speaker.notify(String(localized: "Адаптер ещё занят другим приложением (Car Scanner). DPF Car Monitor подключится, когда его закроют."),
                               sound: false)
            }
            try? await Task.sleep(for: .seconds(20))
        }
        guard running, !Task.isCancelled else { return }
        releasedUntil = nil
        waitingForOtherApp = false
        autoRelease = false
        speaker.cancelReleaseEnd()
        link.watchConnectionEvents(false)
        log.write("reclaimed_adapter")
        link.wantConnection = true
        link.connectSaved()
        if linkState != .ready { scheduleParkIfStillDisconnected() }
        activity.update(activityState(), force: true)
    }

    // MARK: Сон при заглушенной машине

    private func scheduleParkIfStillDisconnected() {
        guard running, !parked, parkTask == nil, releasedUntil == nil else { return }
        parkTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.parkAfter))
            guard let self, !Task.isCancelled else { return }
            parkTask = nil
            guard running, linkState != .ready else { return }
            enterPark(reason: "timeout", fields: ["after_s": Int(Self.parkAfter)])
        }
    }

    /// Машина заглушена: адаптер пропал после остановки двигателя (`engine_off`) или его нет 3 минуты (`timeout`;
    /// в фоне срабатывает, только когда iOS разбудит приложение). Закрываем плашку; без событий Bluetooth iOS
    /// усыпит приложение. Заявка CoreBluetooth на подключение остаётся: iOS разбудит приложение, когда машину заведут.
    private func enterPark(reason: String, fields: [String: Any] = [:]) {
        guard running, !parked else { return }
        parkTask?.cancel()
        parkTask = nil
        rememberStopDPF()
        parked = true
        engineRunningSince = nil
        oilRecheckAt = nil
        finishSuspensionStart(settleS: nil)   // заглушили раньше, чем высота успокоилась
        clearLiveTemps()
        wakeHintSent = false
        activity.end(state: activityState(), immediate: true)
        log.write("parked", fields.merging(["reason": reason]) { a, _ in a })
    }

    /// Подвеска при пуске: последний замер хранится как «перед стоянкой»; замер при подключении сравнивается с ним,
    /// затем первые 3 мин после пуска — когда высота перестала меняться (`SuspensionStart`).
    private func noteSuspensionStart(now: Date) {
        suspensionLastReadAt = now
        let pt = SuspensionPoint(snapshot: health, date: now, speedKmh: speedKmh)
        if let pt, !demo {
            suspensionLastPoint = pt
            saveJSON(pt, "suspensionLastPoint")
        }
        if suspensionReadIsStart {
            suspensionReadIsStart = false
            if let pt, !demo, !RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName) {
                if (rpm ?? 0) < EngineStopDetector.stoppedBelowRPM {
                    suspensionStartPoint = (pt, nil, false)                            // до пуска — лучший случай
                } else if let st = engineStartObserved {
                    suspensionStartPoint = (pt, Int(now.timeIntervalSince(st)), false) // в первые секунды после пуска
                } else if SuspensionStart.acceptsRunningConnect(before: suspensionBeforeStop, connectedAt: sessionConnectedAt, now: now) {
                    suspensionStartPoint = (pt, nil, true)   // iOS разбудила приложение уже после пуска, сразу после стоянки
                }   // иначе — переподключение в дороге, это не пуск
            }
        }
        guard let sp = suspensionStartPoint, let st = engineStartObserved ?? (sp.runningAtConnect ? sessionConnectedAt : nil)
        else { return }
        let s = now.timeIntervalSince(st)
        if let f = health.heightFront, let r = health.heightRear, s >= 0 { suspensionWatch.append((s, f, r)) }
        if let settle = SuspensionStart.settleSeconds(suspensionWatch) {
            finishSuspensionStart(settleS: settle)
        } else if s > SuspensionStart.watchSeconds {
            finishSuspensionStart(settleS: nil)
        }
    }

    private func finishSuspensionStart(settleS: Int?) {
        guard let sp = suspensionStartPoint else { return }
        suspensionStartPoint = nil
        suspensionWatch = []
        // Зажигание включали без пуска двигателя (26.11, 13:51) — это не пуск, замер не сохраняем.
        guard engineStartObserved != nil || sp.runningAtConnect || sp.engineRunS != nil else {
            log.write("suspension_start_skipped", ["reason": "no_engine_start"])
            return
        }
        let before = suspensionBeforeStop
        var sample = SuspensionStartSample(date: sp.point.date, before: before, atStart: sp.point,
                                           standingMin: SuspensionStart.standingMinutes(before: before, start: sp.point.date),
                                           engineRunS: sp.engineRunS, settleS: settleS)
        sample.runningAtConnect = sp.runningAtConnect
        suspensionStartHistory.append(sample)
        if suspensionStartHistory.count > 60 { suspensionStartHistory.removeFirst(suspensionStartHistory.count - 60) }
        saveJSON(suspensionStartHistory, "suspensionStartHistory")
        log.write("suspension_at_start", SuspensionStart.logFields(sample))
    }

    /// Отсчёт стоянки для уровня масла: движение или обороты выше холостых — сброс.
    private func noteStill() {
        if OilLevelReading.isMoving(speedKmh: speedKmh, rpm: rpm) {
            if stillSince != nil { stillSince = nil; UserDefaults.standard.removeObject(forKey: "oilStillSince") }
        } else if speedKmh == 0, stillSince == nil {
            stillSince = Date()
            UserDefaults.standard.set(stillSince, forKey: "oilStillSince")
            // Сразу прочитать счётчик пробега (0434): по нему при следующем запуске видно, ехала ли машина без приложения.
            kmSinceRegenReadAt = nil
        }
    }

    /// Отсчёт стоянки для уровня масла по счётчику пробега ЭБУ (см. `OilLevelReading.stillSince`).
    private func noteStillByKm(_ km: Double) {
        let d = UserDefaults.standard, now = Date()
        let prev = (d.object(forKey: "oilStillKmAt") as? Date).map { (km: d.double(forKey: "oilStillKm"), at: $0) }
        let s = OilLevelReading.stillSince(current: stillSince, km: km, previous: prev, speedKmh: speedKmh, rpm: rpm, now: now)
        if s != stillSince {
            log.write("oil_still_by_km", ["km": (km * 100).rounded() / 100, "prev_km": prev.map { ($0.km * 100).rounded() / 100 } ?? -1,
                                          "still_s": s.map { Int(now.timeIntervalSince($0)) } ?? -1])
            stillSince = s
            if let s { d.set(s, forKey: "oilStillSince") } else { d.removeObject(forKey: "oilStillSince") }
        }
        d.set(km, forKey: "oilStillKm")
        d.set(now, forKey: "oilStillKmAt")
    }

    private func wakeFromPark() {
        parked = false
        engineRunningSince = nil
        oilTripReadings = []
        oilTripInHistory = false
        log.rotate(reason: "trip_start")   // журнал: файл на поездку
        log.write("unparked")
    }

    /// Приложение подключилось к машине в фоне, а плашки нет (iOS запрещает запускать её из фона):
    /// беззвучный баннер — по нажатию приложение откроется и покажет плашку.
    private func sendWakeHintIfNeeded() {
        guard running, !wakeHintSent, !activity.isActive, EventLog.appState() == "background" else { return }
        wakeHintSent = true
        speaker.notify(String(localized: "Подключено к машине. Нажмите, чтобы показать плашку."), sound: false)
        log.write("wake_hint_sent")
    }

    // MARK: Опрос

    private func runSession() async {
        gapTracker.startNewSession()
        engineOffSeen = false
        engineStartObserved = nil
        // Подвеска при пуске: прошлый последний замер — «перед стоянкой»; подвеску — первой.
        finishSuspensionStart(settleS: nil)
        sessionConnectedAt = Date()
        suspensionBeforeStop = suspensionLastPoint
        suspensionStartPending = !demo
        suspensionReadIsStart = false
        suspensionWatch = []
        consecutiveTimeouts = 0
        // Формат ответа на время сессии: без эха, без пробелов, без заголовков CAN
        // (Car Scanner оставляет адаптер с ATH1). В память адаптера не пишется.
        // Затем AT-команды из списка пользователя (адрес ЭБУ ATSH7E0) — один раз.
        let plan = pollPlan
        for c in ["ATE0", "ATS0", "ATH0"] + plan.setup {
            let r = await elm.send(c)
            record(r, isPoll: false)
            if Task.isCancelled { return }
        }
        let info = await elm.send("ATI")
        record(info, isPoll: false)
        let volt = await elm.send("ATRV")
        record(volt, isPoll: false)
        adapterInfo = [info.reply?.lines.joined(separator: " "), volt.reply?.lines.joined(separator: " ")]
            .compactMap { $0 }.joined(separator: " · ")
        if let v = BoardVoltage.parse(volt.raw) { noteBoardVoltage(v) }

        if linkLossAnnounced {
            linkLossAnnounced = false
            speaker.announce(String(localized: "Связь с адаптером восстановлена"), notification: false)
        }

        // Уровень масла по JLR — до круга опроса: на зажигании адаптер может уснуть через несколько секунд.
        // Блок не ответил — решение по первому «обороты 0» в круге опроса (`oilJLRAfterRPM`).
        oilJLRWatch = OilJLR.AutoWatch()
        oilJLRConnectedAt = Date()
        var currentHeader: String? = await autoOilJLR()
        var cycleIndex = 0
        while running && !Task.isCancelled {
            cycleIndex += 1
            var skipUntilHeader = false
            for step in plan.cycle {
                if Task.isCancelled || !running { return }
                let r: ELMSession.Result
                switch step {
                case .header(let h):
                    // Адрес блока (двигатель 7E0 / коробка 7E1): только если он меняется.
                    if h == currentHeader { skipUntilHeader = false; continue }
                    r = await elm.send(h)
                    if r.ok {
                        currentHeader = h
                        skipUntilHeader = false
                    } else {
                        // Адрес не принят — запросы этому блоку пропускаем до следующего адреса.
                        // Считаем это сбоем опроса: тайм-ауты копятся для переподключения,
                        // устаревшее состояние регенерации сбрасывается в «неизвестно».
                        currentHeader = nil
                        skipUntilHeader = true
                        record(r, isPoll: true)
                    }
                case .request(let cmd):
                    if skipUntilHeader { continue }
                    r = await elm.send(cmd)
                    record(r, isPoll: true)
                    if cmd == "010C", currentHeader == "ATSH7E0", r.failure != "write_failed", r.failure != "busy" {
                        await oilJLRAfterRPM(r)
                    }
                    if cmd == "015C", currentHeader == "ATSH7E0", r.ok { oilJLRSensorCheck() }
                }
                // Запись не ушла — канал уже закрыт. Выходим: сессию перезапустит событие «связь готова»,
                // иначе в режиме «без пауз» цикл крутился бы вхолостую.
                if r.failure == "write_failed" || r.failure == "busy" {
                    log.write("poll_loop_exit", ["reason": r.failure ?? ""])
                    return
                }
                // «Блок молчит» засчитываем, только когда адаптер сам ответил NO DATA / ошибкой шины: тайм-аут —
                // это сбой адаптера, а не выключенное зажигание, его лечит переподключение ниже.
                if case .request = step, r.failure == nil {
                    engineStop.noteECUReply(answered: r.ok || r.reply?.status == .unknownCommand)
                    if engineStop.ignitionOff {
                        // Заглушили, блоки замолчали, а адаптер на связи — к блокам больше не обращаемся.
                        guard await idleAfterIgnitionOff() else { return }
                        break   // снова завели — опрос с начала круга
                    }
                }
                await recoverIfStuck(r)
            }
            // Напряжение бортсети — раз в несколько кругов: меняется медленно, а круг должен оставаться коротким.
            if cycleIndex % Self.boardVEveryCycles == 0 {
                let r = await elm.send("ATRV")
                if let v = BoardVoltage.parse(r.raw) {
                    noteBoardVoltage(v)
                    log.write("board_v", ["v": v, "rpm": rpm ?? -1, "level": boardVLevel?.rawValue ?? ""])
                } else {
                    // Непонятный ответ на ATRV не пишем вовсе (только длину): в общий канал мог попасть чужой ответ
                    // с VIN или идентификатором блока, а распознавать их по содержимому ненадёжно.
                    log.write("board_v_error", ["status": r.failure ?? "unparsed",
                                                "raw": IdentifierRedaction.placeholder(forLength: r.raw.count)])
                }
            }
            // Ошибки двигателя во время мониторинга (без диагностики): раз в несколько кругов — стандартный 0101
            // (лампа Check Engine и число ошибок); есть ошибки — сами коды (03), реже — ожидающие (07).
            if cycleIndex % Self.engineCheckEveryCycles == 0 {
                if currentHeader != "ATSH7E0" {
                    let h = await elm.send("ATSH7E0")
                    currentHeader = h.ok ? "ATSH7E0" : nil
                }
                if currentHeader == "ATSH7E0" {
                    await checkEngineFaults(readPending: cycleIndex % (Self.engineCheckEveryCycles * 3) == 0)
                }
            }
            // Пробег после регенерации (0434): при подключении, потом раз в 30 с, при работающем двигателе.
            if (rpm ?? 0) >= EngineStopDetector.stoppedBelowRPM,
               kmSinceRegenReadAt.map({ Date().timeIntervalSince($0) >= kmSinceRegenEvery }) ?? true {
                kmSinceRegenReadAt = Date()
                if currentHeader != "ATSH7E0" {
                    let h = await elm.send("ATSH7E0")
                    currentHeader = h.ok ? "ATSH7E0" : nil
                }
                if currentHeader == "ATSH7E0" { _ = await readKmSinceRegen() }
            }
            // Нуль датчика перепада (методика JLR): двигатель заглушён, зажигание включено — напряжение `03DB`.
            if !demo, dpZeroVoltsPending, !RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName),
               (rpm ?? 1) < EngineStopDetector.stoppedBelowRPM {
                dpZeroVoltsPending = false
                if currentHeader != "ATSH7E0" {
                    let h = await elm.send("ATSH7E0")
                    currentHeader = h.ok ? "ATSH7E0" : nil
                }
                if currentHeader == "ATSH7E0" { await readDpZeroVolts() }
            }
            // «Состояние»: одна группа показателей за круг (раз в 60 с, при открытой вкладке — раз в 10 с).
            if !demo, let g = nextHealthGroup() {
                let h = "ATSH" + g.header
                if currentHeader != h {
                    let r = await elm.send(h)
                    currentHeader = r.ok ? h : nil
                }
                if currentHeader == h { await readHealthGroup(g) }
            }
            // Пробег между регенерациями: на старте прожига — 0434 и одометр, через 90 с после конца — 0434 ещё раз.
            if regenStartCountersPending || (regenEndCheck.map { Date() >= $0.due } ?? false) {
                if currentHeader != "ATSH7E0" {
                    let h = await elm.send("ATSH7E0")
                    currentHeader = h.ok ? "ATSH7E0" : nil
                }
                if currentHeader == "ATSH7E0" { await readRegenCounters() }
            }
            // Проба кодов (21.11.2026): 3 раза с промежутком 15 минут, при работающем двигателе —
            // каждый код одним чтением, сырой ответ в журнал (`code_probe`). Разбор — вручную по журналу.
            if Self.codeProbeEnabled, codeProbeCount < Self.codeProbeRuns, cycleIndex >= 12, (rpm ?? 0) >= EngineStopDetector.stoppedBelowRPM,
               lastCodeProbeAt.map({ Date().timeIntervalSince($0) >= Self.codeProbeInterval }) ?? true {
                codeProbeCount += 1
                lastCodeProbeAt = Date()
                await runCodeProbe()
                currentHeader = nil   // адрес блока поменялся — следующий круг выставит свой
            }
            speaker.tick()
            regenTick()
            // Без пауз: следующий круг сразу. Ответы адаптера будят приложение и в фоне.
            await Task.yield()
        }
    }

    /// Зажигание выключено, адаптер на связи (адаптер засыпает не сразу или не засыпает вовсе).
    /// Плашку убираем сразу, запросы к блокам прекращаем, чтобы не мешать машине уснуть (запрос в шину CAN
    /// может разбудить блоки). До `ignitionOffWatch` ждём повторного запуска (`RestartWatch`): `ATRV` меряет сам
    /// адаптер на разъёме, в машину не уходит. Напряжение заметно изменилось (стартер, зажигание) — один запрос
    /// оборотов; обороты ≥ 400 или напряжение выше 13,2 В — завели. Цепочка «запрос → ответ» не прерывается —
    /// иначе iOS приостановит приложение. Завели снова — `true`, опрос продолжается. Не завели — тишина, `false`.
    private func idleAfterIgnitionOff() async -> Bool {
        let started = Date()
        log.write("ecu_polling_stopped", ["reason": "ignition_off", "silent_replies": engineStop.silentReplies])
        regenLost(reason: "ignition_off")
        clearLiveTemps()
        enterPark(reason: "ignition_off")
        var watch = RestartWatch()
        var restarted: [String: Any]?
        var ticks = 0
        // Пауза между запросами напряжения: раньше шли подряд (10–25 в секунду) все 5 минут ожидания.
        // Короткая — ответ адаптера раз в секунду не даёт iOS усыпить приложение в фоне (проверить по `ignition_watch_tick`).
        func idlePause() async { try? await Task.sleep(for: .seconds(1)) }
        var lastV: Double?
        // Опрос остановлен, а связь есть: при открытии приложения опрос начнётся заново (scenePhaseChanged).
        func giveUp() -> Bool {
            if running && !Task.isCancelled { adapterIdle = true }
            return false
        }
        while running && !Task.isCancelled && Date().timeIntervalSince(started) < Self.ignitionOffWatch {
            let r = await elm.send("ATRV")
            if r.failure == "write_failed" || r.failure == "busy" {
                log.write("adapter_idle", ["reason": r.failure ?? ""])
                return giveUp()
            }
            guard let v = BoardVoltage.parse(r.raw) else { await idlePause(); continue }
            lastV = v
            switch watch.noteVoltage(v, at: Date()) {
            case .wait:
                break
            case .restarted:
                restarted = ["reason": "voltage", "v": v]
            case .probeRPM:
                // Блок двигателя: адрес мог остаться от коробки — задаём заново (команда адаптеру, в машину не уходит).
                _ = await elm.send("ATSH7E0")
                let p = await elm.send("010C")
                if p.failure == "write_failed" || p.failure == "busy" {
                    log.write("adapter_idle", ["reason": p.failure ?? ""])
                    return giveUp()
                }
                var rpmNow: Double?
                if p.ok, let reply = p.reply, let data = OBD.positiveData(lines: reply.lines, request: [0x01, 0x0C]) {
                    rpmNow = dpfValues("010C", data: data).values.rpm
                }
                log.write("restart_probe", ["v": v, "rpm": rpmNow ?? -1, "status": p.failure ?? p.reply?.status.rawValue ?? "?"])
                if RestartWatch.isRestart(rpm: rpmNow) {
                    restarted = ["reason": "rpm", "rpm": rpmNow ?? 0, "v": v]
                }
            }
            if restarted != nil { break }
            ticks += 1
            if ticks % 30 == 0 { log.write("ignition_watch_tick", ["after_s": Int(Date().timeIntervalSince(started)), "v": v]) }
            await idlePause()
        }
        let waited = Int(Date().timeIntervalSince(started))
        guard running, !Task.isCancelled, var fields = restarted else {
            if running && !Task.isCancelled {
                adapterIdle = true
                log.write("adapter_idle", ["watched_s": waited, "last_v": lastV ?? -1, "probes": watch.probes])
            }
            return false
        }
        fields["after_s"] = waited
        fields["probes"] = watch.probes
        log.write("ecu_polling_resumed", fields)
        engineStop.reset()
        consecutiveTimeouts = 0
        if parked { wakeFromPark() }
        // Плашку iOS разрешает запустить только при открытом приложении; в фоне — уведомление «нажмите».
        if EventLog.appState() == "active" {
            if !activity.isActive { activity.start(state: activityState()) }
        } else {
            sendWakeHintIfNeeded()
        }
        return true
    }

    private func record(_ r: ELMSession.Result, isPoll: Bool) {
        var fields: [String: Any] = [
            "seq": r.seq,
            "cmd": r.command,
            "latency_ms": r.latencyMs,
            "status": r.failure ?? r.reply?.status.rawValue ?? "?",
            "raw": String(r.raw.prefix(300)),
        ]

        // VIN и идентификаторы ЭБУ (Mode 09, 22 F180–F19F) — в журнал не пишем содержимое ответа.
        let isIdentifier = IdentifierRedaction.isIdentifierRequest(r.command)
            || IdentifierRedaction.looksLikeIdentifierResponse(r.raw)
        if isIdentifier {
            fields["raw"] = IdentifierRedaction.placeholder(forLength: r.raw.count)
        }

        guard isPoll else {
            log.write("elm_setup", fields)
            return
        }

        if r.failure == "timeout" { consecutiveTimeouts += 1 } else if r.failure == nil { consecutiveTimeouts = 0 }
        // Зажигание включено, двигатель не заведён: блок молчит на запрос оборотов.
        if r.command == "010C", (r.failure ?? r.reply?.status.rawValue) == "no_data" { engineOffSeen = true }

        var success = false
        if r.ok, let reply = r.reply, let req = OBD.requestBytes(r.command),
           let data = OBD.positiveData(lines: reply.lines, request: req) {
            success = true
            let hex = data.map { String(format: "%02X", $0) }.joined()
            if !isIdentifier { fields["data_hex"] = hex }
            // Ключ — байты запроса, как они ушли в машину (`01 0C` в своём списке = `010C`).
            let (dv, accepted) = dpfValues(req.map { String(format: "%02X", $0) }.joined(), data: data)
            switch req {
            case [0x01, 0x78]:
                if accepted {
                    let e = ExhaustTemps(celsius: dv.egt)
                    exhaust = e
                    if let m = e.maxCelsius { fields["egt_max_c"] = m }
                    // Каждый датчик отдельно: «egt_c": {"1": 125.8, "3": 108.0, …}
                    fields["egt_c"] = Dictionary(uniqueKeysWithValues: e.celsius.map { (String($0.key), ($0.value * 10).rounded() / 10) })
                }
            case [0x01, 0x7A]:
                if accepted {
                    let pr = DPFPressure(deltaKPa: dv.dpDeltaKPa, inletKPa: dv.dpInletKPa, outletKPa: dv.dpOutletKPa)
                    dpfPressure = pr
                    if let dp = pr.deltaKPa {
                        fields["dpf_dp_kpa"] = dp
                        noteZeroSample(dp)
                        noteIdleDelta(dp)
                        // Замер шёл в оценку «на ХХ» — пишем текущую медиану.
                        if let m = idleDeltaKPa, idleDeltaAt.map({ Date().timeIntervalSince($0) < 1 }) == true {
                            fields["dp_idle_median_kpa"] = m
                        }
                        if dpSensorFault { fields["dp_sensor_fault"] = true }
                    }
                }
            case [0x01, 0x0D]:
                if let v = dv.speedKmh {
                    speedKmh = v; fields["speed_kmh"] = Int(v)
                    engineStop.noteSpeed(v)
                    noteStill()
                }
            case [0x01, 0x0C]:
                if let v = dv.rpm {
                    rpm = v; fields["rpm"] = v
                    let running = v >= EngineStopDetector.stoppedBelowRPM
                    if running, engineRunningSince == nil, engineOffSeen {
                        engineStartObserved = Date()   // пуск на глазах приложения — для уровня масла при пуске
                        oilStartTaken = false
                        oilRecheckAt = Date()           // «Масло» — сразу, вне очереди: замер нужен в первые секунды
                    }
                    if running {
                        // Для автозамера масла по JLR: если связь пропадёт на ходу, остановка — не раньше этого момента.
                        let now = Date()
                        if lastEngineRunSeenAt.map({ now.timeIntervalSince($0) >= 10 }) ?? true {
                            UserDefaults.standard.set(now, forKey: "lastEngineRunSeenAt")
                        }
                        lastEngineRunSeenAt = now
                    }
                    if !running {
                        if engineRunningSince != nil {
                            lastEngineOffAt = Date()
                            UserDefaults.standard.set(lastEngineOffAt, forKey: "lastEngineOffAt")
                            UserDefaults.standard.set(lastEngineRunSeenAt, forKey: "lastEngineRunSeenAt")
                        }
                        engineOffSeen = true
                    }
                    if v >= EngineStopDetector.stoppedBelowRPM {
                        sawEngineRunning = true
                        zeroSamples = []
                    } else if sawEngineRunning, zeroSamples.isEmpty {
                        dpZeroVoltsPending = true   // двигатель только что заглушён — прочитать напряжение датчика
                    }
                    if v >= EngineStopDetector.stoppedBelowRPM {
                        if engineRunningSince == nil { engineRunningSince = Date() }
                    } else {
                        engineRunningSince = nil
                    }
                    engineStop.noteRPM(v, at: Date())
                    noteStill()
                }
            case [0x01, 0x05]:
                if let v = dv.coolantC { coolantC = v; fields["coolant_c"] = v }
            case [0x01, 0x5C]:
                if let v = dv.oilC { oilC = v; fields["oil_c"] = v }
            case [0x22, 0x1E, 0x69]:
                atfHex = hex
                atfC = dv.atfC
                if let v = atfC { fields["atf_c"] = v } else { fields["atf_decode"] = "unverified_format" }
            case [0x01, 0x8B]:
                handleRegenReport(dv, accepted: accepted, fields: &fields)
            case [0x22, 0x06, 0x1F]:
                let s = SootReading(raw: data, grams: dv.sootG)
                soot = s
                if let g = s.grams { appendSoot(g) }
                dpfUpdatedAt = Date()
                fields["soot_u16"] = s.u16 ?? -1
                if let g = s.grams { fields["soot_g"] = g }
            default:
                break
            }
            lastValueText = summaryText()
        } else if let reply = r.reply, let req = OBD.requestBytes(r.command), let service = req.first,
                  let nrc = OBD.negativeCode(lines: reply.lines, service: service) {
            fields["nrc"] = String(format: "%02X", nrc)
        }
        lastRaw = r.raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if success {
            samples += 1
            let now = Date()
            lastSuccessAt = now
            if let gap = gapTracker.recordSuccess(at: now) {
                gaps = gapTracker.gapCount
                log.write("poll_gap", ["gap_s": (gap * 10).rounded() / 10, "mode": Self.pollModeName])
            }
            maxGap = gapTracker.maxGap
            fields["ok"] = true
            log.write("poll", fields)
        } else {
            failures += 1
            fields["ok"] = false
            log.write("poll", fields)
            // Данные DPF устарели при живой связи — не держим старое состояние.
            if regen != .unknown, let t = dpfUpdatedAt, Date().timeIntervalSince(t) > 30 {
                regenFSM.linkLost()
                regen = .unknown
                log.write("regen_stale", ["age_s": Int(Date().timeIntervalSince(t))])
            }
        }
        activity.update(activityState(), force: !success)
    }

    /// Три тайм-аута подряд: один раз переподключаемся программно. Не чаще 3 раз за 10 минут.
    private func recoverIfStuck(_ r: ELMSession.Result) async {
        guard consecutiveTimeouts >= 3 else { return }
        consecutiveTimeouts = 0
        let tenMinAgo = Date().addingTimeInterval(-600)
        forcedReconnects.removeAll { $0 < tenMinAgo }
        guard forcedReconnects.count < 3 else {
            log.write("recovery_limit_reached")
            return
        }
        forcedReconnects.append(Date())
        log.write("recovery_reconnect", ["attempt": forcedReconnects.count])
        link.forceReconnect()
    }

    // MARK: DPF

    /// Значения главного экрана из ответа. С 1.0 (10) — по профилю машины; встроенный разбор считает тот же ответ
    /// «в тени» (должно совпасть до знака, расхождение — `profile_mismatch` с `group: dpf`). Без профиля или команды
    /// в нём — встроенный разбор, как до профилей. `accepted` — ответ верной длины (иначе экран держит прежнее).
    private func dpfValues(_ cmd: String, data: [UInt8]) -> (values: DPFValues, accepted: Bool) {
        let key = cmd.uppercased()
        let builtin = BuiltinDPFDecoder.decode(key, data: data)
        let builtinOK = BuiltinDPFDecoder.accepts(key, data: data)
        guard let pc = vehicleProfile?.dpfCommand(key) else { return (builtin, builtinOK) }
        let values = ProfileDecoder.decodeDPF(pc, data: data)
        let accepted = ProfileDecoder.dpfAccepts(pc, data: data)
        shadowCheckDPF(pc.cmd, values: values, accepted: accepted, builtin: builtin, builtinOK: builtinOK)
        return (values, accepted)
    }

    private func shadowCheckDPF(_ cmd: String, values: DPFValues, accepted: Bool, builtin: DPFValues, builtinOK: Bool) {
        guard dpfMismatchLogged < 20 else { return }
        var diff = values.differences(from: builtin)
        if accepted != builtinOK { diff.append("accepted") }
        guard !diff.isEmpty else { return }
        dpfMismatchLogged += 1
        log.write("profile_mismatch", ["group": "dpf", "cmd": cmd, "fields": diff.joined(separator: ",")])
    }

    private func handleRegenReport(_ v: DPFValues, accepted: Bool, fields: inout [String: Any]) {
        guard accepted, let state = v.regenState else {
            fields["regen_decode"] = "bad_length"
            return
        }
        regenLastRead = state
        triggerPercent = v.triggerPercent
        avgDistanceKm = v.avgDistanceKm
        avgIntervalMin = v.avgIntervalMin
        dpfUpdatedAt = Date()
        fields["regen_read"] = state.rawValue
        if let p = v.triggerPercent { fields["trigger_pct"] = (p * 10).rounded() / 10 }
        if let km = v.avgDistanceKm { fields["avg_regen_km"] = km }
        if let m = v.avgIntervalMin { fields["avg_regen_min"] = m }

        let event = regenFSM.observe(state)
        let previous = regen
        regen = regenFSM.state
        // Таймер на экране: пассивная и активная — это регенерация; сбрасываем при смене фазы.
        if regen != previous {
            regenPhaseStartedAt = (regen == .passive || regen == .active) ? Date() : nil
        }
        fields["regen_confirmed"] = regen.rawValue
        guard let event else { return }
        log.write("regen_event", ["kind": event.rawValue, "state": regen.rawValue])   // «event» занят именем события
        var finished: RegenRecord?
        switch event {
        case .activeStarted:
            regenTracker.begin(at: Date(), observed: true, soot: soot?.grams, idleDeltaKPa: idleDeltaKPa)
            regenStartCountersPending = true
        case .activeDiscovered:
            regenTracker.begin(at: Date(), observed: false, soot: soot?.grams, idleDeltaKPa: nil)
            regenStartCountersPending = true
        case .activeEnded:
            finished = regenTracker.finish(at: Date(), soot: soot?.grams)
            // После прожига перепад на холостых замеряется заново — для записи «после».
            idleSamples.removeAll()
            awaitingIdleAfter = finished?.start
            kmSinceRegenReadAt = nil   // счётчик ЭБУ сбрасывается — перечитать на следующем круге
            regenStartCountersPending = false
            if let f = finished { regenEndCheck = (f.start, Date().addingTimeInterval(90)) }
        }
        currentRegen = regenTracker.current
        if let finished { saveFinishedRegen(finished) }
        let text: String, spoken: String, body: String
        switch event {
        case .activeStarted:
            (text, spoken, body) = (String(localized: "Началась регенерация DPF"), String(localized: "Началась регенерация ДПФ"),
                                    String(localized: "Началась активная регенерация"))
        case .activeEnded:
            (text, spoken, body) = (String(localized: "Регенерация DPF завершена"), String(localized: "Регенерация ДПФ завершена"),
                                    String(localized: "Активная регенерация завершена"))
        case .activeDiscovered:
            (text, spoken, body) = (String(localized: "Идёт регенерация DPF"), String(localized: "Идёт регенерация ДПФ"),
                                    String(localized: "Идёт активная регенерация"))
        }
        if linkLossAnnounced { linkLossAnnounced = false }
        // По очереди: сначала плашка разворачивается со звуком (даже поверх навигатора),
        // через 1,5 с — фраза голосом, дважды. Баннер беззвучный.
        let plaque = alertMode != .off && activity.isActive
        if plaque {
            activity.alert(activityState(), title: String(localized: "Регенерация DPF"), body: body)
        } else {
            activity.update(activityState(), force: true)
        }
        let details = finished.map { regenSummaryLines($0) + "\n" + dpfDetails() } ?? dpfDetails()
        speaker.announce(text, spoken: spoken, notification: true, repeatVoice: true, voiceDelay: plaque ? 1.5 : 0,
                         details: details)
    }

    // MARK: Нуль датчика перепада (JLR, 23.11.2026)

    /// После остановки двигателя перепад должен быть около нуля: что показывает датчик — его смещение нуля.
    private func noteZeroSample(_ dp: Double) {
        guard !demo, !RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName), sawEngineRunning,
              (rpm ?? 1) < EngineStopDetector.stoppedBelowRPM, DPFPressureNorms.isPlausible(dp) else { return }
        zeroSamples.append(dp)
        guard zeroSamples.count == DPFZero.minSamples || zeroSamples.count == 10,
              let m = DPFPressureNorms.median(zeroSamples) else { return }
        dpZero.offsetKPa = (m * 100).rounded() / 100
        dpZero.at = Date()
        saveJSON(dpZero, "dpZero")
        log.write("dp_zero", ["kpa": dpZero.offsetKPa ?? 0, "n": zeroSamples.count, "out_of_spec": dpZero.outOfSpec])
    }

    /// Напряжение датчика `03DB` при включённом зажигании и заглушённом двигателе (JLR: ниже 800 мВ).
    private func readDpZeroVolts() async {
        let r = await elm.send(DPFZero.voltsCommand, timeout: 2)
        guard r.ok, let reply = r.reply, let data = OBD.positiveData(lines: reply.lines, request: [0x22, 0x03, 0xDB]),
              let v = DPFZero.volts(data) else {
            log.write("dp_zero_volts", ["status": r.failure ?? "unparsed"])
            return
        }
        dpZero.volts = (v * 1000).rounded() / 1000
        dpZero.at = Date()
        saveJSON(dpZero, "dpZero")
        log.write("dp_zero_volts", ["v": dpZero.volts ?? 0, "out_of_spec": dpZero.outOfSpec])
    }

    // MARK: Перепад на холостом ходу

    /// Замер перепада: учитывается только на холостом ходу, когда регенерации нет (при прожиге фильтр горячий).
    private func noteIdleDelta(_ dp: Double) {
        if DPFPressureNorms.isPlausible(dp) {
            if dpSensorFault { log.write("dpf_dp_sensor_ok", ["kpa": dp]) }
            implausibleDpCount = 0
            dpSensorFault = false
        } else {
            implausibleDpCount += 1
            if implausibleDpCount >= 3, !dpSensorFault {
                dpSensorFault = true
                log.write("dpf_dp_sensor_fault", ["kpa": dp, "count": implausibleDpCount])
            }
            return
        }
        guard DPFPressureNorms.isIdle(rpm: rpm, speedKmh: speedKmh), regen == .inactive else { return }
        // С 23.11.2026 — за вычетом нуля датчика (замер после остановки, методика JLR).
        idleSamples.append(DPFZero.corrected(dp, state: dpZero))
        if idleSamples.count > 10 { idleSamples.removeFirst(idleSamples.count - 10) }
        guard idleSamples.count >= 3, let m = DPFPressureNorms.median(idleSamples) else { return }
        idleDeltaKPa = m
        idleDeltaAt = Date()
        // Первая надёжная медиана после регенерации — в историю как «после» (если не прошло больше 2 ч).
        if let start = awaitingIdleAfter, let i = regenHistory.firstIndex(where: { $0.start == start }) {
            if let end = regenHistory[i].end, Date().timeIntervalSince(end) <= 2 * 3600 {
                regenHistory[i].idleDeltaAfterKPa = m
                persistHistory()
                log.write("regen_idle_delta_after", ["kpa": m])
            }
            awaitingIdleAfter = nil
        }
    }

    var idleDeltaLevel: DPFPressureNorms.Level? { idleDeltaKPa.flatMap(DPFPressureNorms.idleLevel) }

    // MARK: Учёт регенераций

    /// Раз за цикл опроса во время активного прожига: пробег, максимум температуры, сажа.
    private func regenTick() {
        guard regen == .active, regenTracker.current != nil else { return }
        regenTracker.sample(at: Date(), speedKmh: speedKmh, tempC: exhaust?.maxCelsius, soot: soot?.grams,
                            temps: exhaust?.celsius)
        currentRegen = regenTracker.current
    }

    private func saveFinishedRegen(_ r: RegenRecord) {
        // История — только настоящие активные регенерации машины; прогон через эмулятор на Mac не записываем.
        if RegenHistoryPolicy.isEmulator(adapterName: savedAdapterName) {
            log.write("regen_record_skipped", ["reason": "emulator", "adapter": savedAdapterName])
            return
        }
        regenHistory.insert(r, at: 0)
        if regenHistory.count > 1000 { regenHistory.removeLast(regenHistory.count - 1000) }
        persistHistory()
        var f: [String: Any] = ["start_observed": r.startObserved, "end_observed": r.endObserved,
                                "distance_km": (r.distanceKm * 10).rounded() / 10]
        if let d = r.durationMin { f["duration_min"] = (d * 10).rounded() / 10 }
        if let a = r.sootStart { f["soot_start_g"] = a }
        if let b = r.sootEnd { f["soot_end_g"] = b }
        if let m = r.maxTempC { f["max_temp_c"] = m }
        if let c = r.catalyst {
            if let v = c.docOutC { f["doc_out_c"] = v }
            if let v = c.docRiseC { f["doc_rise_c"] = v }
            if let v = c.dpfOutMinusInC { f["dpf_out_minus_in_c"] = v }
            if let v = c.reach600S { f["doc_600_s"] = v }
            f["doc_samples"] = c.samples
        }
        log.write("regen_record", f)
    }

    /// Итог прожига для баннера.
    func regenSummaryLines(_ r: RegenRecord) -> String {
        var lines: [String] = []
        if let d = r.durationMin { lines.append(String(localized: "Длительность: \(r.endObserved ? "" : "≈ ")\(Int(d.rounded())) мин")) }
        if let a = r.sootStart, let b = r.sootEnd {
            lines.append(String(localized: "Сажа: \(a.formatted(.number.precision(.fractionLength(1)))) → \(b.formatted(.number.precision(.fractionLength(1)))) г"))
        }
        if let m = r.maxTempC { lines.append(String(localized: "Макс. температура выхлопа: \(Int(m.rounded())) °C")) }
        if r.distanceKm >= 0.1 { lines.append(String(localized: "Пробег за прожиг: \(r.distanceKm.formatted(.number.precision(.fractionLength(1)))) км")) }
        return lines.joined(separator: "\n")
    }

    private static var historyURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("regen_history.json")
    }

    /// Прочитана ли история с диска. iOS часто запускает приложение в фоне при заблокированном телефоне —
    /// тогда защищённый файл может не читаться. Пока история не прочитана, файл не перезаписываем,
    /// иначе старые записи пропали бы.
    private var historyLoaded = false
    /// Есть записи, которые ещё не удалось сохранить (история не читалась).
    private var historyDirty = false

    /// nil — файл есть, но сейчас не читается (телефон заблокирован); [] — истории ещё нет.
    private static func loadHistory() -> [RegenRecord]? {
        let url = historyURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let h = try? dec.decode([RegenRecord].self, from: data) {
            // Записи, сделанные через эмулятор на Mac, — не регенерации машины: убираем и сохраняем файл без них.
            let clean = RegenHistoryPolicy.removingKnownEmulatorRecords(h)
            if clean.count != h.count {
                let enc = JSONEncoder()
                enc.dateEncodingStrategy = .iso8601
                if let out = try? enc.encode(clean) {
                    try? out.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
            return clean
        }
        // Файл повреждён: откладываем копию и начинаем заново, а не теряем молча.
        let bad = url.deletingPathExtension().appendingPathExtension("bad.json")
        try? FileManager.default.removeItem(at: bad)
        try? FileManager.default.moveItem(at: url, to: bad)
        return []
    }

    /// Дочитать историю, если при запуске она не читалась, и объединить с записями, появившимися с тех пор.
    private func ensureHistoryLoaded() {
        guard !historyLoaded, let disk = Self.loadHistory() else { return }
        historyLoaded = true
        guard !demo else { return }
        let known = Set(disk.map(\.start))
        let fresh = regenHistory.filter { !known.contains($0.start) }
        // Обновления «перепад после» для записей, которые уже были на диске.
        var merged = disk.map { old in regenHistory.first(where: { $0.start == old.start }) ?? old }
        merged.insert(contentsOf: fresh, at: 0)
        merged.sort { $0.start > $1.start }
        regenHistory = Array(merged.prefix(1000))
        log.write("history_loaded_late", ["disk": disk.count, "new": fresh.count])
    }

    private func persistHistory() {
        ensureHistoryLoaded()
        guard historyLoaded else {
            historyDirty = true
            log.write("history_save_deferred", ["records": regenHistory.count])
            return
        }
        historyDirty = false
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(regenHistory) else { return }
        // До первой разблокировки после перезагрузки файл закрыт; потом читается и в фоне.
        // Данные не секретные (время и граммы прожигов), а читать их в фоне нужно.
        do {
            try data.write(to: Self.historyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            historyDirty = true
            log.write("history_save_error", ["error": "\(error)"])
        }
    }

    var regenTitle: String {
        switch regen {
        case .inactive: return String(localized: "Нет")
        case .passive: return String(localized: "Пассивная")
        case .active: return String(localized: "АКТИВНАЯ")
        case .unknown: return running && linkState == .ready ? String(localized: "Определяется…") : String(localized: "Неизвестно")
        }
    }

    var sootText: String {
        guard let soot else { return "—" }
        if let g = soot.grams { return String(localized: "\(g.formatted(.number.precision(.fractionLength(2)))) г") }
        return String(localized: "сырые \(soot.hex)")
    }

    /// Показатели для баннера: только те, что известны. `lastKnown` — пометить, что это последние данные до обрыва.
    func dpfDetails(lastKnown: Bool = false) -> String {
        var lines: [String] = []
        if soot?.grams != nil { lines.append(String(localized: "Сажа: \(sootText)")) }
        if triggerPercent != nil { lines.append(String(localized: "Заполнение: \(percentText)")) }
        if let km = avgDistanceKm { lines.append(String(localized: "Средний пробег между регенерациями: \(km) км")) }
        if lastKnown, !lines.isEmpty { lines.insert(String(localized: "Последние данные до обрыва:"), at: 0) }
        return lines.joined(separator: "\n")
    }

    var percentText: String {
        guard let p = triggerPercent else { return "—" }
        return "\(Int(p.rounded())) %"
    }

    private func summaryText() -> String {
        var parts = [String(localized: "Регенерация: \(regenTitle)")]
        if triggerPercent != nil { parts.append(percentText) }
        if soot?.grams != nil { parts.append(sootText) }
        return parts.joined(separator: " · ")
    }

    // MARK: Live Activity

    private func activityState() -> ProbeActivityAttributes.ContentState {
        let ok = (linkState == .ready && running) || demo
        let sootShort: String = {
            guard let soot else { return "" }
            if let g = soot.grams { return String(localized: "\(g.formatted(.number.precision(.fractionLength(2)))) г") }
            return ""
        }()
        let inRegen = regen == .passive || regen == .active
        let regenStart = inRegen ? ((regen == .active ? currentRegen?.start : nil) ?? regenPhaseStartedAt) : nil
        let trendText: String? = {
            // Как на главном экране (решение владельца 29.11.2026): два знака и стрелка от 0,01 г.
            let f: (Double) -> String = { $0.formatted(.number.precision(.fractionLength(2))) }
            if regen == .active, let a = currentRegen?.sootStart, let b = soot?.grams {
                let burned = a - b
                return burned >= 0.005 ? String(localized: "↘ −\(f(burned)) с начала") : nil
            }
            guard let t = sootTrend else { return nil }
            let arrow = t.grams > 0.005 ? "↗ +" : (t.grams < -0.005 ? "↘ −" : "→ ")
            return String(localized: "\(arrow)\(f(abs(t.grams))) за \(Int(t.minutes.rounded())) мин")
        }()
        // Плашка: перепад с поправкой на нуль датчика, как на главном экране.
        let dp: Double? = dpSensorProblem ? nil : dpfPressure?.deltaKPa.map { (DPFZero.corrected($0, state: dpZero) * 10).rounded() / 10 }
        let linkText: String
        if demo { linkText = String(localized: "Демо") }
        else if ok { linkText = String(localized: "Связь есть") }
        else if releasedUntil != nil { linkText = String(localized: "Отпущен для Car Scanner") }
        else { linkText = running ? String(localized: "Нет связи") : String(localized: "Остановлено") }
        let egt: Double? = exhaust?.maxCelsius.map { $0.rounded() }
        let idle: Double? = idleDeltaKPa.map { ($0 * 10).rounded() / 10 }
        let idleLevelText: String? = dpSensorProblem ? "fault" : idleDeltaLevel?.rawValue
        let lvl: (FluidNorms.Kind, Double?) -> String? = { k, v in
            if k == .transmission, !FluidTemps.transmissionFormulaVerified { return nil }   // без оценки до сверки
            return v.flatMap { FluidNorms.level(k, $0)?.rawValue }
        }
        return .init(ok: ok,
                     linkText: linkText,
                     regenCode: regen.code ?? -1,
                     regenText: regenTitle,
                     sootText: sootShort.isEmpty ? "—" : sootShort,
                     percentText: percentText,
                     updatedAt: lastSuccessAt ?? Date(),
                     samples: samples,
                     gaps: gaps,
                     regenStart: regenStart,
                     egtC: egt,
                     deltaKPa: dp,
                     idleDeltaKPa: idle,
                     idleLevel: idleLevelText,
                     avgDistanceKm: avgDistanceKm.map(Double.init),
                     sootTrendText: trendText,
                     oilC: oilC,
                     coolantC: coolantC,
                     atfC: atfC,
                     oilLevel: lvl(.oil, oilC),
                     coolantLevel: lvl(.coolant, coolantC),
                     atfLevel: lvl(.transmission, atfC),
                     lang: AppLanguage.code,
                     demo: demo,
                     sootG: soot?.grams,
                     percent: triggerPercent,
                     kmSinceRegen: kmSinceRegenShown,
                     boardVolts: boardV.map { ($0 * 10).rounded() / 10 },
                     boardLevel: boardVLevel?.rawValue)
    }

    func summaryFields() -> [String: Any] {
        ["samples": samples, "failures": failures, "gaps": gaps,
         "max_gap_s": (maxGap * 10).rounded() / 10, "disconnects": disconnects]
    }
}

/// Причина «не удалена» словами — для окна итога, строки у кода и PDF.
enum ClearFailureText {
    static func reason(_ f: ClearFailure) -> String {
        switch f {
        case .singleUnsupported: return String(localized: "блок удаляет только все ошибки сразу")
        case .refused: return String(localized: "блок отказал в удалении")
        case .noAnswer: return String(localized: "блок не ответил")
        case .stillPresent: return String(localized: "блок продолжает видеть неисправность — она есть сейчас, нужен сервис")
        }
    }
}
