# Журнал сбоев адаптера
Обновлено 2026-11-13T10:37:01.733603+00:00.
| Журнал | Всего BLE / кандидатов | Подключение | Исход |
|---|---|---|---|
| `adapter_gatt_20261113T091510_958850Z.jsonl` | 10 / 1 | 1.505 с | завершён |
| `adapter_probe_20261113T091950_571452Z.jsonl` | 10 / 1 | 0.521 с | Expected one RPM response; got 3. No ECU guessing. |
| `adapter_probe_20261113T092819_399854Z.jsonl` | 14 / 1 | 0.454 с | завершён |
| `adapter_probe_20261113T093322_378930Z.jsonl` | 16 / 1 | 0.431 с | завершён |
| `adapter_probe_20261113T093830_834056Z.jsonl` | 11 / 1 | 0.784 с | завершён |
| `adapter_probe_20261113T100934_527666Z.jsonl` | 15 / 0 | нет с | Expected one vLinker FD-IOS; found 0. Stopping. |
| `adapter_probe_20261113T101619_674573Z.jsonl` | 17 / 0 | нет с | Expected one vLinker FD-IOS; found 0. Stopping. |
| `adapter_probe_20261113T102226_305086Z.jsonl` | 19 / 1 | 0.441 с | завершён |
| `adapter_probe_20261113T103409_199169Z.jsonl` | 20 / 1 | 0.433 с | Wrong response service or PID |

## Свидетельства владельца
- 2026-11-13T10:19:50.777935+00:00: `{"adapter_leds": "all_off", "ble_absent_in_two_bounded_scans": true, "carscanner_closed": true, "cause": "unknown", "engine_running": true, "event": "owner_observation", "owner_reports_recurrent_failure": true, "power_cycle_performed": false, "updater_closed": true}`. Источник `adapter_incident_20261113T101950_777738Z.jsonl`.
- 2026-11-13T10:22:21.364181+00:00: `{"adapter_leds": "on", "ble_recovery": "not_yet_checked", "event": "owner_power_cycle_complete", "observation_source": "owner"}`. Источник `adapter_incident_20261113T101950_777738Z.jsonl`.

Успешные ранние сеансы были штатно закрыты. Поздняя недоступность при новом поиске не является измеренным обрывом активного BLE-соединения.
Во время сбоя владелец видел погасшие индикаторы при работающем двигателе. После его физического переподключения LED загорелись, а BLE/OBD восстановились.
Напряжение OBD во время недоступности не измерялось. Из прежних 14,6 В нельзя вывести отсутствие кратковременной потери питания позднее. Причина и частота сбоя не установлены.
