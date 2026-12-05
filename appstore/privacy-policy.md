# Политика конфиденциальности — черновик для публикации

App Store требует **ссылку** на политику (поле Privacy Policy URL). Опубликовано 28.11.2026 на GitHub Pages: https://sergens-mne.github.io/dpf-car-monitor/privacy/ (репозиторий `SergeNS-mne/dpf-car-monitor`). Меняешь текст здесь — обнови и страницу.

Всё в тексте сверено с кодом на 28.11.2026 (включая чтение и удаление ошибок, вкладку «Состояние» и журнал), пункт про микрофон — 05.12.2026, сборка 1.0 (13): в коде нет записи звука (`AVAudioRecorder`, `AVAudioEngine`, вход микрофона, распознавание речи) и сети: сети в приложении нет (ни `URLSession`, ни сторонних библиотек), данные лежат только на телефоне. Кнопка поиска кода открывает браузер — это переход по ссылке, который делает сам пользователь (в запросе код ошибки и модель машины, без VIN). Если когда-нибудь появится сеть, аналитика или облако — текст и ответы «App Privacy» в App Store Connect нужно поменять **до** выпуска такой версии.

---

## Русский

**Политика конфиденциальности приложения DPF Car Monitor**

Дата вступления в силу: 5 декабря 2026 г. (первая редакция — 28 ноября 2026 г.)
Разработчик: Sergey Starikov. Связь: serge.st@yahoo.com.

**Коротко:** приложение не собирает, не передаёт и не продаёт ваши данные. Всё, что оно получает от автомобиля, остаётся на вашем iPhone.

1. **Учётные записи.** Регистрация и вход не нужны.
2. **Сеть.** Приложение не подключается к интернету: в нём нет рекламы, аналитики, отслеживания и сторонних сервисов.
3. **Bluetooth.** Приложение подключается только к OBD-адаптеру, который вы сами выбрали в настройках. Во время поездки оно только читает данные блоков управления автомобиля — двигателя, коробки передач, подвески, электропитания и других (состояние сажевого фильтра, температуры, давления, напряжение, ошибки).
4. **Чтение и удаление ошибок.** В разделе «Ошибки» приложение читает из автомобиля VIN, коды ошибок блоков управления, номера деталей и версии программ блоков. Удалить ошибки можно только вашей кнопкой, при заглушенном двигателе и включённом зажигании, после подтверждения. Других записей в автомобиль приложение не делает.
5. **Что хранится на телефоне.** Настройки, идентификатор выбранного адаптера, VIN вашего автомобиля, отчёты диагностики (до 100), список скрытых вами ошибок, история регенераций и показателей состояния, служебный журнал работы (30 дней, поездки с активной регенерацией — 90 дней, всего не больше 200 МБ; VIN в журнал не записывается). Эти данные не покидают устройство и удаляются вместе с приложением.
6. **Отправка отчёта и журнала.** Отчёт диагностики (PDF, в нём есть VIN) и журнал (в разделе «Служебное») отправляются, только если вы сами нажмёте «Отправить» и выберете, куда (почта, мессенджер и т. п.). Без этого разработчик их не получает.
7. **Поиск кода ошибки.** Кнопка поиска открывает браузер с поисковым запросом: код ошибки и модель автомобиля. VIN в запрос не входит. Дальше действует политика конфиденциальности поисковой системы.
8. **Уведомления.** Уведомления о регенерации формируются на самом телефоне; через серверы они не проходят.
9. **Микрофон.** Приложение просит доступ к микрофону, только если в настройках оповещения вы выбрали «Канал звука → Громкая связь». Тогда голос и сигнал идут в машину как телефонный звонок и слышны даже при радио, а iOS открывает канал звонка только вместе с микрофоном. Приложение ничего не записывает, не слушает и не передаёт: в нём нет функций записи звука и нет выхода в интернет. Когда приложение пользовалось микрофоном, видно в настройках iPhone: «Конфиденциальность и безопасность» → «Отчёт о конфиденциальности приложений». Доступ можно запретить в любой момент — тогда выберите «Мультимедиа».
10. **Дети.** Приложение не предназначено для детей и не собирает данные о них.
11. **Изменения.** Если политика изменится, новая редакция появится на этой странице с новой датой.

---

## English

**DPF Car Monitor — Privacy Policy**

Effective date: December 5, 2026 (first version: November 28, 2026)
Developer: Sergey Starikov. Contact: serge.st@yahoo.com.

**In short:** the app does not collect, transmit or sell your data. Everything it reads from your car stays on your iPhone.

1. **Accounts.** No registration or sign-in is required.
2. **Network.** The app does not connect to the internet. It contains no advertising, analytics, tracking or third-party services.
3. **Bluetooth.** The app connects only to the OBD adapter you select in Settings. While you drive, it only reads data from the car's control units — engine, transmission, suspension, power supply and others (particulate filter status, temperatures, pressures, voltage, fault codes).
4. **Reading and deleting fault codes.** In the Errors section the app reads the VIN, control unit fault codes, part numbers and software versions from the car. Codes are deleted only when you tap the button, with the engine off and the ignition on, after a confirmation. The app makes no other changes to the car.
5. **Data stored on the device.** Settings, the identifier of the selected adapter, your car's VIN, diagnostic reports (up to 100), the faults you chose to hide, regeneration and status history, and a technical event log (kept for 30 days, trips with an active regeneration for 90 days, up to 200 MB in total; the VIN is not written to the log). This data never leaves the device and is deleted together with the app.
6. **Sharing a report or the log.** A diagnostic report (PDF, it includes the VIN) and the log (Settings → "Service") are sent only if you tap Send and choose where to send them (email, messenger, etc.). Otherwise the developer never receives them.
7. **Searching a fault code.** The search button opens the browser with a search query: the fault code and the car model. The VIN is never included. The search engine's own privacy policy applies from there.
8. **Notifications.** Regeneration notifications are created on the phone itself and do not pass through any server.
9. **Microphone.** The app asks for microphone access only if you choose "Sound channel → Hands-free" in the alert settings. The voice and tone then play in the car like a phone call, so you hear them even over the radio, and iOS opens the call channel only together with the microphone. The app records, listens to and transmits nothing: it has no audio recording functions and no internet access. You can see when the app used the microphone in iPhone Settings → Privacy & Security → App Privacy Report. You can turn the access off at any time — then choose "Media".
10. **Children.** The app is not directed at children and does not collect data about them.
11. **Changes.** If this policy changes, the new version will be posted on this page with a new effective date.

---

## Ответы в App Store Connect → App Privacy

- «Do you or your third-party partners collect data from this app?» → **No, we do not collect data from this app.**
- На странице приложения будет значок **«Data Not Collected» / «Данные не собираются»**.

Отправка отчёта или журнала вручную и поиск кода в браузере этого не меняют: по правилам Apple данные, которые пользователь сам изредка отправляет (как обращение в поддержку), сбором не считаются, если это необязательно и понятно пользователю.
