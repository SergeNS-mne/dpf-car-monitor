import ActivityKit
import Foundation

/// Данные Live Activity. Общий файл для приложения и расширения виджета.
struct ProbeActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var ok: Bool
        var linkText: String
        /// 0 — нет, 1 — пассивная, 2 — активная, -1 — неизвестно.
        var regenCode: Int
        var regenText: String
        /// «12.3 г» или «—», пока формула граммов не установлена.
        var sootText: String
        /// «38 %» — заполненность до регенерации.
        var percentText: String
        /// Время последнего успешного ответа: по нему видно, «живой» ли опрос.
        var updatedAt: Date
        var samples: Int
        var gaps: Int

        // Дополнительные показатели (необязательные: старая плашка после обновления приложения читается без ошибок).
        /// Когда началась текущая регенерация (пассивная или активная) — таймер «идёт 6:12» тикает сам.
        var regenStart: Date?
        /// Максимальная температура выхлопа, °C.
        var egtC: Double?
        /// Перепад давления на фильтре сейчас, кПа.
        var deltaKPa: Double?
        /// Перепад на холостом ходу (медиана) и оценка: normal / elevated / high / fault.
        var idleDeltaKPa: Double?
        var idleLevel: String?
        /// Средний пробег между регенерациями, км.
        var avgDistanceKm: Double?
        /// «↗ +0,4 за 30 мин» или при активной регенерации «↘ −3,1 с начала».
        var sootTrendText: String?
        /// Масло двигателя, ОЖ, масло АКПП, °C, и их диапазон: cold / normal / attention / overheat.
        var oilC: Double?
        var coolantC: Double?
        var atfC: Double?
        var oilLevel: String?
        var coolantLevel: String?
        var atfLevel: String?

        // Для двуязычия (с 19.11.2026). Плашку рисует отдельный процесс (расширение виджета) — он берёт язык
        // и числа отсюда, чтобы плашка всегда была на языке приложения и сама подставляла единицы.
        /// Язык приложения: "ru" или "en".
        var lang: String?
        /// Демо-режим (раньше узнавался по тексту linkText == "Демо").
        var demo: Bool?
        /// Масса сажи, г, и заполнение до регенерации, %.
        var sootG: Double?
        var percent: Double?
        /// Пробег с последней регенерации по счётчику ЭБУ `0434`, км (с 21.11.2026).
        var kmSinceRegen: Double?
        /// Напряжение бортсети (`ATRV`), В, и оценка `VoltageNorms.Level` (с 26.11.2026 — ячейка «Сеть» на шторке).
        var boardVolts: Double?
        var boardLevel: String?
    }

    var title: String
}
