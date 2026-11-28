import Foundation

/// Блоки управления Land Rover / Jaguar: адрес запроса (ответ — адрес + 8) и понятное название.
/// Адреса — из перехвата Car Scanner (профиль Land Rover, 20.11.2026), названия сверены с отчётом ThinkCar этой машины
/// и открытыми таблицами JLR/Ford (`reports/CARSCANNER_DTC_REQUESTS.md`). Это список «какие бывают», а не состав
/// этой машины: на L494 отвечает около 26 блоков, остальные молчат. Перебора нет — только эти адреса.
public struct ModuleInfo: Equatable, Hashable, Codable, Identifiable, Sendable {
    public let request: UInt16
    public let acronym: String
    public let nameRU: String
    public let nameEN: String

    public var id: UInt16 { request }
    public var response: UInt16 { request + 8 }
    public var requestHex: String { String(format: "%03X", request) }
    public var responseHex: String { String(format: "%03X", response) }

    public func name(russian: Bool) -> String {
        let base = russian ? nameRU : nameEN
        return acronym.isEmpty ? base : "\(base) (\(acronym))"
    }
}

public enum ModuleCatalog {
    private static func m(_ r: UInt16, _ a: String, _ ru: String, _ en: String) -> ModuleInfo {
        ModuleInfo(request: r, acronym: a, nameRU: ru, nameEN: en)
    }

    /// Порядок — как у Car Scanner: сначала двигатель и основные блоки.
    public static let all: [ModuleInfo] = [
        m(0x7E0, "PCM", "Двигатель", "Engine"),
        m(0x7E1, "TCM", "Коробка передач", "Transmission"),
        m(0x760, "ABS", "ABS и стабилизация", "ABS and stability"),
        m(0x7E6, "", "ABS, второй адрес", "ABS, second address"),
        m(0x795, "", "Задний дифференциал", "Rear differential"),
        m(0x761, "", "Раздаточная коробка", "Transfer case"),
        m(0x792, "ATCM", "Terrain Response", "Terrain Response"),
        m(0x7D3, "", "Кузов", "Body"),
        m(0x737, "RCM", "Подушки безопасности", "Airbags"),
        m(0x720, "IPC", "Приборная панель", "Instrument cluster"),
        m(0x726, "BCM/GWM", "Блок кузова и шлюз", "Body control and gateway"),
        m(0x797, "SASM", "Датчик угла руля", "Steering angle sensor"),
        m(0x732, "GSM", "Селектор передач", "Gear selector"),
        m(0x703, "AWD", "Полный привод", "All-wheel drive"),
        m(0x433, "AWDB", "Полный привод B", "All-wheel drive B"),
        m(0x751, "TPMS", "Давление в шинах", "Tyre pressure"),
        m(0x706, "IPMA", "Камера и обработка изображения", "Image processing"),
        m(0x710, "CHCM", "Шасси", "Chassis control"),
        m(0x730, "PSCM", "Электроусилитель руля", "Power steering"),
        m(0x731, "RFA", "Ключ и доступ без ключа", "Remote function actuator"),
        m(0x733, "HVAC", "Климат", "Climate control"),
        m(0x734, "HCM", "Фары", "Headlamps"),
        m(0x736, "PAM", "Парковка", "Parking aid"),
        m(0x740, "DDM", "Дверь водителя", "Driver door"),
        m(0x741, "PDM", "Дверь пассажира", "Passenger door"),
        m(0x742, "DRDM", "Задняя дверь водителя", "Driver rear door"),
        m(0x743, "PRDM", "Задняя дверь пассажира", "Passenger rear door"),
        m(0x744, "DSM", "Сиденье водителя", "Driver seat"),
        m(0x746, "", "Задний инвертор (электро)", "Rear inverter (EV)"),
        m(0x747, "", "Передний инвертор (электро)", "Front inverter (EV)"),
        m(0x752, "", "Датчик пассажира", "Occupant monitoring"),
        m(0x753, "", "Преобразователь DC/DC", "DC/DC converter"),
        m(0x754, "TCU", "Телематика", "Telematics"),
        m(0x764, "", "Адаптивный круиз", "Adaptive cruise"),
        m(0x775, "", "Дверь багажника", "Tailgate"),
        m(0x785, "", "Задний климат", "Rear climate"),
        m(0x7A2, "", "Интерактивный дисплей", "Interactive display"),
        m(0x7A3, "", "Сиденье пассажира", "Passenger seat"),
        m(0x7A4, "AAM", "Усилитель звука", "Audio amplifier"),
        m(0x7B1, "IPMB", "Задняя камера", "Rear camera"),
        m(0x7B2, "HUD", "Проекционный дисплей", "Head-up display"),
        m(0x7B3, "IMC", "Мультимедиа", "Infotainment"),
        m(0x7C3, "", "Фары, блок B", "Headlamps B"),
        m(0x7C4, "", "Слепые зоны, слева", "Blind spot, left"),
        m(0x7C6, "", "Слепые зоны, справа", "Blind spot, right"),
        m(0x7E2, "", "Усилитель тормозов", "Brake booster"),
        m(0x7E4, "BECM", "Высоковольтная батарея (электро)", "High-voltage battery (EV)"),
        m(0x7E5, "", "Зарядное устройство (электро)", "Charger (EV)"),
        m(0x407, "WDCMB", "WDCMB", "WDCMB"),
        m(0x4B3, "IGM", "IGM", "IGM"),
        m(0x716, "GWM", "Шлюз диагностики", "Diagnostic gateway"),
        m(0x7E3, "", "Климат, второй адрес", "Climate, second address"),
        m(0x7E7, "SGCM", "SGCM (EPICC)", "SGCM (EPICC)"),
        m(0x727, "ACM", "Аудио", "Audio"),
        m(0x7D0, "APIM", "Мультимедиа APIM", "Infotainment APIM"),
        m(0x7D6, "DABM", "Цифровое радио", "Digital radio"),
        m(0x7A5, "FCDIM", "FCDIM", "FCDIM"),
        m(0x7A7, "FCIM", "Панель управления", "Front controls"),
        m(0x7A0, "FCIMB", "Панель управления B", "Front controls B"),
        m(0x784, "FEM", "Передний модуль кузова", "Front electronic module"),
        m(0x771, "REM", "Задний модуль кузова", "Rear electronic module"),
        m(0x772, "SPRM", "SPRM", "SPRM"),
        m(0x782, "SRM", "SRM", "SRM"),
        m(0x781, "TEL", "Телефон", "Telephone"),
        m(0x707, "TVM", "Телевизор", "TV module"),
    ]

    public static func module(request: UInt16) -> ModuleInfo? { all.first { $0.request == request } }
}
