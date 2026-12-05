# Заметка для проверяющих Apple и видео

Куда: App Store Connect → приложение → версия (или TestFlight → «Test Information» для внешних тестировщиков) → **App Review Information → Notes**. Лимит — 4000 знаков; текст ниже ≈ 3457 (сверен с приложением 28.11.2026: вкладки DPF · Состояние · Ошибки, название DPF Car Monitor). Вход не нужен — поле «Sign-in required» снять.

Видео прикрепляется к заметке как файл (Attachment) или ссылкой. Как снять — ниже.

## Текст заметки (вставлять как есть, на английском)

```text
WHAT THE APP DOES
DPF Car Monitor watches a diesel car through a Bluetooth LE OBD-II adapter (tested with Vgate vLinker FD+ on a Range Rover Sport 3.0 TDV6). Its main job is the diesel particulate filter (DPF): while the user drives with the phone locked, it announces the start and the end of an active DPF regeneration, so the driver does not switch the engine off in the middle of it. It also shows soot mass, filter load and temperatures; the Status tab shows oil, turbo, EGR, injectors, transmission, suspension and power supply data; the Errors tab reads fault codes of the control units and can delete them.

HARDWARE REQUIRED
The app needs a car and a BLE OBD-II adapter, so full operation cannot be shown without them. To review the interface without hardware:
1. Open the app (no account, no sign-in).
2. On the DPF tab tap "Demo" at the bottom left.
3. The DPF, Status and Errors tabs fill with sample data (the Trips tab lists real trips from the log, so it is empty on a new install). The DPF tab alternates between passive and active regeneration every 3 seconds. Tap the cards to see the reference values.
4. Status tab: sample oil, turbo, EGR, transmission, suspension and power data.
5. Errors tab: a sample diagnostic report (units, fault codes, fictional VIN, "Send PDF report"). Deleting needs a real car, so in demo it only shows what to do first.
6. To hear the alert: Settings (gear icon) > "Regeneration alert" > "Test alert".
7. Tap "Demo" again to leave demo mode.

BACKGROUND MODES
- bluetooth-central: the app polls the OBD adapter while in the background. Each adapter reply wakes the app; when the car is switched off the adapter disappears, the app goes idle, and iOS relaunches it when the adapter reappears on the next engine start.
- audio: used only to play short audible alerts while the phone is locked: a spoken phrase ("DPF regeneration started" / "DPF regeneration finished") or a short alert tone, similar to turn-by-turn navigation prompts. The audio session is activated only for the alert and deactivated right after it. The app never plays silent or continuous audio to stay alive in the background.
Alerts happen only at the start and the end of an active regeneration, and if the connection drops during one.

MICROPHONE (since build 1.0 (13))
- The microphone permission is requested only when the user chooses Settings > "Regeneration alert" > "Sound channel" > "Hands-free". Many car stereos do not play the phone's media audio while the radio is on, but they do play hands-free (call) audio over any source. To route the alert there, the app uses the playAndRecord category with the Bluetooth HFP option, which requires microphone permission.
- The app never records or processes microphone input and has no network access. With the default "Media" channel the microphone is not used at all.

DIAGNOSTICS AND DELETING CODES
- While monitoring, the app sends read-only requests: standard OBD-II PIDs and read-only data identifiers (UDS 0x22) to a fixed list of Land Rover / Jaguar unit addresses. No address or identifier scanning.
- Reading faults (Errors tab): OBD-II services 03/07/0A, UDS ReadDTCInformation (0x19 0x02) to the same fixed list, identification (VIN 09 02, part number and software 22 F1xx).
- Deleting (OBD 04, UDS 0x14) is sent only after the user taps "Delete" and confirms, only with the engine off and the ignition on (engine speed 0, vehicle speed 0), one unit at a time. Codes are saved in the report first and the unit is read again afterwards. Deleting is never part of the background polling.

SAFETY AND PRIVACY
- Apart from deleting codes on request, the app only reads. It never changes unit settings, starts a regeneration or changes adapter firmware.
- No network access by the app, no account, no analytics, no ads. The VIN, reports and log stay on the device; a PDF report or the log leaves the phone only through the iOS share sheet when the user sends it. The search button opens the browser with the fault code and car model (no VIN).
- Privacy policy: https://sergens-mne.github.io/dpf-car-monitor/privacy/

CONTACT
Sergey Starikov, serge.st@yahoo.com
```

## Как снять видео (≈ 1–2 минуты, дома, без машины)

Нужны Mac с эмулятором адаптера и iPhone с установленной сборкой.

1. На Mac в обычном Терминале: `swift mac-lab/vlinker_emulator.swift` — Mac притворяется адаптером vLinker.
2. На iPhone в приложении: «Настройки» → «Найти адаптер» → выбрать эмулятор → «Включить мониторинг». Оповещение — «Голос».
3. Включить запись экрана на iPhone (Пункт управления → запись, **долгим нажатием включить микрофон**, иначе голоса на видео не будет). Лучше параллельно снимать телефон на вторую камеру — так слышно и звук из динамика.
4. Включить музыку, **заблокировать телефон**.
5. В Терминале эмулятора ввести `active` → телефон говорит «Началась регенерация ДПФ», музыка притихает и возвращается.
6. Подождать 10–20 с, ввести `none` → «Регенерация ДПФ завершена».
7. Разблокировать, показать главный экран и плашку на экране блокировки / в Dynamic Island.

Для проверяющих лучше английский голос: на iPhone «Настройки → Приложения → (приложение) → Язык → English» на время записи.

Видео — не публиковать: оно идёт только в App Store Connect. В кадре не должно быть VIN, номера машины и личных уведомлений (включить фокус «Не беспокоить» с разрешением для приложения).

## TestFlight → Test Information (внешнее тестирование)

**Beta App Description — русский:**

```text
DPF Car Monitor следит за дизельным автомобилем через OBD-адаптер Bluetooth LE. Главное — сажевый фильтр (DPF): при заблокированном телефоне приложение голосом или громким сигналом сообщает о начале и конце активной регенерации, чтобы не заглушить двигатель посреди прожига. На экране — масса сажи, заполнение фильтра, температуры.

Вкладка «Состояние» — масло, турбина, EGR, форсунки, коробка, подвеска, питание. Вкладка «Ошибки» — ошибки всех блоков с отчётом PDF и удаление ошибок одного блока при заглушенном двигателе. В машину приложение только пишет запрос на удаление ошибок по вашей кнопке, всё остальное — только чтение.

Проверено на Range Rover Sport L494 3.0 TDV6 с адаптером Vgate vLinker FD+. На других Land Rover и Jaguar с дизелями TDV6/SDV6 должно работать, но не проверено — это и просим проверить.

Нужны iPhone и OBD-адаптер Bluetooth LE. Без машины интерфейс можно посмотреть кнопкой «Демо».

Как помочь: после поездки откройте Настройки → Служебное → Журнал → «Отправить архив журнала» и пришлите архив на serge.st@yahoo.com, напишите модель, год и двигатель. Замечания — через «Отправить отзыв» в TestFlight.
```

**Beta App Description — English:**

```text
DPF Car Monitor watches a diesel car through a Bluetooth LE OBD adapter. Its main job is the diesel particulate filter (DPF): with the phone locked, it tells you by voice or a loud tone when an active regeneration starts and ends, so you do not switch the engine off in the middle of it. The main screen shows soot mass, filter load and temperatures.

The Status tab shows oil, turbo, EGR, injectors, transmission, suspension and power data. The Errors tab reads the fault codes of all units with a PDF report and deletes the codes of one unit with the engine off. The only thing the app ever writes to the car is a delete request when you tap the button; everything else is read-only.

Tested on a Range Rover Sport L494 3.0 TDV6 with a Vgate vLinker FD+ adapter. Other Land Rover and Jaguar cars with TDV6/SDV6 diesels should work but are not tested yet: this is what we ask you to check.

You need an iPhone and a Bluetooth LE OBD adapter. Without a car, tap "Demo" to see the interface.

How to help: after a drive open Settings > Service > Log > "Send log archive" and email the archive to serge.st@yahoo.com with the car model, year and engine. Other remarks: "Send Beta Feedback" in TestFlight.
```

- **Feedback Email:** serge.st@yahoo.com
- **Marketing URL:** https://sergens-mne.github.io/dpf-car-monitor/
- **Privacy Policy URL:** https://sergens-mne.github.io/dpf-car-monitor/privacy/
- **Sign-in required:** нет
- **Contact:** Sergey Starikov, serge.st@yahoo.com, телефон — владелец

**What to Test (сборка 1.0 (1), 28.11.2026) — русский:**

```text
Первая сборка. Проверьте: подключение к адаптеру (Настройки → Адаптер OBD), оповещение о начале и конце регенерации при заблокированном телефоне, вкладку «Состояние» и чтение ошибок на вкладке «Ошибки». Особенно ждём отзывов с других машин, кроме Range Rover Sport L494: какие показатели пустые или неверные. После поездки пришлите журнал: Настройки → Служебное → Журнал → «Отправить архив журнала».
```

**What to Test — English:**

```text
First build. Please check: connecting to the adapter (Settings > OBD adapter), the alerts at the start and end of a regeneration with the phone locked, the Status tab and reading fault codes on the Errors tab. Feedback from cars other than the Range Rover Sport L494 is especially welcome: which values are empty or wrong. After a drive, send the log: Settings > Service > Log > "Send log archive".
```

**Состояние на 28.11.2026:** всё выше внесено в App Store Connect (контакт для проверяющих: Sergey Starikov, телефон владельца, serge.st@yahoo.com). Внешняя группа «Тестировщики»; сборка 1.0 (1) отправлена на Beta App Review. Публичная ссылка создана 28.11: **https://testflight.apple.com/join/DCMa28cp** (открыта для всех, без лимита) — заработает, когда Apple одобрит сборку в группе.

**Сборка 1.0 (8) — внешнее тестирование (02.12.2026).** Сборка 1 одобрена Apple (Beta App Review, ~3 дня с выходными); сборка 8 добавлена в группу «Тестировщики» и одобрена сразу. «Что тестировать»:

```text
Новое: название DPF Car Monitor; когда машина заглушена или нет связи, на экране остаётся последняя сажа с временем замера, заполнение и пробег между регенерациями; вкладка «Состояние» работает по профилю машины; на плашке сажа с двумя знаками. Проверьте: подключение к адаптеру, оповещение о начале и конце регенерации при заблокированном телефоне, «Состояние» и «Ошибки». Особенно ждём отзывов с других машин, кроме Range Rover Sport L494 2017: какие показатели пустые или неверные. После поездки пришлите журнал: Настройки → Служебное → Журнал → «Отправить архив журнала».
```

