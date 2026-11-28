import Foundation

/// Расшифровка VIN без интернета — как в шапке отчёта E-Diag/ThinkCar: марка, модель, модельный год, двигатель,
/// коробка, кузов, завод, страна, серийный номер. ISO 3779 (WMI, 10-й знак — год) и таблицы Land Rover
/// (Wikibooks «Land Rover VIN Codes», сверено 20.11.2026; двигатель этой машины — `K`, 3.0 V6 дизель, совпадает):
/// Range Rover Sport (`SALW`, L494) и Range Rover (`SALG`, L405) 2013–2016 — двигатель в 7-м знаке, коробка в 8-м;
/// 2017 — наоборот: двигатель в 8-м, коробка в 7-м. С 2018 у JLR другая схема — двигатель не расшифровываем.
/// Чего не знаем — не придумываем (`nil`).
public struct VINInfo: Equatable, Sendable {
    public let vin: String
    public let make: String?
    public let model: String?
    /// Кузов/поколение JLR, выведенные из модели и года (например, `L494`).
    public let platform: String?
    public let modelYear: Int?
    public let countryRU: String?
    public let countryEN: String?
    public var engineRU: String? = nil
    public var engineEN: String? = nil
    public var transmissionRU: String? = nil
    public var transmissionEN: String? = nil
    public var bodyRU: String? = nil
    public var bodyEN: String? = nil
    public var plantRU: String? = nil
    public var plantEN: String? = nil
    /// Последние 6 знаков — серийный номер машины.
    public var serial: String { String(vin.suffix(6)) }

    public var modelLine: String? {
        guard let model else { return nil }
        return platform.map { "\(model) (\($0))" } ?? model
    }
}

public enum VINDecoder {
    /// Годы 10-го знака по ISO 3779; буквы повторяются через 30 лет — берём последний цикл не позже следующего года.
    private static let yearCodes: [Character: Int] = [
        "A": 2010, "B": 2011, "C": 2012, "D": 2013, "E": 2014, "F": 2015, "G": 2016, "H": 2017, "J": 2018,
        "K": 2019, "L": 2020, "M": 2021, "N": 2022, "P": 2023, "R": 2024, "S": 2025, "T": 2026, "V": 2027,
        "W": 2028, "X": 2029, "Y": 2030, "1": 2031, "2": 2032, "3": 2033, "4": 2034, "5": 2035, "6": 2036,
        "7": 2037, "8": 2038, "9": 2039,
    ]

    public static func decode(_ raw: String?, now: Date = Date()) -> VINInfo? {
        guard let v = raw?.uppercased(), v.count == 17, ModuleIdentification.looksLikeVIN(v) else { return nil }
        let chars = Array(v)
        let wmi = String(chars[0..<3])

        var make: String?
        switch wmi {
        case "SAL": make = "Land Rover"
        case "SAJ": make = "Jaguar"
        default: make = nil
        }

        var year: Int?
        if let y = yearCodes[chars[9]] {
            let maxYear = Calendar(identifier: .gregorian).component(.year, from: now) + 1
            year = y > maxYear ? y - 30 : y
        }

        var model: String?
        var platform: String?
        if wmi == "SAL" {
            switch chars[3] {
            case "W":
                model = "Range Rover Sport"
                if let y = year, (2014...2022).contains(y) { platform = "L494" }
            case "G":
                model = "Range Rover"
                if let y = year, (2013...2021).contains(y) { platform = "L405" }
            default:
                break
            }
        }

        // Страна по первому знаку (ISO 3779): S — Великобритания.
        let country: (String, String)? = switch chars[0] {
        case "S": ("Великобритания", "United Kingdom")
        case "W": ("Германия", "Germany")
        case "V": ("Европа", "Europe")
        default: nil
        }

        var info = VINInfo(vin: v, make: make, model: model, platform: platform, modelYear: year,
                           countryRU: country?.0, countryEN: country?.1)
        if wmi == "SAL", model != nil, let y = year, (2013...2017).contains(y) {
            let engineChar = y == 2017 ? chars[7] : chars[6]
            let gearChar = y == 2017 ? chars[6] : chars[7]
            if let e = engines[engineChar] { info.engineRU = e.0; info.engineEN = e.1 }
            if gearChar == "F" {
                info.transmissionRU = "автомат ZF 8HP, 8 ступеней"
                info.transmissionEN = "ZF 8HP 8-speed automatic"
            }
        }
        if wmi == "SAL" {
            switch chars[5] {
            case "2": info.bodyRU = "5-дверный универсал"; info.bodyEN = "5-door wagon"
            case "3", "5": info.bodyRU = "5-дверный универсал, длинная база"; info.bodyEN = "5-door wagon, long wheelbase"
            default: break
            }
            switch chars[10] {
            case "A": info.plantRU = "Солихалл, Великобритания"; info.plantEN = "Solihull, UK"
            case "H": info.plantRU = "Хейлвуд, Великобритания"; info.plantEN = "Halewood, UK"
            case "2": info.plantRU = "Нитра, Словакия"; info.plantEN = "Nitra, Slovakia"
            default: break
            }
        }
        return info
    }

    /// Двигатели Range Rover / Range Rover Sport 2013–2017 (знак двигателя, см. выше).
    private static let engines: [Character: (String, String)] = [
        "K": ("3.0 V6 турбодизель (TDV6/SDV6, 306DT)", "3.0 V6 turbo diesel (TDV6/SDV6, 306DT)"),
        "V": ("3.0 V6 бензин с компрессором (AJ126)", "3.0 V6 supercharged petrol (AJ126)"),
        "P": ("3.0 V6 бензин с компрессором (AJ126)", "3.0 V6 supercharged petrol (AJ126)"),
        "W": ("3.0 V6 бензин с компрессором, флекс (AJ126)", "3.0 V6 supercharged petrol, flex-fuel (AJ126)"),
        "E": ("5.0 V8 бензин с компрессором (AJ133)", "5.0 V8 supercharged petrol (AJ133)"),
        "T": ("5.0 V8 бензин с компрессором, флекс (AJ133)", "5.0 V8 supercharged petrol, flex-fuel (AJ133)"),
        "D": ("5.0 V8 бензин (AJ133)", "5.0 V8 petrol (AJ133)"),
    ]
}

/// Одна часть VIN с расшифровкой — для раскрывающегося списка «каждый знак».
public struct VINPart: Equatable, Sendable, Identifiable {
    public let positions: String   // «1–3», «8»
    public let chars: String       // «SAL», «K»
    public let labelRU: String
    public let labelEN: String
    public let valueRU: String?    // nil — только подпись (знак сам себе значение или не расшифровывается)
    public let valueEN: String?
    public var id: String { positions }
}

public extension VINInfo {
    /// VIN по знакам: что означает каждая позиция. Позиции, которые для этой модели/года не знаем, — без значения.
    var parts: [VINPart] {
        let c = Array(vin)
        func s(_ r: ClosedRange<Int>) -> String { String(c[(r.lowerBound - 1)...(r.upperBound - 1)]) }
        let is2017 = modelYear == 2017
        let knownLayout = make == "Land Rover" && model != nil && (2013...2017).contains(modelYear ?? 0)
        let makeRU = [make, countryRU].compactMap { $0 }.joined(separator: ", ")
        let makeEN = [make, countryEN].compactMap { $0 }.joined(separator: ", ")
        var out: [VINPart] = [
            VINPart(positions: "1–3", chars: s(1...3), labelRU: "Марка", labelEN: "Make",
                    valueRU: makeRU.isEmpty ? nil : makeRU, valueEN: makeEN.isEmpty ? nil : makeEN),
            VINPart(positions: "4", chars: s(4...4), labelRU: "Модель", labelEN: "Model",
                    valueRU: modelLine, valueEN: modelLine),
            VINPart(positions: "5", chars: s(5...5), labelRU: "Комплектация — не расшифровывается",
                    labelEN: "Trim — not decoded", valueRU: nil, valueEN: nil),
            VINPart(positions: "6", chars: s(6...6), labelRU: "Кузов", labelEN: "Body", valueRU: bodyRU ?? "код неизвестен", valueEN: bodyEN ?? "unknown code"),
        ]
        if knownLayout {
            let gear = VINPart(positions: is2017 ? "7" : "8", chars: s(is2017 ? 7...7 : 8...8), labelRU: "Коробка",
                               labelEN: "Transmission", valueRU: transmissionRU ?? "код неизвестен", valueEN: transmissionEN ?? "unknown code")
            let engine = VINPart(positions: is2017 ? "8" : "7", chars: s(is2017 ? 8...8 : 7...7), labelRU: "Двигатель",
                                 labelEN: "Engine", valueRU: engineRU ?? "код неизвестен", valueEN: engineEN ?? "unknown code")
            out += is2017 ? [gear, engine] : [engine, gear]
        } else {
            out += [VINPart(positions: "7–8", chars: s(7...8), labelRU: "Двигатель и коробка", labelEN: "Engine and transmission",
                            valueRU: engineRU, valueEN: engineEN)]
        }
        out += [
            VINPart(positions: "9", chars: s(9...9), labelRU: "Контрольный знак", labelEN: "Check digit",
                    valueRU: nil, valueEN: nil),
            VINPart(positions: "10", chars: s(10...10), labelRU: "Год", labelEN: "Model year",
                    valueRU: modelYear.map(String.init), valueEN: modelYear.map(String.init)),
            VINPart(positions: "11", chars: s(11...11), labelRU: "Завод", labelEN: "Plant", valueRU: plantRU ?? "код неизвестен", valueEN: plantEN ?? "unknown code"),
            VINPart(positions: "12–17", chars: s(12...17), labelRU: "Серийный номер", labelEN: "Serial number",
                    valueRU: nil, valueEN: nil),
        ]
        return out
    }
}
