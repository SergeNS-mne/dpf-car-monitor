# Профили автомобилей — исследование (28.11.2026)

Задача владельца: охватить дизельные Range Rover L405 и Range Rover Sport L494, а не только нашу машину (L494 MY2017, 3.0 TDV6, одна турбина). Ниже — только найденное в источниках; «не подтверждено» — так и помечено.

## 1. Как устроены профили в готовых решениях

### OBDb (открытая база, github.com/OBDb)
- **Один репозиторий на марку-модель** (`Land-Rover-Range-Rover`, `Land-Rover-Discovery`…) + общий на марку (`Land-Rover`). Файл `signalsets/v3/default.json`; допускаются файлы на диапазон лет (`2012-2020.json`), загрузчик берёт самый узкий подходящий ([README](https://github.com/OBDb/.github/blob/main/profile/README.md), [loader](https://github.com/OBDb/.schemas/blob/main/python/signalsets/loader.py)). `generations.yaml` — поколения по годам (L405: 2012–2021).
- **Отдельного репозитория Range Rover Sport нет.**
- **Команда** ([схема](https://github.com/OBDb/.schemas/blob/main/signals.json)): `hdr` (заголовок), `rax` (адрес ответа), `cmd` (`{"22":"061F"}`), `freq` (с), `filter`, `dbgfilter`, `signals`; у сигнала — `id`, `name`, `path`, `suggestedMetric`, `fmt` (`bix`, `len`, `sign`, `mul`, `div`, `add`, `min`, `max`, `unit`, `map`).
- Пример из `Land-Rover`: `{"hdr":"7E0","dbg":true,"cmd":{"22":"061F"},"signals":[{"id":"LANDROVER_DPF_SOOT_MASS","fmt":{"len":16,"mul":20,"div":13107}}]}` — масштаб 1/655,35, как у нас; помечен `dbg` (не проверен).
- **Фильтр по модельным годам** на уровне команды: `{from, to, years}` ([ecu_entries.py](https://github.com/OBDb/.schemas/blob/main/python/ecu_entries.py)). Пример Discovery: `061F` с `"filter":{"from":2020}`.
- **Фильтра по двигателю нет.** Варианты кладут рядом (`…_SOOT`, `…_SOOT_V2`); что машина не поддерживает — она не отвечает.
- **Проверка:** `tests/test_cases/<год>/command_support.yaml` (поддержанные/неподдержанные команды по блокам) и `commands/<hdr>.<rax>.<cmd>.yaml` (сырой ответ → ожидаемое значение); VIN вычищается. `dbgfilter` — годы без тестовых данных.
- **Слои:** сначала стандарт SAE J1979, потом модель, если пусто — марка.
- **Лицензия данных — CC BY-SA 4.0**; авторы просят тех, кто выпускает продукт с их данными, написать до запуска (support@clutch.engineering). Формат (схема) взять можно, данные — с атрибуцией и той же лицензией.
- Приложение авторов (Pelican, бывш. Sidecar): машина добавляется по VIN, при подключении VIN читается из машины и сопоставляется ([handbook](https://pelican.clutch.engineering/handbook/first-drive/add-your-car)).

### Другие
- **Car Scanner:** профили выбирает пользователь; если модели нет — «марка + OBD-II» ([FAQ](https://www.carscanner.info/faq/)). Список профилей по модели/годам/двигателю (по нашим перехватам: «Range Rover Sport 2017-2022 L494 3.0 Diesel», «Range Rover 2014-2015 L405 3.0 Diesel V6», «Range Rover 2013-2016 V8 4.4 Diesel», «Range Rover 2017-2021»). Свои датчики: команда, заголовок, формула A/B/C ([инструкция](https://carscanner.info/?p=235)). Автоопределение по VIN — не подтверждено.
- **OBD Fusion / OBDLink:** читает VIN и заполняет год/марку/модель/комплектацию; не смог — пользователь выбирает сам ([поддержка](https://support.scantool.net/support/solutions/articles/43000682239-edit-your-vehicle-settings)).
- **Torque Pro:** CSV `Name, ShortName, ModeAndPID, Equation, Min, Max, Units, OBD Header`, выбора машины нет ([wiki](https://wiki.torque-bhp.com/view/PIDs)). **AndrOBD:** CSV с байтами/битами и формулой ([wiki](https://github.com/fr3ts0n/AndrOBD/wiki/OBD-Data-model)).
- **Автоопределение — стандартные кирпичики:** `0902` VIN, `0151` тип топлива (4 — дизель), `0100` карта поддерживаемых PID, UDS `F190` VIN, `F187/F188/F18C` номера блока ([OBD-II PIDs](https://en.wikipedia.org/wiki/OBD-II_PIDs)). Готовой процедуры «подтвердить профиль пробным запросом» не найдено; ближе всего — списки поддержанных команд по годам у OBDb.

## 2. Дизели L405 / L494

| Двигатель | L405 | L494 | Турбина | ЭБУ | AdBlue | Источник |
|---|---|---|---|---|---|---|
| 3.0 TDV6 258 л. с. | MY13–MY18/19 | MY14–MY18 | одна (после MY15.5; по одному форуму MY14–15.0 была двойная) | Bosch EDC17CP11 (MY13–14) → EDC17CP55 (MY15+) | US MY16 — SCR | [Abrites](https://abrites.com/ecu_tables/index?page=1169), [NHTSA TSB](https://static.nhtsa.gov/odi/tsbs/2017/MC-10117035-9999.pdf), [fullfatrr](https://fullfatrr.com/forum/post715540.html) |
| 3.0 SDV6 292 / 306 л. с. (+ Hybrid 340) | Hybrid | 292 до MY15, 306 MY16–MY20 | две, последовательные | EDC17 (то же семейство) | Euro 6 с MY16 | [Autocar](https://autocar.co.uk/node/67029), [Byteflash](https://byteflash.co.uk/tuning-files/land-rover/range-rover-rr-sport/2012-2018-l405-l494/3-0-sdv6-292hp/) |
| 3.0 SDV6 275 / 249 л. с. | 275, MY19–20 | 249, MY19–20 | две | не подтверждено | Euro 6d-temp | [JLR 2018 RR](https://media.jlr.com/corporate/news/2018/07/luxury-range-rover-gets-even-more-refined), [JLR 2018 RRS](https://media.jlr.com/corporate/news/2018/07/new-engine-and-driver-tech-upgrade-range-rover-sport) |
| 4.4 SDV8 339 л. с. | MY13–MY20 | MY14–MY20 | две (меньшая с запорным клапаном — форум) | EDC17CP11 → CP55 | с сент. 2015 (форум) | [Abrites](https://abrites.com/ecu_tables/index?page=1171), [fullfatrr](https://www.fullfatrr.com/forum/post480573.html) |
| 2.0 SD4 Ingenium 240 л. с. | — | MY17–MY18 | две | не подтверждено | не подтверждено | [Wikipedia](https://en.wikipedia.org/wiki/Ingenium_engine_family) |
| 3.0 Ingenium I6 MHEV D250/D300/D350 | MY21–22 | MY21–22 | не подтверждено | **Bosch MD1CP007 — другое семейство** | Euro 6d | [JLR 2020](https://media.jlr.com/corporate/news/2020/07/range-rover-sport-enhanced-special-edition-models-and-powerful-new-straight-six-mild), [Autotuner](https://www.autotuner.com/blogs/news/bosch-md1cp007-md1cp017-mg1cs028) |

- **TDV6 / SDV6 / SDV8 в одном модельном году — одно семейство ЭБУ Bosch EDC17** (Abrites). Общие DID вероятны, но не подтверждены. Владельцы TDV6 и SDV8 в одной теме читают «граммы сажи» через Car Scanner ([fullfatrr](https://www.fullfatrr.com/forum/post701794.html)).
- **Моно/битурбо:** в документах JLR «TDV6 3.0L Diesel – Gen 2» охватывает и двухтурбинную версию (гибрид); у двухтурбинных есть свои DID и коды запорного клапана турбины (P22CF, DID `03F0`; в руководстве L494 — `03F1` «положение заслонки отключения турбины») ([TOPIx-выдержка](https://www.rrsport.co.uk/gallery/albums/userpics/23778/Pages%20from%20ENGINE%20CONTROL%20MODULE%20%28ECM%29%20-%203.0L%20TDV6%20-%20HYBRID%20ELECTRIC%20VE.pdf)).
- **Переломы по годам:** EDC17CP11 → CP55 около MY15; Euro 6/SCR с MY16; MY19 — SDV6 275/249 (Euro 6d-temp); MY21 — Ingenium I6, новый ЭБУ MD1. Наша L494 MY17 отвечает по CAN `7E0/7E8`.
- **DPF:** у всех — пассивная и активная регенерация. Начало регенерации, по наблюдениям владельцев, ≈ 20–25 г у TDV6 и SDV8 (форум); опубликованных порогов для SDV8 и Ingenium не найдено.
- Знак двигателя в VIN после 2018 — не найден.

## 3. Решения владельца (28.11.2026)

- **Охват — только 306DT (3.0 V6: TDV6 моно-, SDV6 битурбо) и 448DT (4.4 SDV8)** в L405 и L494. Ingenium (MY21+) и SD4 — вне задачи.
- **Деление как у Car Scanner — по поколениям:** до MY2016 (диагностика SDD) и MY2017+ (дилерский Pathfinder по DoIP). Профили Car Scanner, которые мы видели: «Range Rover 2014-2015 L405 3.0 Diesel V6», «Range Rover 2013-2016 V8 4.4 Diesel», «Range Rover Sport 2017-2022 L494 3.0 Diesel», «Range Rover 2017-2021» (перехвачены 21.11 — таблица в «ИДЕИ И РЕКОМЕНДАЦИИ», раздел 6).
- **Ориентир — российский рынок: Евро-5, обычный DPF, без AdBlue.** На машине владельца (L494 MY2017) коды AdBlue `05C1`/`05FC` в пробе 21.11 дали нули — сходится.
- Уточнение по протоколу: адаптер ELM327 (vLinker FD+) работает только по CAN. Машина владельца MY2017 отвечает блоком двигателя `7E0/7E8` по CAN (проверено). DoIP — подключение дилерского инструмента; для нас разница поколений — в наборе DID и прошивке блоков, а не в способе связи.
- **Добавить Discovery 4 (L319) и Discovery 5 (L462)** с 306DT (владелец, 28.11). Годы и мощности по Discovery ещё не сверены с источниками: по общим сведениям 306DT стоял на Discovery 4 (2010–2016) и Discovery 5 (2017 — около 2020, до перехода на Ingenium); 448DT на Discovery не ставился — **проверить** перед составлением профилей. В OBDb есть репозиторий `Land-Rover-Discovery` (`061F` с фильтром `from: 2020` — вероятно, уже Ingenium).

