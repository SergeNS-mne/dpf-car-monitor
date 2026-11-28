import ProbeCore
import UIKit

/// PDF отчёта диагностики для сервиса: лист A4, шапка с машиной и VIN, итог, блоки с ошибками
/// (номер детали, код, расшифровка, состояние), блоки без ошибок, показатели в момент проверки, заметка.
/// Собирается на телефоне, без интернета; файл — во временной папке, отправляется через «Поделиться».
enum ReportPDF {
    private static let page = CGRect(x: 0, y: 0, width: 595, height: 842)   // A4, pt
    private static let margin: CGFloat = 44

    static func make(_ r: DiagnosticReport, previous: DiagnosticReport?) -> URL? {
        let ru = AppLanguage.isRussian
        let df = DateFormatter()
        df.locale = Locale(identifier: ru ? "ru_RU" : "en_GB")
        df.dateFormat = "dd.MM.yyyy HH:mm"
        let fileDate = DateFormatter()
        fileDate.dateFormat = "yyyy-MM-dd_HHmm"
        let name = (ru ? "Диагностика_" : "Diagnostics_") + fileDate.string(from: r.date) + ".pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)

        let renderer = UIGraphicsPDFRenderer(bounds: page, format: {
            let f = UIGraphicsPDFRendererFormat()
            f.documentInfo = [kCGPDFContextTitle as String: name, kCGPDFContextCreator as String: "DPF Car Monitor"]
            return f
        }())
        let width = page.width - margin * 2
        var y: CGFloat = 0
        var pageNo = 0

        func font(_ size: CGFloat, _ w: UIFont.Weight = .regular) -> UIFont { .systemFont(ofSize: size, weight: w) }
        func mono(_ size: CGFloat, _ w: UIFont.Weight = .regular) -> UIFont { .monospacedSystemFont(ofSize: size, weight: w) }
        let ink = UIColor.black
        let grey = UIColor(white: 0.38, alpha: 1)
        let rule = UIColor(white: 0.82, alpha: 1)
        let red = UIColor(red: 0.70, green: 0.11, blue: 0.11, alpha: 1)
        let green = UIColor(red: 0.13, green: 0.50, blue: 0.22, alpha: 1)
        let orange = UIColor(red: 0.80, green: 0.42, blue: 0.0, alpha: 1)

        func newPage(_ ctx: UIGraphicsPDFRendererContext) {
            ctx.beginPage()
            pageNo += 1
            y = margin
            let foot = "DPF Car Monitor · " + (ru ? "стр. " : "page ") + "\(pageNo)"
            (foot as NSString).draw(at: CGPoint(x: margin, y: page.height - margin + 14),
                                    withAttributes: [.font: font(8), .foregroundColor: grey])
        }
        func ensure(_ h: CGFloat, _ ctx: UIGraphicsPDFRendererContext) {
            if y + h > page.height - margin { newPage(ctx) }
        }
        @discardableResult
        func text(_ s: String, _ f: UIFont, _ c: UIColor = ink, x: CGFloat = 0, w: CGFloat? = nil,
                  in ctx: UIGraphicsPDFRendererContext, advance: Bool = true) -> CGFloat {
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c]
            let box = CGSize(width: w ?? width - x, height: .greatestFiniteMagnitude)
            let h = ceil((s as NSString).boundingRect(with: box, options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height)
            ensure(h, ctx)
            (s as NSString).draw(with: CGRect(x: margin + x, y: y, width: box.width, height: h),
                                 options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
            if advance { y += h }
            return h
        }
        func hr(_ ctx: UIGraphicsPDFRendererContext, gap: CGFloat = 8) {
            ensure(gap * 2, ctx)
            y += gap
            let p = UIBezierPath()
            p.move(to: CGPoint(x: margin, y: y))
            p.addLine(to: CGPoint(x: page.width - margin, y: y))
            rule.setStroke()
            p.lineWidth = 0.5
            p.stroke()
            y += gap
        }
        func heading(_ s: String, _ ctx: UIGraphicsPDFRendererContext) {
            ensure(40, ctx)
            y += 10
            text(s, font(12, .semibold), in: ctx)
            y += 4
        }
        func status(_ d: DTC) -> String {
            guard d.status != nil else { return "" }
            return d.isActive ? (ru ? "активна" : "active") : (ru ? "сохранена" : "stored")
        }
        /// Исход удаления для колонки «После удаления»: текст и цвет (удалена — зелёный, вернулась — оранжевый,
        /// не удалена — красный).
        func outcomeCell(_ o: ClearOutcome, _ at: Date?) -> (String, UIColor) {
            switch o {
            case .erased: return ((ru ? "удалена " : "deleted ") + (at.map { df.string(from: $0) } ?? ""), green)
            case .failed: return (ru ? "не удалена" : "not deleted", red)
            case .reappeared: return (ru ? "появилась снова" : "appeared again", orange)
            }
        }
        func codeRow(_ d: DTC, _ ctx: UIGraphicsPDFRendererContext, outcome: ClearOutcome? = nil, at: Date? = nil) {
            // Полное название (стандартные коды SAE), под ним — тип неисправности; у заводских кодов JLR — только тип;
            // после удаления — пояснение исхода (вернулась / почему не удалена).
            let type = d.failureType.flatMap { FailureType.text($0, russian: ru) }
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            let why: String? = switch outcome {
            case .failed(let f)?: (ru ? "Не удалена: " : "Not deleted: ") + ClearFailureText.reason(f) + "."
            case .reappeared(let d)?: (ru ? "Удаляли " : "Deleted on ") + df.string(from: d) + (ru ? " — появилась снова." : " — appeared again.")
            default: nil
            }
            let meaning = [DTCDescriptions.text(d.code, russian: ru), type, why].compactMap { $0 }.joined(separator: "\n")
            let h = max(14, ceil((meaning as NSString).boundingRect(
                with: CGSize(width: width - 200, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin,
                attributes: [.font: font(9.5)], context: nil).height))
            ensure(h + 4, ctx)
            text(d.display, mono(10, .semibold), x: 8, w: 100, in: ctx, advance: false)
            text(meaning, font(9.5), x: 110, w: width - 200, in: ctx, advance: false)
            text(status(d), font(9), d.isActive ? red : grey, x: width - 80, w: 80, in: ctx, advance: false)
            if let outcome {
                let (t, c) = outcomeCell(outcome, at)
                let yy = y
                y += 12
                text(t, font(9, .semibold), c, x: width - 80, w: 80, in: ctx, advance: false)
                y = yy
            }
            y += max(h, outcome == nil ? 0 : 26) + 4
        }

        do {
            try renderer.writePDF(to: url) { ctx in
                newPage(ctx)
                // Шапка
                text(ru ? "Диагностический отчёт" : "Diagnostic report", font(20, .bold), in: ctx)
                y += 2
                text(df.string(from: r.date) + (r.interrupted ? (ru ? " · проверка остановлена до конца" : " · check stopped early") : ""),
                     font(10), grey, in: ctx)
                hr(ctx)
                // Машина — как в отчёте ThinkCar/E-Diag: марка, модель, год, VIN.
                let info = VINDecoder.decode(r.vin)
                let car: [(String, String?, Bool)] = [
                    (ru ? "Марка" : "Make", info?.make, false),
                    (ru ? "Модель" : "Model", info?.modelLine, false),
                    (ru ? "Модельный год" : "Model year", info?.modelYear.map(String.init), false),
                    (ru ? "Двигатель" : "Engine", ru ? info?.engineRU : info?.engineEN, false),
                    (ru ? "Коробка" : "Transmission", ru ? info?.transmissionRU : info?.transmissionEN, false),
                    (ru ? "Кузов" : "Body", ru ? info?.bodyRU : info?.bodyEN, false),
                    (ru ? "Завод" : "Plant", (ru ? info?.plantRU : info?.plantEN) ?? (ru ? info?.countryRU : info?.countryEN), false),
                    ("VIN", r.vin ?? (ru ? "не прочитан" : "not read"), true),
                ].filter { $0.1 != nil }
                for (k, v, isMono) in car {
                    ensure(16, ctx)
                    text(k, font(10), grey, w: 130, in: ctx, advance: false)
                    text(v ?? "", isMono ? mono(11, .semibold) : font(11, .semibold), x: 130, w: width - 130, in: ctx)
                    y += 2
                }
                hr(ctx)

                // Итог
                let n = r.codeCount
                text(n == 0 ? (ru ? "Ошибок нет" : "No codes")
                            : (ru ? "Ошибок: \(n) в блоках: \(r.modulesWithCodes.count)" : "Codes: \(n) in \(r.modulesWithCodes.count) units"),
                     font(15, .semibold), n == 0 ? ink : red, in: ctx)
                var sub = ru ? "Ответили блоков: \(r.answeredModules.count) из \(ModuleCatalog.all.count) проверенных адресов"
                             : "Units responded: \(r.answeredModules.count) of \(ModuleCatalog.all.count) addresses checked"
                if let c = r.changes(since: previous) {
                    sub += ru ? " · с прошлой проверки: новых \(c.new), ушло \(c.gone)" : " · since previous: \(c.new) new, \(c.gone) gone"
                }
                text(sub, font(9.5), grey, in: ctx)
                // Удаление — итогом сверху, чтобы сервис сразу видел, что ошибки уже удаляли и что из этого вышло.
                if r.reappearedCount > 0 {
                    y += 4
                    text(ru ? "Появились снова после удаления: \(r.reappearedCount)." : "Appeared again after deleting: \(r.reappearedCount).",
                         font(10, .medium), orange, in: ctx)
                }
                if r.clearAttempted {
                    y += 4
                    var parts = [ru ? "Было: \(r.codeCount)" : "Found: \(r.codeCount)",
                                 ru ? "удалено: \(r.erasedCount)" : "deleted: \(r.erasedCount)"]
                    if r.failedCount > 0 { parts.append(ru ? "не удалены: \(r.failedCount)" : "not deleted: \(r.failedCount)") }
                    let bad = r.failedCount > 0
                    text(parts.joined(separator: " · ") + (ru ? ". Коды до удаления — ниже, у каждого — что с ним стало."
                                                              : ". Codes before deleting are listed below with the outcome of each."),
                         font(10, .medium), bad ? orange : green, in: ctx)
                }

                // Блоки с ошибками
                for m in r.modulesWithCodes {
                    heading(m.info.name(russian: ru) + "  ·  " + m.info.requestHex, ctx)
                    // Паспорт блока с подписями: номер детали, программа, система.
                    let ident = [(ru ? "Номер детали: " : "Part number: ", m.partNumber),
                                 (ru ? "Программа: " : "Software: ", m.software),
                                 (ru ? "Система: " : "System: ", m.systemName)]
                        .compactMap { k, v in v.map { k + $0 } }.joined(separator: "  ·  ")
                    if !ident.isEmpty { text(ident, mono(9), grey, in: ctx); y += 3 }
                    if m.singleClearUnsupported == true {
                        text(ru ? "Блок удаляет только все ошибки сразу (по одной — отказывает)." : "The unit deletes only all codes at once (refuses single codes).",
                             font(9), orange, in: ctx)
                        y += 2
                    }
                    for d in m.dtcs { codeRow(d, ctx, outcome: m.clearOutcome(d), at: m.clearedAt) }
                }
                if !r.extraOBD.isEmpty {
                    heading(ru ? "Стандарт OBD (двигатель и коробка)" : "OBD standard (engine and transmission)", ctx)
                    for d in r.extraOBD { codeRow(d, ctx) }
                }

                // Без ошибок
                if !r.cleanModules.isEmpty {
                    heading((ru ? "Без ошибок" : "No codes") + " (\(r.cleanModules.count))", ctx)
                    let list = r.cleanModules.map { m in
                        m.info.name(russian: ru)   // номера деталей — только у блоков с ошибками (решение владельца 20.11)
                    }.joined(separator: "\n")
                    text(list, font(9), grey, x: 8, in: ctx)
                }

                // Сажевый фильтр
                let s = r.snapshot
                let rows: [(String, String?)] = [
                    (ru ? "Сажа" : "Soot", s.sootGrams.map { String(format: "%.1f г", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "Заполнение" : "Filter load", s.fillPercent.map { String(format: "%.0f %%", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "Регенерация" : "Regeneration", s.regen),
                    (ru ? "Температура выхлопа" : "Exhaust temperature", s.exhaustMaxC.map { String(format: "%.0f °C", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "Перепад на фильтре" : "Filter differential pressure", s.deltaKPa.map { String(format: "%.1f кПа", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "Масло" : "Oil", s.oilC.map { String(format: "%.0f °C", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "Охлаждающая жидкость" : "Coolant", s.coolantC.map { String(format: "%.0f °C", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "АКПП" : "Transmission", s.atfC.map { String(format: "%.0f °C", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "Напряжение бортсети" : "Battery voltage", s.boardVolts.map { String(format: "%.1f В", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                    (ru ? "Обороты" : "Engine speed", s.rpm.map { String(format: "%.0f", locale: Locale(identifier: ru ? "ru_RU" : "en_GB"), $0) }),
                ].filter { $0.1 != nil }
                if !rows.isEmpty {
                    heading(ru ? "Показатели в момент проверки" : "Readings at the time of the check", ctx)
                    for (k, v) in rows {
                        ensure(14, ctx)
                        text(k, font(9.5), grey, x: 8, w: 200, in: ctx, advance: false)
                        text(v ?? "", font(9.5), x: 220, w: width - 220, in: ctx)
                    }
                }
                if !r.note.isEmpty {
                    heading(ru ? "Заметка" : "Note", ctx)
                    text(r.note, font(10), in: ctx)
                }
                y += 14
                text(ru ? "Состояние ошибки: «активна» — неисправность есть сейчас; «сохранена» — была и записана в память блока, сейчас не проявляется."
                        : "Code status: “active” — the fault is present now; “stored” — it occurred and is saved in the unit’s memory, but is not present now.",
                     font(8), grey, in: ctx)
                y += 4
                text(ru ? "Удаление: «удалена» — при повторном чтении кода нет; «не удалена» — блок отказал, не ответил или сразу снова видит неисправность (она есть сейчас, нужен сервис); «появилась снова» — код удаляли раньше, а эта проверка нашла его опять."
                        : "Deleting: “deleted” — the code is gone on a fresh read; “not deleted” — the unit refused, did not answer or still sees the fault right away (it is present now, see a workshop); “appeared again” — the code was deleted before and this check found it again.",
                     font(8), grey, in: ctx)
                y += 4
                text(ru ? "Коды прочитаны напрямую из блоков управления через OBD-адаптер. Расшифрован тип неисправности (вторая часть кода); заводское значение первой части уточняйте по документации производителя."
                        : "Codes were read directly from the control units via an OBD adapter. The failure type (second part of the code) is decoded; check the manufacturer documentation for the first part.",
                     font(8), grey, in: ctx)
            }
            return url
        } catch {
            return nil
        }
    }
}
