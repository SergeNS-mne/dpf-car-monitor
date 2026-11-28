import Foundation
import os
import ProbeCore
import SwiftUI
import UIKit

/// Журнал событий в формате JSONL: одна строка — одно событие.
/// Новый файл на каждый запуск приложения и на каждую поездку (`rotate` при подключении к машине после стоянки):
/// по разрывам между файлами видно, когда iOS выгружала приложение.
/// Закрытые файлы сжимаются (`.jsonl.gz`, первой строкой — сводка поездки), см. `ProbeCore/LogTools.swift`.
@MainActor
final class EventLog {
    private(set) var fileURL: URL
    private var handle: FileHandle?
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()
    private let short: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Короткая строка для экрана приложения.
    var onLine: ((String) -> Void)?

    nonisolated static var directory: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Храним 30 дней, поездки с активной регенерацией (`-regen` в имени) — 90 дней; в сумме не больше 200 МБ
    /// (сжатые файлы в ~10 раз меньше; при нехватке первыми удаляются старые обычные поездки).
    nonisolated static let keepDays: Double = 30
    nonisolated static let keepRegenDays: Double = 90
    nonisolated static let keepBytes = 200 * 1024 * 1024

    nonisolated static func isLogFile(_ url: URL) -> Bool {
        url.lastPathComponent.hasSuffix(".jsonl") || url.lastPathComponent.hasSuffix(".jsonl.gz")
    }

    nonisolated static func isRegen(_ url: URL) -> Bool { url.lastPathComponent.contains("-regen.") }

    nonisolated static func prune(now: Date = Date()) -> Int {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        var files = ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? [])
            .filter(isLogFile)
            .map { url -> (url: URL, date: Date, size: Int) in
                let v = try? url.resourceValues(forKeys: Set(keys))
                return (url, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0)
            }
            .sorted { $0.date > $1.date }   // новые первыми
        var removed = 0
        files.removeAll { f in
            let days = isRegen(f.url) ? keepRegenDays : keepDays
            guard now.timeIntervalSince(f.date) > days * 86_400 else { return false }
            if (try? fm.removeItem(at: f.url)) != nil { removed += 1 }
            return true
        }
        var total = files.reduce(0) { $0 + $1.size }
        // Сверх лимита: сначала самые старые обычные, потом самые старые с регенерацией. Самый новый файл не трогаем.
        for regenPass in [false, true] where total > keepBytes {
            for f in files.dropFirst().reversed() where total > keepBytes && isRegen(f.url) == regenPass {
                if (try? fm.removeItem(at: f.url)) != nil { removed += 1; total -= f.size }
            }
        }
        return removed
    }

    /// Имя файла, в который сейчас идёт запись. Читается фоновым сжатием перед каждым файлом: сжатие, запущенное
    /// до смены файла (`rotate`), не тронет новый открытый файл.
    nonisolated private static let activeName = OSAllocatedUnfairLock(initialState: "")
    /// Одно сжатие за раз.
    nonisolated private static let compressing = OSAllocatedUnfairLock(initialState: false)

    nonisolated private static func isActive(_ url: URL) -> Bool {
        activeName.withLock { $0 == url.lastPathComponent }
    }

    /// Сжать закрытые файлы журнала (кроме текущего). Файл, который iOS не даёт прочитать (старые журналы со строгой
    /// защитой при заблокированном телефоне), пропускаем — сожмём при следующем запуске. Пустые файлы удаляем.
    nonisolated static func compressClosed() -> Int {
        guard compressing.withLock({ busy in busy ? false : { busy = true; return true }() }) else { return 0 }
        defer { compressing.withLock { $0 = false } }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".jsonl") }
        var done = 0
        // Список поездок не прочитался (файл есть, но закрыт до первой разблокировки после перезагрузки) — не трогаем его:
        // иначе пустой список затёр бы историю.
        let tripsReadable = readTrips() != nil
        var trips = readTrips() ?? TripStore.File()
        let tripsBefore = trips
        for url in files {
            guard !isActive(url), let data = try? Data(contentsOf: url) else { continue }
            if data.isEmpty { try? fm.removeItem(at: url); continue }
            let summary = TripSummary.from(LogLines.parse(data))
            record(&trips, fileName: url.lastPathComponent, summary: summary)
            guard let head = try? JSONSerialization.data(withJSONObject: summary.jsonLine, options: [.sortedKeys]),
                  let gz = Gzip.compress(head + Data([0x0A]) + data) else { continue }
            let base = url.deletingPathExtension().lastPathComponent
            let out = directory.appendingPathComponent(base + (summary.activeRegen ? "-regen" : "") + ".jsonl.gz")
            guard !isActive(url),
                  fm.createFile(atPath: out.path, contents: gz, attributes: [.protectionKey: protection])
            else { continue }
            // Даты файла — как у исходного: по ним считается срок хранения.
            if let attrs = try? fm.attributesOfItem(atPath: url.path), let m = attrs[.modificationDate] {
                try? fm.setAttributes([.modificationDate: m], ofItemAtPath: out.path)
            }
            if !isActive(url) { try? fm.removeItem(at: url) }
            done += 1
        }
        // Сжатые журналы, которых ещё нет в списке поездок (сжаты до 22.11.2026 или до этой версии): пересчитать один раз.
        let packed = ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".jsonl.gz") }
        // Журналы, записанные до 22.11.2026 со строгой защитой (completeUnlessOpen), — на общую защиту.
        // При заблокированном телефоне iOS может не дать сменить — повторится при следующем сжатии.
        for url in packed where (try? fm.attributesOfItem(atPath: url.path))?[.protectionKey] as? FileProtectionType != protection {
            try? fm.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
        }
        for url in packed where !TripStore.known(TripStore.tripID(fileName: url.lastPathComponent), in: trips) {
            guard let gz = try? Data(contentsOf: url), let data = Gzip.decompress(gz) else { continue }
            let first = data.prefix { $0 != 0x0A }
            let head = (try? JSONSerialization.jsonObject(with: Data(first))) as? [String: Any]
            let summary = head.flatMap { TripSummary(summaryLine: $0) } ?? TripSummary.from(LogLines.parse(data))
            record(&trips, fileName: url.lastPathComponent, summary: summary)
        }
        if tripsReadable, trips != tripsBefore {
            saveTrips(trips)
            NotificationCenter.default.post(name: .tripsChanged, object: nil)
        }
        return done
    }

    // MARK: Поездки — сводки без срока хранения (вкладка «Поездки»)

    /// Отдельно от журналов: журналы удаляются через 30/90 дней, сводки поездок нужны для сравнения за месяцы.
    nonisolated static var tripsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("trips.json")
    }

    nonisolated static func loadTrips() -> TripStore.File { readTrips() ?? TripStore.File() }

    /// nil — файл есть, но прочитать нельзя; нет файла — пустой список.
    nonisolated private static func readTrips() -> TripStore.File? {
        guard FileManager.default.fileExists(atPath: tripsURL.path) else { return TripStore.File() }
        guard let d = try? Data(contentsOf: tripsURL) else { return nil }
        return TripStore.decode(d)
    }

    /// Пишется в фоне после поездки. Защита — как у отчётов диагностики и истории регенераций
    /// (доступно после первой разблокировки): в списке нет места, VIN и сырых ответов — только время, км, температуры, сажа.
    nonisolated private static func saveTrips(_ f: TripStore.File) {
        guard let d = TripStore.encode(f) else { return }
        try? d.write(to: tripsURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    nonisolated private static func record(_ store: inout TripStore.File, fileName: String, summary: TripSummary) {
        let id = TripStore.tripID(fileName: fileName)
        if let r = TripRecord(id: id, summary: summary) {
            TripStore.upsert(r, in: &store)
            store.skipped.removeAll { $0 == id }
        } else if !store.skipped.contains(id) {
            store.skipped.append(id)
        }
    }

    /// Файл журнала поездки (сжатый или ещё открытый) по её номеру.
    nonisolated static func fileURL(tripID id: String) -> URL? {
        let fm = FileManager.default
        for suffix in [".jsonl.gz", "-regen.jsonl.gz", ".jsonl"] {
            let u = directory.appendingPathComponent(id + suffix)
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// Строки журнала поездки (распакованные).
    nonisolated static func lines(tripID id: String) -> [[String: Any]]? {
        guard let url = fileURL(tripID: id), let d = try? Data(contentsOf: url) else { return nil }
        guard let data = url.pathExtension == "gz" ? Gzip.decompress(d) : d else { return nil }
        return LogLines.parse(data)
    }

    /// Сжатие в фоне, чтобы не задерживать запуск и опрос.
    func compressClosedInBackground() {
        Task.detached(priority: .utility) { [weak self] in
            let n = EventLog.compressClosed()
            let pruned = EventLog.prune()
            guard n > 0 || pruned > 0 else { return }
            await MainActor.run { self?.write("logs_compressed", ["files": n, "pruned": pruned]) }
        }
    }

    nonisolated private static func newFileURL() -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        // Смена файла в ту же секунду, что и запуск, не должна затереть только что начатый файл.
        let base = "probe-\(f.string(from: Date()))"
        var url = directory.appendingPathComponent(base + ".jsonl")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: url.path + ".gz") {
            url = directory.appendingPathComponent("\(base)-\(n).jsonl"); n += 1
        }
        return url
    }

    /// Защита журналов (решение владельца 22.11.2026): доступны после первой разблокировки телефона с момента
    /// включения — как отчёты диагностики, история регенераций и список поездок. Журнал должен писаться, открываться
    /// заново и сжиматься при заблокированном телефоне. Строгая completeUnlessOpen не даёт открыть закрытый файл,
    /// пока телефон заблокирован: 22.11.2026 из-за неё терялись поездки (12:43–13:12 и после 13:27).
    /// В журнале нет VIN и места — только ответы машины.
    nonisolated static let protection = FileProtectionType.completeUntilFirstUserAuthentication
    /// Тот же класс (C) для `fcntl(F_SETPROTECTIONCLASS)`.
    private static let protectionClassC: Int32 = 3

    private static func open(_ url: URL) -> FileHandle? {
        // Создать и открыть одним вызовом, файл остаётся открытым до смены поездки.
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return nil }
        // Новые файлы приложения и так получают этот класс; явно — чтобы не зависеть от настроек по умолчанию.
        _ = fcntl(fd, F_SETPROTECTIONCLASS, protectionClassC)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Файл не открылся — пробуем снова не чаще раза в 30 с, чтобы журнал не пропал до конца поездки.
    private var lastReopen = Date.distantPast

    init() {
        fileURL = Self.newFileURL()
        Self.activeName.withLock { [fileURL] in $0 = fileURL.lastPathComponent }
        handle = Self.open(fileURL)
        compressClosedInBackground()
    }

    /// Новый файл — новая поездка (подключились к машине после стоянки). Старый закрывается и сжимается.
    func rotate(reason: String) {
        write("log_rotated", ["reason": reason])
        let next = Self.newFileURL()
        Self.activeName.withLock { $0 = next.lastPathComponent }   // до закрытия: сжатие не возьмёт ни старый, ни новый
        try? handle?.close()
        fileURL = next
        handle = Self.open(fileURL)
        write("log_started", ["reason": reason])
        compressClosedInBackground()
    }

    func write(_ event: String, _ fields: [String: Any] = [:]) {
        var obj = fields
        let date = Date()
        obj["ts"] = iso.string(from: date)
        obj["mono"] = (ProcessInfo.processInfo.systemUptime * 1000).rounded() / 1000
        obj["event"] = event
        obj["app"] = Self.appState()
        // Файл не открылся (или запись сломалась) — открыть заново; в строке будет пометка `log_reopened`.
        if handle == nil, date.timeIntervalSince(lastReopen) >= 30 {
            lastReopen = date
            handle = Self.open(fileURL)
            if handle != nil { obj["log_reopened"] = true }
        }
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        // Не падать, если запись не удалась (например, место на телефоне кончилось): журнал — не главное.
        do {
            try handle?.write(contentsOf: data + Data([0x0A]))
        } catch {
            handle = nil
        }

        let details = fields
            .filter { $0.key != "services" && $0.key != "raw" }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
        onLine?("\(short.string(from: date)) \(event) \(details)")
    }

    static func appState() -> String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    nonisolated static func allFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter(isLogFile).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Сколько журналов на телефоне: файлов и байт.
    nonisolated static func usage() -> (files: Int, bytes: Int) {
        let files = allFiles()
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return (files.count, bytes)
    }
}

extension Notification.Name {
    /// Список поездок обновился (поездка закрыта и сжата, старые журналы пересчитаны).
    static let tripsChanged = Notification.Name("tripsChanged")
}

// MARK: - Выгрузка журнала архивом

/// Период выгрузки.
enum LogPeriod: String, CaseIterable, Identifiable {
    case lastTrip, today, week, all
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .lastTrip: return "Последняя поездка"
        case .today: return "Сегодня"
        case .week: return "7 дней"
        case .all: return "Всё"
        }
    }
}

/// Архив .zip: `raw/` — исходные журналы (.jsonl.gz), `polls.csv` — круг опроса строкой, `state.csv` — «Состояние»
/// (значения пересчитаны из сырых байтов), `summary.txt` — сводка поездок. VIN в журнал не пишется.
enum LogExport {
    enum Failure: Error { case nothingToExport, zipFailed }

    /// Версия приложения для шапки инструкции: «0.1 (1)».
    nonisolated static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// Инструкция для ИИ-агента — файлом для «Поделиться». Текст из ProbeCore (обновляется с каждой сборкой),
    /// версия, столбцы и пороги подставляются из кода.
    nonisolated static func agentGuideFile() throws -> URL {
        guard let text = AgentGuide.render(appVersion: appVersion) else { throw Failure.zipFailed }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentguide", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(AgentGuide.fileName)
        try Data(text.utf8).write(to: url)
        return url
    }

    nonisolated static func build(period: LogPeriod, current: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let stamp: String = {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmm"; return f.string(from: now)
        }()
        let root = fm.temporaryDirectory.appendingPathComponent("logexport", isDirectory: true)
        try? fm.removeItem(at: root)
        let folder = root.appendingPathComponent("DPF-log-\(period.rawValue)-\(stamp)", isDirectory: true)
        let raw = folder.appendingPathComponent("raw", isDirectory: true)
        try fm.createDirectory(at: raw, withIntermediateDirectories: true)

        // Файлы периода, старые первыми.
        let all = EventLog.allFiles()   // новые первыми
        func dayOf(_ url: URL) -> Date? {
            let n = url.lastPathComponent   // probe-20261121-192208…
            guard n.count >= 21 else { return nil }
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            return f.date(from: String(n.dropFirst(6).prefix(15)))
        }
        func load(_ url: URL) -> Data? {
            guard let d = try? Data(contentsOf: url) else { return nil }
            return url.pathExtension == "gz" ? Gzip.decompress(d) : d
        }
        let pollMark = Data("\"event\":\"poll\"".utf8)
        var chosen: [(url: URL, data: Data)] = []
        switch period {
        case .lastTrip:
            for url in all { if let d = load(url), d.range(of: pollMark) != nil { chosen = [(url, d)]; break } }
        case .today, .week, .all:
            let cal = Calendar.current
            for url in all {
                if period != .all {
                    guard let d = dayOf(url) else { continue }
                    if period == .today, !cal.isDate(d, inSameDayAs: now) { continue }
                    if period == .week, now.timeIntervalSince(d) > 7 * 86_400 { continue }
                }
                if let d = load(url), !d.isEmpty { chosen.append((url, d)) }
            }
        }
        guard !chosen.isEmpty else { throw Failure.nothingToExport }
        chosen.reverse()

        let bom = Data([0xEF, 0xBB, 0xBF])   // Excel узнаёт UTF-8
        var polls = bom + Data(LogCSV.render(header: LogCSV.pollHeader, rows: []).utf8)
        var state = bom + Data(LogCSV.render(header: LogCSV.healthHeader, rows: []).utf8)
        var summary = "DPF Car Monitor — журнал, \(period.rawValue), собран \(stamp)\n"
            + "Формат журнала v\(LogFormat.version). Как читать: Настройки → Служебное → «Инструкция для ИИ-агента» (README_FOR_AI.md).\n\n"
        for (url, data) in chosen {
            let base = url.lastPathComponent.replacingOccurrences(of: ".jsonl.gz", with: "").replacingOccurrences(of: ".jsonl", with: "")
            let gz = url.pathExtension == "gz" ? ((try? Data(contentsOf: url)) ?? Data()) : (Gzip.compress(data) ?? Data())
            try gz.write(to: raw.appendingPathComponent(base + ".jsonl.gz"))
            let lines = LogLines.parse(data)
            polls += Data(LogCSV.render(header: [], rows: LogCSV.pollRows(lines), includeHeader: false).utf8)
            state += Data(LogCSV.render(header: [], rows: LogCSV.healthRows(lines), includeHeader: false).utf8)
            let s = TripSummary.from(lines)
            if s.hasDriving {
                summary += "== \(TripSummary.clock(s.start) ?? base) – \(TripSummary.clock(s.end) ?? "") (\(base)) ==\n\(s.text)\n\n"
            }
        }
        try polls.write(to: folder.appendingPathComponent("polls.csv"))
        try state.write(to: folder.appendingPathComponent("state.csv"))
        try Data(summary.utf8).write(to: folder.appendingPathComponent("summary.txt"))

        // .zip средствами системы: координатор чтения папки «для отправки» отдаёт её архивом.
        let zip = root.appendingPathComponent(folder.lastPathComponent + ".zip")
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordError) { tmp in
            do { try fm.copyItem(at: tmp, to: zip) } catch { copyError = error }
        }
        if coordError != nil || copyError != nil || !fm.fileExists(atPath: zip.path) { throw Failure.zipFailed }
        try? fm.removeItem(at: folder)
        return zip
    }
}
