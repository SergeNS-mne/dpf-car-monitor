# DPF Car Monitor

iPhone app that watches a diesel car through a Bluetooth LE OBD-II adapter. Its main job is the diesel particulate filter (DPF): with the phone locked, it tells you by voice or a loud tone when an active regeneration starts and ends, so you don't switch the engine off in the middle of it. It also shows soot mass, filter load and temperatures, trip history, the condition of oil, turbo, EGR, injectors, transmission and air suspension, and reads (and, on request, deletes) control unit fault codes.

*Русский — ниже.*

- **Tested on:** Range Rover Sport L494 3.0 TDV6 (306DT) with a Vgate vLinker FD+ adapter. Other Land Rover / Jaguar TDV6/SDV6 diesels should work, but are not verified yet.
- **Get it:** TestFlight — https://testflight.apple.com/join/DCMa28cp (App Store release later). Step by step — [How to install](#how-to-install).
- **Privacy:** no network, no account, no analytics. [Privacy policy](https://sergens-mne.github.io/dpf-car-monitor/privacy/) · [Support](https://sergens-mne.github.io/dpf-car-monitor/support/)

## How to install

The app is not in the App Store yet. You install it through TestFlight, Apple's free app for new apps. You need an iPhone with iOS 18 or later.

1. Install **TestFlight** from the App Store.
2. On your iPhone, open this link in **Safari**: https://testflight.apple.com/join/DCMa28cp
3. Tap **"View in TestFlight"** on the page.
4. In TestFlight, tap **"Accept"**, then **"Install"**.

**If TestFlight says "Ready to Test" and asks for a code**, you don't need one. Just open the link in Safari again (step 2).

## Safety

The app only **reads** from the car. The single exception is deleting fault codes: sent only after the user taps Delete and confirms, with the engine off and the ignition on, one unit at a time. Every command goes through a read-only allow-list (`ios/DPFProbe/ProbeCore/Sources/ProbeCore/CommandSafety.swift`, `mac-lab/adapter_probe.py::safe_command`, shared cases in `shared/command_safety_cases.json`). No address or identifier scanning, no diagnostic sessions (`10`), no security access (`27`), no regeneration requests, no adapter firmware changes. Please keep it that way in pull requests.

## Repository

| Path | What |
|---|---|
| `ios/DPFProbe` | iOS app (SwiftUI, XcodeGen). Logic and tests — `ProbeCore` (Swift package). |
| `ios/DPFProbe/ProbeCore/Sources/ProbeCore/Resources/README_FOR_AI.md` | How to read the app's log — every event, field and threshold, with sources. Give it to any AI agent together with a log archive. |
| `mac-lab` | Mac tools: adapter probe (Python + bleak) and a BLE adapter emulator for testing without a car. |
| `reports` | Technical notes: BLE profile, OBD PIDs and JLR DIDs, protocol notes, captured requests. |
| `appstore` | App Store texts and reviewer notes. |
| `docs` | The website (GitHub Pages): privacy policy and support. |

## Build

```bash
brew install xcodegen
cd ios/DPFProbe && xcodegen generate && open DPFProbe.xcodeproj
cd ProbeCore && swift test
```

For your own build change `DEVELOPMENT_TEAM` and the bundle ID prefix (`bundleIdPrefix`, `PRODUCT_BUNDLE_IDENTIFIER`) in `ios/DPFProbe/project.yml`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Logs from other cars are the most valuable contribution — but never the VIN.

## Name and trademarks

"DPF Car Monitor" is the name of the author's App Store release; if you publish your own build, please use a different name and icon. Range Rover, Land Rover and Jaguar are trademarks of Jaguar Land Rover Limited; this project is not affiliated with or endorsed by JLR. Use at your own risk.

## License

[MIT](LICENSE) © 2026 Sergey Starikov

---

# DPF Car Monitor (по-русски)

Приложение для iPhone следит за дизельным автомобилем через OBD-адаптер Bluetooth LE. Главное — сажевый фильтр: при заблокированном телефоне голосом или громким сигналом сообщает о начале и конце активной регенерации. Ещё — масса сажи, температуры, поездки, состояние масла, турбины, EGR, форсунок, коробки и пневмоподвески, чтение и удаление ошибок блоков.

- Проверено на Range Rover Sport L494 3.0 TDV6 с адаптером Vgate vLinker FD+.
- TestFlight: https://testflight.apple.com/join/DCMa28cp — по шагам см. [Как установить](#как-установить).
- Руководство пользователя — [`РУКОВОДСТВО DPF Monitor.md`](РУКОВОДСТВО%20DPF%20Monitor.md).
- В машину приложение только **читает**; единственное исключение — удаление ошибок по кнопке пользователя при заглушенном двигателе.
- Как помочь: журналы с других машин — через Issues, **без VIN** (см. [CONTRIBUTING.md](CONTRIBUTING.md)).
- Лицензия — MIT. Свою сборку публикуйте под другим названием.

## Как установить

Приложения пока нет в App Store. Его ставят через TestFlight — бесплатное приложение Apple для новых программ. Нужен iPhone с iOS 18 или новее.

1. Установите из App Store приложение **TestFlight**.
2. На iPhone откройте эту ссылку в **Safari**: https://testflight.apple.com/join/DCMa28cp
3. Нажмите на странице кнопку **«View in TestFlight»**.
4. В TestFlight нажмите **«Принять»**, потом **«Установить»**.

**Если TestFlight пишет «Готово к тестированию» и просит код** — код не нужен. Просто снова откройте ссылку в Safari (шаг 2).
