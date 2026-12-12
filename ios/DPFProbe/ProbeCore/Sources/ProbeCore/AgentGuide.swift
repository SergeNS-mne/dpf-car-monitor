import Foundation

// MARK: - Инструкция для ИИ-агента (README_FOR_AI.md)
//
// Текст лежит в `Resources/README_FOR_AI.md` и попадает в приложение при каждой сборке. Части, которые обязаны
// совпадать с кодом, подставляются отсюда: версия, столбцы CSV, пороги. Тесты (`AgentGuideTests`) не дают
// собрать версию, где у столбца нет описания или событие журнала не названо в инструкции.

/// Версия формата журнала: менять при переименовании полей, событий или столбцов.
public enum LogFormat {
    public static let version = 5   // 2 — 22.11.2026: файл на поездку, .jsonl.gz со сводкой, regen_event.kind;
                                    // 3 — 23.11.2026: dp_idle_median_kpa — за вычетом нуля датчика (dp_zero);
                                    // 4 — 25.11.2026: state.csv — давление в опорах в условных единицах (`опора_*_ед`)
                                    // 5 — 12.12.2026: `oil_service` без `baseline` и `service_odometer_km` (пробег ТО
                                    //     считается из рынка машины, не пишется); события `last_service`, `car_market`
}

/// Пороги массы сажи (руководство JLR L494, Exhaust System; наблюдение владельца).
public enum SootNorms {
    /// На этой машине активная регенерация запускается около 20 г (наблюдение владельца).
    public static let typicalRegenG = 20.0
    /// До 23 г регенерация в движении ещё возможна.
    public static let stillPossibleG = 23.0
    /// Жёлтое предупреждение на приборке.
    public static let yellowG = 27.0
    /// Красное предупреждение («к дилеру»).
    public static let redG = 30.5
    /// Регенерация невозможна — замена DPF.
    public static let replaceG = 31.5
}

public enum AgentGuide {
    public static let fileName = "README_FOR_AI.md"

    /// Описание каждого столбца CSV: что, единица, откуда.
    public static let columnNotes: [String: String] = [
        "время": "время телефона, ГГГГ-ММ-ДД ЧЧ:ММ:СС (местное)",
        "группа": "группа «Состояния»: oil, turbo, egr, fuel, gearbox, suspension, tyres",
        "скорость_кмч": "скорость, км/ч (`010D`)",
        "обороты": "обороты двигателя, об/мин (`010C`)",
        "регенерация": "состояние регенерации по `018B`: inactive / passive / active / unknown",
        "заполнение_проц": "порог запуска регенерации, % (`018B`, байт C), к 100 % — скоро активная регенерация",
        "сажа_г": "масса сажи в DPF, г (`22061F`, (A·256+B)/655,36)",
        "выхлоп_макс_C": "самая высокая температура выхлопа, °C (`0178`); активная регенерация ≈ 550–650 °C",
        "перепад_DPF_кПа": "перепад давления на DPF, кПа (`017A`); с нормой сравнивать только на холостых",
        "ОЖ_C": "температура охлаждающей жидкости, °C (`0105`)",
        "масло_C": "температура моторного масла, °C (`015C`)",
        "АКПП_C": "температура масла АКПП, °C (`221E69`, коробка 7E1)",
        "пробег_с_регенерации_км": "пробег после последней регенерации по счётчику ЭБУ, км (`220434`, с 27.11.2026 читается раз в 30 с, до того — раз в 5 мин: значение повторяется до следующего чтения)",
        "масло_мм": "уровень масла, мм (`2203E6`); на ходу занижен — смотреть только верные замеры",
        "масло_л": "объём масла по расчёту ЭБУ, л (`2203F2`); на ходу занижен",
        "масло_верный_замер": "«да» — машина стояла на холостых ≥ 3 мин или это первый замер после запуска: уровню можно верить",
        "до_ТО_км": "пробег до ТО по машине, км (`220396`); с ТО пройдено = интервал машины (13 000) − это значение",
        "одометр_км": "одометр, км (`22DD01`)",
        "ГБЦ_C": "температура головки блока, °C (`22051D`)",
        "топливо_C": "температура топлива, °C (`220522`)",
        "сеть_В": "напряжение питания ЭБУ двигателя, В (`22F442`)",
        "лопатки_задано": "турбина: заданное положение лопаток, % (`2203E0`); 100 % — закрыты",
        "лопатки_факт": "турбина: измеренное положение, % (`220347`); должно совпадать с заданным",
        "наддув_задано_кПа": "давление наддува заданное, кПа абсолютного (`0170`)",
        "наддув_факт_кПа": "давление наддува фактическое, кПа абсолютного (`0170`)",
        "ДМРВ_гс": "расход воздуха, г/с (`0166`)",
        "воздух_после_ИК_C": "температура воздуха после интеркулера, °C (`22051C`)",
        "турбина2_заслонка_задано": "только двухтурбинные: заслонка отключения второй турбины, заданное открытие, % (`2203F0`); не проверено ни на одной машине, масштаб — предположение; у одной турбины пусто",
        "турбина2_заслонка_факт": "только двухтурбинные: заслонка второй турбины, измеренное открытие, % (`2203F1`); должно идти за заданным; не проверено",
        "EGR_задано": "клапан EGR: заданное открытие, % (`2203FB`)",
        "EGR_факт": "клапан EGR: фактическое положение, % (`22052E`); норма — на 2–4 выше заданного",
        "байпас_команда": "байпас охладителя EGR: команда ЭБУ, % (`2203C5`); ≥ 50 — открыт",
        "газы_EGR_C": "температура газов EGR, °C (`016B`)",
        "форсунка1_мг": "поправка подачи цилиндра 1, мг/ход (`22061B`); норма — около 0",
        "форсунка2_мг": "поправка подачи цилиндра 2, мг/ход (`22061B`)",
        "форсунка3_мг": "поправка подачи цилиндра 3, мг/ход (`22061B`)",
        "форсунка4_мг": "поправка подачи цилиндра 4, мг/ход (`22061B`)",
        "форсунка5_мг": "поправка подачи цилиндра 5, мг/ход (`22061B`)",
        "форсунка6_мг": "поправка подачи цилиндра 6, мг/ход (`22061B`)",
        "рампа_задано_МПа": "давление в топливной рампе заданное, МПа (`2203DC`)",
        "рампа_факт_МПа": "давление в топливной рампе фактическое, МПа (`0123`)",
        "перегревы_АКПП": "счётчик перегревов масла АКПП, раз (`221E65`)",
        "перегревы_масла": "счётчик перегревов моторного масла, раз (`221E66`)",
        "перегревы_ОЖ": "счётчик перегревов охлаждающей жидкости, раз (`221E71`)",
        "режим_высоты": "пневмоподвеска: 1 стандартный, 2 внедорожный, 4 посадочный, 60 скоростной (Speed Lowering, от ~105 км/ч), 13 транспортный (`223B3C`)",
        "высота_перед": "высота кузова спереди, сырое значение датчика (`223B71`); не мм",
        "высота_зад": "высота кузова сзади, сырое значение датчика (`223B72`); не мм",
        "опора_ПП_ед": "давление в пневмоопоре перед. правой, условные единицы блока — сырое число (`223B03`); в бары не переводится",
        "опора_ЛП_ед": "давление в пневмоопоре перед. левой, условные единицы блока — сырое число (`223B04`); в бары не переводится",
        "опора_ПЗ_ед": "давление в пневмоопоре зад. правой, условные единицы блока — сырое число (`223B05`); в бары не переводится",
        "опора_ЛЗ_ед": "давление в пневмоопоре зад. левой, условные единицы блока — сырое число (`223B06`); в бары не переводится",
        "шина1_бар": "давление в шине левой передней (блок TPMS 751), бар (`222076`)",
        "шина2_бар": "давление в шине правой передней, бар (`222077`)",
        "шина3_бар": "давление в шине левой задней, бар (`222079`)",
        "шина4_бар": "давление в шине правой задней, бар (`222078`)",
    ]

    /// Таблица столбцов: имя → описание.
    public static func columnsTable(_ header: [String]) -> String {
        var out = "| Столбец | Что это |\n|---|---|\n"
        for c in header { out += "| `\(c)` | \(columnNotes[c] ?? "—") |\n" }
        return out
    }

    /// Пороги — из тех же констант, что использует приложение.
    public static func thresholds() -> String {
        func n(_ v: Double) -> String {
            v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
        }
        let oil = FluidNorms.bands(.oil), cool = FluidNorms.bands(.coolant), atf = FluidNorms.bands(.transmission)
        let run = VoltageNorms.running, off = VoltageNorms.engineOff
        return """
        | Показатель | Норма | «Внимание» | «Проверить» / важно |
        |---|---|---|---|
        | Сажа, г | до \(n(SootNorms.typicalRegenG)) — регенерация не нужна (у этой машины запуск ≈ \(n(SootNorms.typicalRegenG)) г) | \(n(SootNorms.stillPossibleG)) — регенерация в движении ещё возможна, нужна поездка по трассе | \(n(SootNorms.yellowG)) — жёлтое на приборке; \(n(SootNorms.redG)) — красное, к дилеру; \(n(SootNorms.replaceG)) — регенерация невозможна, замена DPF |
        | Температура масла, °C (прогретый от \(n(oil.warmFrom))) | до \(n(oil.normalTo)) | \(n(oil.normalTo))–\(n(oil.attentionTo)) | выше \(n(oil.attentionTo)) — перегрев |
        | Температура ОЖ, °C (прогретый от \(n(cool.warmFrom)); главный экран и карточка «Охлаждение») | до \(n(cool.normalTo)) | \(n(cool.normalTo))–\(n(cool.attentionTo)) | выше \(n(cool.attentionTo)) — перегрев |
        | Температура АКПП, °C (прогретая от \(n(atf.warmFrom))) | до \(n(atf.normalTo)) | \(n(atf.normalTo))–\(n(atf.attentionTo)) | выше \(n(atf.attentionTo)) — перегрев |
        | Перепад на DPF на прогретых холостых, кПа, за вычетом нуля датчика (Snap-on 2025: чистый фильтр 2–10 мбар; Jaguar F-Pace 3.0D того же семейства — 0 после регенерации, ≈10 мбар перед ней; JLR: нуль датчика до 5,5 кПа, напряжение при включённом зажигании ниже 0,8 В) | до \(n(DPFPressureNorms.normalMaxKPa)) | \(n(DPFPressureNorms.normalMaxKPa))–\(n(DPFPressureNorms.elevatedMaxKPa)) (фильтр набирает сажу, перед регенерацией нормально) | выше \(n(DPFPressureNorms.elevatedMaxKPa)) — высокий |
        | Бортсеть, двигатель работает, В | \(n(run.attentionBelow))–\(n(run.attentionAbove)) | ниже \(n(run.attentionBelow)) или выше \(n(run.attentionAbove)) | ниже \(n(run.criticalBelow)) или выше \(n(run.criticalAbove)) (регулятор генератора) |
        | Бортсеть, двигатель заглушен, В | \(n(off.attentionBelow))–\(n(off.attentionAbove)) | ниже \(n(off.attentionBelow)) | ниже \(n(off.criticalBelow)) — аккумулятор разряжен |
        | Уровень масла | только верный замер (стоянка на холостых ≥ \(Int(OilLevelReading.settleSeconds / 60)) мин, обороты ≤ \(Int(OilLevelReading.idleMaxRPM)), двигатель работает ≥ \(Int(OilLevelReading.minEngineRunSeconds)) с); оценивается только прогретый замер (масло от \(Int(OilLevelRule.minOilC)) °C), в мм; своя норма — медиана прогретых замеров последних \(OilLevelRule.lastTrips) поездок (одна на поездку — медиана её прогретых), нужно не меньше \(OilLevelRule.minTrips) | уровень отличается от своей нормы на \(OilLevelRule.driftMM) мм и больше (≈ 0,5 л; ниже — расход/течь, выше — возможно топливо в масле); холоднее \(Int(OilLevelRule.minOilC)) °C или нормы ещё нет — не оценивается | до ТО ≤ 0 км; «внимание» — меньше \(HealthRules.serviceWatchKm) км. Со своим интервалом замены масла — до замены по нему: свой интервал − пройдено с ТО. Пройдено с ТО = интервал машины − «до ТО»; интервал — по рынку машины в Настройках (Россия \(OilService.Market.russia.intervalKm) км, по умолчанию; Европа, Великобритания, США \(OilService.Market.west.intervalKm) км), а если «до ТО» показывал больше — следующий по документации (\(OilService.documentedIntervalsKm.map(String.init).joined(separator: " → "))); пробег ТО, указанный владельцем вручную, важнее расчёта. Машина сократила интервал от \(OilService.shortenedShowKm) км (счётчик «до ТО» убыл больше, чем пройдено по одометру с первого чтения или со сброса) — показывается отдельно, возможно, топливо в масле |
        | Турбина и EGR: \\|задано − факт\\|, % | пока нет двух чтений подряд больше \(n(HealthRules.trackingWatch)) | больше \(n(HealthRules.trackingWatch)) два чтения подряд | больше \(n(HealthRules.trackingAlert)) два чтения подряд |
        | Заслонка второй турбины (только двухтурбинные, `2203F0` → `2203F1`) | в оценку не входит (с 06.12.2026): DID по руководству JLR, на машине не проверены, масштаб — предположение; показывается для сведения | — | — |
        | Байпас охладителя EGR | в оценку не входит (с 23.11.2026): температура газов EGR зависит от нагрузки сильнее, чем от байпаса; сравнение медиан «открыт / закрыт» давало ложное «внимание». Команда `2203C5` и температура `016B` пишутся для сведения | — | — |
        | Форсунки, мг/ход | все поправки до ±\(n(HealthRules.injectorWatchMg)) | больше ±\(n(HealthRules.injectorWatchMg)) | больше ±\(n(HealthRules.injectorAlertMg)) (предварительно) |
        | Коробка (карточка «Состояния») | перегревов 0 | счётчик перегревов больше 0; АКПП от \(n(HealthRules.gearboxWatchC)) °C | АКПП от \(n(HealthRules.gearboxAlertC)) °C |
        | Подвеска: разница левой и правой опоры одной оси, % (средняя по стоянкам) | до \(n(HealthRules.suspensionWatchPct)) | \(n(HealthRules.suspensionWatchPct))–\(n(HealthRules.suspensionAlertPct)) или посадка заметно отличается от обычной | больше \(n(HealthRules.suspensionAlertPct)) |
        | Шины (если есть TPMS), бар | от \(n(HealthRules.tyreWatchBar)), разница не больше \(n(HealthRules.tyreSpreadBar)) | ниже \(n(HealthRules.tyreWatchBar)) или разница больше \(n(HealthRules.tyreSpreadBar)) | ниже \(n(HealthRules.tyreAlertBar)) |
        """
    }

    /// Шапка с версиями — подставляется при отправке файла.
    public static func versionBlock(appVersion: String, generated: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return "**Версия:** приложение \(appVersion) · формат журнала v\(LogFormat.version) · инструкция собрана \(f.string(from: generated)). " +
            "Если в `summary.txt` архива указан другой формат журнала — поля могли называться иначе."
    }

    /// Шаблон из ресурсов пакета.
    public static func template() -> String? {
        guard let url = Bundle.module.url(forResource: "README_FOR_AI", withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Готовая инструкция: шаблон + части из кода.
    public static func render(appVersion: String, generated: Date = Date()) -> String? {
        guard let t = template() else { return nil }
        return t
            .replacingOccurrences(of: "{{VERSION_BLOCK}}", with: versionBlock(appVersion: appVersion, generated: generated))
            .replacingOccurrences(of: "{{POLL_COLUMNS}}", with: columnsTable(LogCSV.pollHeader))
            .replacingOccurrences(of: "{{STATE_COLUMNS}}", with: columnsTable(LogCSV.healthHeader))
            .replacingOccurrences(of: "{{THRESHOLDS}}", with: thresholds())
            .replacingOccurrences(of: "{{OIL_MIN_RUN_S}}", with: String(Int(OilLevelReading.minEngineRunSeconds)))
            .replacingOccurrences(of: "{{TRIP_BRISK_KMH}}", with: String(Int(TripCompare.briskAvgKmh)))
            .replacingOccurrences(of: "{{TRIP_HOT_EXHAUST_C}}", with: String(Int(TripCompare.hotExhaustC)))
            .replacingOccurrences(of: "{{TRIP_MIN_TRIPS_RATES}}", with: String(TripCompare.minTripsForRates))
            .replacingOccurrences(of: "{{TRIP_MIN_BEFORE_ACTIVE}}", with: String(Int(TripCompare.minAccumMinutesBeforeActive)))
            .replacingOccurrences(of: "{{TRIP_MIN_GROUP_KM}}", with: String(Int(TripCompare.minGroupKm)))
    }
}
