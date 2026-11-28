# Страница в App Store — тексты и поля

Всё для App Store Connect → приложение → вкладка версии и «App Information». Длины проверены (лимиты Apple в скобках). Тексты сверены с приложением 28.11.2026: мониторинг регенерации, вкладка «Состояние», чтение/удаление ошибок. Языки страницы: русский и английский — как в самом приложении.

## Правило про товарные знаки

«Range Rover», «Land Rover», «JLR», «vLinker» — чужие товарные знаки (правила Apple 2.3.7 и 5.2):
- **нельзя** в названии, подзаголовке, ключевых словах и на иконке;
- **можно** в описании как указание совместимости («совместимо с …», «проверено на …»).

Поэтому в ключевых словах их нет, а в описании они только в разделе «Совместимость».

## Основное

| Поле | Значение |
|---|---|
| Название (30) | `DPF Car Monitor` |
| Категория | Утилиты (Utilities); вторая — не нужна |
| Возрастной рейтинг | 4+ (в анкете на все вопросы — «нет») |
| Цена | Бесплатно (решение 28.11: без платного договора и банка) |
| Страны | Все доступные (решение 28.11) |
| ЕС, статус продавца (DSA) | Не продавец (решение 28.11: бесплатно, без рекламы и покупок) |
| Copyright | `2026 Sergey Starikov` |
| Bundle ID | `ru.rrsport.dpfprobe` (менять нельзя после первой загрузки) |
| Вход для проверяющих | не нужен |

Названия других приложений (Car Scanner и т. п.) в тексты страницы не ставим — Apple это не любит.

## Ссылки (обязательны две)

- **Privacy Policy URL** — https://sergens-mne.github.io/dpf-car-monitor/privacy/
- **Support URL** — https://sergens-mne.github.io/dpf-car-monitor/support/
- **Marketing URL** (необязательно) — https://sergens-mne.github.io/dpf-car-monitor/

Сайт — GitHub Pages из публичного репозитория `SergeNS-mne/dpf-car-monitor` (только страницы, без кода).

---

## Русский

**Подзаголовок (30):**
```text
Прожиг, подвеска, ошибки OBD
```

**Ключевые слова (100, через запятую без пробелов):**
```text
дпф,сажевый фильтр,регенерация,прожиг,сажа,ошибки,obd2,elm327,дизель,масло,акпп,пневмоподвеска
```

**Рекламный текст (170):**
```text
Узнайте о начале регенерации сажевого фильтра в пути — голосом, даже когда телефон заблокирован. И не глушите двигатель, пока она не закончится.
```

**Описание (4000):**
```text
DPF Car Monitor следит за дизельным автомобилем через OBD-адаптер Bluetooth LE. Главное — сажевый фильтр (DPF): приложение сообщает, когда начинается и заканчивается активная регенерация. Кроме того, оно показывает состояние масла, турбины, EGR, коробки, пневмоподвески и питания, читает и удаляет ошибки блоков управления.

Зачем это нужно
Если заглушить двигатель посреди регенерации, сажа не прогорает, фильтр забивается быстрее, а масло разжижается топливом. Приложение подскажет: «Началась регенерация ДПФ» — значит, лучше проехать ещё немного; «Регенерация ДПФ завершена» — можно глушить.

Работает в фоне
• Мониторинг включается один раз. Телефон можно заблокировать и включить навигатор или музыку.
• Когда машина заглушена, приложение засыпает; при следующем запуске двигателя iPhone сам будит его.
• Оповещения — только о начале и окончании активной регенерации (и об обрыве связи во время неё). Никаких периодических сообщений.
• Голос, громкий сигнал или без звука. Звук — на громкости мультимедиа, как у навигатора: его слышно в движении.

Что видно на экране
• Регенерация: нет / пассивная / активная, с таймером.
• Масса сажи в граммах и график за последние 30 минут.
• Заполнение фильтра и средний пробег между регенерациями.
• Температура выхлопа и перепад давления на фильтре — с нормами.
• Температуры масла, охлаждающей жидкости и АКПП.
• История регенераций за 30 дней.
• Плашка на экране блокировки и в Dynamic Island.

Поездки
• Каждая поездка: итоги и графики сажи, температуры и регенерации на общей шкале времени.
• «Что копит сажу» — сравнение поездок между собой.

Состояние машины
• Вкладка «Состояние»: масло, охлаждение и питание, турбина и наддув, EGR, форсунки, коробка, пневмоподвеска, шины — с нормами; карточка раскрывается в подробности.

Ошибки и диагностика
• Вкладка «Ошибки» в нижнем меню: если двигатель сообщил об ошибке во время поездки, на вкладке появляется красный кружок с числом текущих ошибок.
• Диагностика всех блоков машины примерно за минуту: какие блоки ответили, коды ошибок с расшифровкой, состояние «активна» или «сохранена».
• Стандартные коды показываются с полным названием на русском или английском. По каждому коду — поиск в интернете с моделью машины.
• VIN читается из машины и расшифровывается без интернета.
• Отчёт по каждой проверке хранится на телефоне; его можно отправить сервису в PDF — с номером детали и версией программы каждого блока с ошибками.
• Удаление ошибок — по одной, по блоку или все сразу. Только по вашей кнопке, при заглушенном двигателе и включённом зажигании, с подтверждением; коды до удаления остаются в отчёте, после удаления блок читается повторно.
• Ошибку, о которой вы знаете, можно скрыть для этой машины — она перестанет попадать в счётчик.

Безопасно для автомобиля
Во время поездки приложение только читает данные. Единственная команда, которая что-то меняет в машине, — удалить ошибки, и она уходит, только когда вы сами нажали «Удалить» и подтвердили. Оно не меняет настройки блоков, не запускает регенерацию и не обновляет прошивку адаптера.

Конфиденциальность
Без регистрации, без рекламы и аналитики. Приложение не передаёт данные: VIN, отчёты и журнал остаются на телефоне. Отчёт или журнал уходят, только если вы сами их отправите. Кнопка поиска открывает браузер с кодом ошибки и моделью машины — без VIN.

Совместимость
• Автомобили: Range Rover (L405) и Range Rover Sport (L494) с дизелем 3.0 TDV6 / SDV6 (306DT). Проверено на Range Rover Sport L494 3.0 TDV6. На других машинах заводские показатели могут не читаться — тогда вместо значения «—».
• Адаптер: Bluetooth LE (BLE) с командами ELM327, CAN и автоматическим сном при заглушенном двигателе. Проверено на Vgate vLinker FD+. Адаптеры с классическим Bluetooth и Wi-Fi не поддерживаются.
• Для другого приложения диагностики — пауза в строке связи: к адаптеру подключается только одно приложение.
• Посмотреть приложение без машины можно в демо-режиме: кнопка «Демо» внизу экрана.

Нужен OBD-адаптер BLE — он продаётся отдельно.
```

---

## English

**Subtitle (30):**
```text
Regen, suspension, OBD faults
```

**Keywords (100):**
```text
particulate filter,regeneration,soot,obd2,elm327,diesel,fault codes,check engine,oil,air suspension
```

**Promotional text (170):**
```text
Know when your diesel particulate filter starts regenerating — spoken alerts even with the phone locked. Don't switch the engine off until it's done.
```

**Description (4000):**
```text
DPF Car Monitor watches a diesel car through a Bluetooth LE OBD adapter. Its main job is the diesel particulate filter (DPF): it tells you when an active regeneration starts and when it ends. It also shows the condition of the oil, turbo, EGR, transmission, air suspension and power supply, and reads and deletes control unit fault codes.

Why it matters
Switching the engine off in the middle of a regeneration leaves the soot unburned, clogs the filter sooner and dilutes the oil with fuel. The app tells you: "DPF regeneration started" — better keep driving a little longer; "DPF regeneration finished" — safe to switch off.

Works in the background
• Turn monitoring on once. Lock the phone, use navigation or music.
• When the car is switched off, the app goes to sleep; on the next engine start iPhone wakes it up automatically.
• Alerts only at the start and the end of an active regeneration (and if the connection drops during one). No periodic messages.
• Voice, a loud tone or silence. Sound plays at media volume like navigation prompts, so you hear it while driving.

On the screen
• Regeneration: none / passive / active, with a timer.
• Soot mass in grams and a 30-minute chart.
• Filter load and average distance between regenerations.
• Exhaust temperature and filter differential pressure, with reference values.
• Oil, coolant and transmission temperatures.
• 30-day regeneration history.
• Live Activity on the Lock Screen and in the Dynamic Island.

Trips
• Every trip: totals and charts of soot, temperature and regeneration on one timeline.
• "What builds up soot" compares your trips.

Car status
• Status tab: oil, cooling and power, turbo and boost, EGR, injectors, transmission, air suspension and tyres — with reference values; tap a card for details.

Fault codes and diagnostics
• Errors tab in the bottom bar: if the engine reports a fault while you drive, a red badge shows how many faults there are now.
• Scan every control unit of the car in about a minute: which units answered, fault codes with their meaning, "active" or "stored" state.
• Standard codes come with their full name in English or Russian. Search any code on the web together with the car model.
• The VIN is read from the car and decoded offline.
• Every check is saved as a report on the phone; send it to your workshop as a PDF, with the part number and software version of each unit that has codes.
• Delete codes one by one, per unit or all at once — only when you tap Delete, with the engine off and the ignition on, after a confirmation. The codes are kept in the report and the unit is read again right after deleting.
• Hide a fault you already know about for this car, so it no longer shows up in the badge.

Safe for your car
While you drive, the app only reads data. The only command that changes anything in the car is delete codes, and it is sent only after you tap Delete and confirm. It never changes control unit settings, starts a regeneration or updates the adapter firmware.

Privacy
No sign-up, no ads, no analytics. The app does not transmit your data: the VIN, reports and log stay on your phone. A report or log leaves the phone only if you send it yourself. The search button opens the browser with the fault code and the car model — never the VIN.

Compatibility
• Cars: Range Rover (L405) and Range Rover Sport (L494) with the 3.0 TDV6 / SDV6 diesel (306DT). Tested on a Range Rover Sport L494 3.0 TDV6. On other cars manufacturer-specific values may not be available; the app then shows "—".
• Adapter: Bluetooth LE (BLE) with ELM327 commands, CAN support and automatic sleep when the engine is off. Tested with Vgate vLinker FD+. Classic Bluetooth and Wi-Fi adapters are not supported.
• Need another diagnostic app? Tap pause in the connection row: only one app can use the adapter at a time.
• Try the app without a car in demo mode: the Demo button at the bottom of the screen.

Requires a BLE OBD adapter, sold separately.
```

---

## Скриншоты

Обязателен один набор: iPhone 6,9" (1320 × 2868 или 1290 × 2796), 3–10 шт. для каждого языка. Меньшие размеры App Store делает сам.

Снимать в демо: кнопка «Демо» внизу экрана (или запуск с Mac `-demoDPF active`, `-demoDiagnostics -openDiagnostics [-openReport]`) — примерные данные и примерные ошибки с вымышленным VIN, без машины. Предлагаемый набор: главный экран при активной регенерации; при пассивной; плашка Dynamic Island / экран блокировки; экран «Диагностика» с текущей ошибкой; отчёт с блоками и кодами; история регенераций; настройки оповещения. На снимках — только вымышленный VIN.
