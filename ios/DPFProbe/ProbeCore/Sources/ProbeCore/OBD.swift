import Foundation

public enum OBD {
    /// Шестнадцатеричная строка (пробелы допускаются) → байты. `nil`, если строка не шестнадцатеричная.
    public static func hexBytes(_ s: String) -> [UInt8]? {
        let h = s.uppercased().filter { !$0.isWhitespace }
        guard !h.isEmpty, h.count % 2 == 0, h.allSatisfy(\.isHexDigit) else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(h.count / 2)
        var i = h.startIndex
        while i < h.endIndex {
            let j = h.index(i, offsetBy: 2)
            guard let b = UInt8(h[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }

    /// Байты запроса из команды. Для Mode 01 отбрасывает необязательную последнюю цифру
    /// «сколько ответов ждать» (`010C1` → `01 0C`).
    public static func requestBytes(_ command: String) -> [UInt8]? {
        var c = ELMParser.normalize(command)
        if c.count % 2 == 1 { c.removeLast() }
        return hexBytes(c)
    }

    /// Строки ответа → полезная нагрузка. Многокадровый ответ ELM (`014` / `0: 62 ...` / `1: ...`)
    /// склеивается в один массив; иначе каждая шестнадцатеричная строка — отдельный ответ.
    public static func payloads(_ lines: [String]) -> [[UInt8]] {
        if lines.contains(where: isFrameLine) {
            return assembleMultiFrame(lines).map { [$0] } ?? []
        }
        return lines.compactMap { hexBytes($0) }
    }

    /// Строгая сборка многокадрового ответа ELM (формат с ATH0: «LLL», «0:…», «1:…», …).
    /// Любое нарушение — ответ отбрасывается (nil), а не склеивается как есть:
    /// ровно одна строка длины и она идёт первой; индексы кадров 0,1,2,…,F,0,… без пропусков и повторов;
    /// первый кадр — 6 байт данных, остальные — 7; после отрезания заполнителя длина совпадает с заявленной.
    static func assembleMultiFrame(_ lines: [String]) -> [UInt8]? {
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = trimmed.first, isLengthLine(first),
              trimmed.filter({ isLengthLine($0) }).count == 1,
              let total = Int(first, radix: 16), total > 0
        else { return nil }

        var bytes: [UInt8] = []
        var expected = 0
        for line in trimmed.dropFirst() {
            guard isFrameLine(line) else { return nil }          // посторонняя строка внутри ответа
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let index = Int(parts[0].trimmingCharacters(in: .whitespaces), radix: 16),
                  index == expected % 16,
                  let data = hexBytes(String(parts[1]))
            else { return nil }
            guard data.count == (expected == 0 ? 6 : 7) else { return nil }
            bytes += data
            expected += 1
        }
        // Заполнитель — только в последнем кадре: меньше 7 лишних байт, и длины не может не хватать.
        guard expected > 0, total <= bytes.count, bytes.count - total < 7 else { return nil }
        return Array(bytes.prefix(total))
    }

    /// Строка длины многокадрового ответа: ровно 3 шестнадцатеричные цифры.
    private static func isLengthLine(_ line: String) -> Bool {
        let s = line.trimmingCharacters(in: .whitespaces)
        return s.count == 3 && s.allSatisfy(\.isHexDigit)
    }

    /// Данные положительного ответа на запрос: для `01 0C` ищет `41 0C …`, для `22 XX XX` — `62 XX XX …`.
    /// Возвращает байты после этого префикса из первого подходящего ответа.
    public static func positiveData(lines: [String], request: [UInt8]) -> [UInt8]? {
        guard let service = request.first else { return nil }
        let prefix = [service &+ 0x40] + request.dropFirst()
        for p in payloads(lines) where p.count >= prefix.count && Array(p.prefix(prefix.count)) == prefix {
            return Array(p.dropFirst(prefix.count))
        }
        return nil
    }

    /// Код отрицательного ответа ЭБУ `7F <service> <NRC>`, если он есть.
    public static func negativeCode(lines: [String], service: UInt8) -> UInt8? {
        for p in payloads(lines) where p.count >= 3 && p[0] == 0x7F && p[1] == service {
            return p[2]
        }
        return nil
    }

    /// Обороты двигателя из данных ответа на `010C`: (A·256 + B) / 4.
    public static func rpm(_ data: [UInt8]) -> Double? {
        guard data.count >= 2 else { return nil }
        return (Double(data[0]) * 256 + Double(data[1])) / 4
    }

    private static func isFrameLine(_ line: String) -> Bool {
        let parts = line.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return false }
        let idx = parts[0].trimmingCharacters(in: .whitespaces)
        return idx.count == 1 && idx.allSatisfy(\.isHexDigit)
    }
}
