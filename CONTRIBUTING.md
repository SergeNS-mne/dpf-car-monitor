# Contributing / Как помочь

## Logs from your car / Журналы с вашей машины

The most useful thing you can send is a trip log from a car we haven't tested yet.

1. In the app: Settings → Service → Log → "Send log archive".
2. Open an **Issue** ("Car report"), write the model, year, engine and adapter, and attach the archive.
3. **Never post a VIN.** The app does not write the VIN to the log, but check any screenshots and PDF reports before attaching them (the diagnostic PDF *does* contain the VIN).

Logs are not stored in this repository — Issues keep the code small and let everyone decide what to share.

Самое полезное — журнал поездки с машины, которую мы ещё не проверяли: Настройки → Служебное → Журнал → «Отправить архив журнала», затем Issue с моделью, годом, двигателем и адаптером. **VIN не публикуйте**: в журнале его нет, но в PDF-отчёте диагностики он есть.

## Code / Код

- Read-only by design: every new request must pass the allow-list (`CommandSafety.swift`, `adapter_probe.py::safe_command`) and get a case in `shared/command_safety_cases.json`. No ID or address scanning, no `10`/`27` sessions, no regeneration requests.
- Every new value or threshold needs a source and an entry in `README_FOR_AI.md` in the same change (`AgentGuideTests` check completeness). Renaming log fields means bumping `LogFormat.version`.
- UI strings: Russian is the source language; add the English translation in `Localizable.xcstrings` right away (`python3 scripts/check_l10n.py`).
- Run `cd ios/DPFProbe/ProbeCore && swift test` before a pull request.
