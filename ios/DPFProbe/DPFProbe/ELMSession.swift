import Foundation
import ProbeCore

/// Обмен командами с ELM327: строго одна команда за раз, тайм-аут, сборка ответа по символу `>`.
@MainActor
final class ELMSession {
    struct Result {
        let seq: Int
        let command: String
        let raw: String
        let reply: ELMReply?
        let latencyMs: Int
        let failure: String?   // nil — ответ получен

        var ok: Bool { failure == nil && reply?.status == .ok }
    }

    private struct InFlight {
        let seq: Int
        let command: String
        let startedAt: TimeInterval
        let continuation: CheckedContinuation<Result, Never>
    }

    private let link: BLELink
    private var assembler = ELMFrameAssembler()
    private var inFlight: InFlight?
    private var seq = 0
    /// Последняя отправленная команда — чтобы правильно скрывать опоздавшие ответы.
    private var lastSentCommand: String?
    /// Оборванные команды, на которые адаптер ещё может договорить, — их ответ не чужой.
    private var ownLate = OwnLateReplies()

    var onEvent: ((String, [String: Any]) -> Void)?

    init(link: BLELink) {
        self.link = link
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func receive(_ data: Data) {
        for raw in assembler.append(data) {
            guard let f = inFlight else {
                // Опоздавший ответ, который нельзя надёжно приписать команде: содержимое не пишем (только длину).
                // `own_late` — пришёл вскоре после обрыва своей команды: скорее всего, ответ на неё, а не чужой.
                let own = ownLate.claim(at: now())
                onEvent?("elm_unsolicited", ["length": raw.count, "after": lastSentCommand ?? "", "own_late": own])
                continue
            }
            inFlight = nil
            let reply = ELMParser.parse(raw: raw, command: f.command)
            f.continuation.resume(returning: Result(
                seq: f.seq, command: f.command, raw: raw, reply: reply,
                latencyMs: Int((now() - f.startedAt) * 1000), failure: nil))
        }
    }

    /// Отправляет одну команду. Команда должна пройти белый список; иначе не отправляется.
    func send(_ command: String, timeout: Double = 4,
              policy: (String) -> CommandSafety.Verdict = AppCommandPolicy.check) async -> Result {
        // Правило приложения: белый список «только чтение» + без запросов VIN/идентификаторов
        // (экран «Ошибки» передаёт ErrorScanPolicy: можно VIN и идентификацию блока — для отчёта).
        guard case .allowed(let cmd) = policy(command) else {
            return Result(seq: -1, command: command, raw: "", reply: nil, latencyMs: 0, failure: "rejected_by_safety")
        }
        guard inFlight == nil else {
            return Result(seq: -1, command: cmd, raw: "", reply: nil, latencyMs: 0, failure: "busy")
        }
        seq += 1
        let mySeq = seq
        lastSentCommand = cmd
        assembler.reset()
        return await withCheckedContinuation { cont in
            inFlight = InFlight(seq: mySeq, command: cmd, startedAt: now(), continuation: cont)
            guard link.write(cmd) else {
                inFlight = nil
                cont.resume(returning: Result(seq: mySeq, command: cmd, raw: "", reply: nil, latencyMs: 0, failure: "write_failed"))
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.expire(mySeq)
            }
        }
    }

    private func expire(_ s: Int) {
        guard let f = inFlight, f.seq == s else { return }
        inFlight = nil
        ownLate.expect(at: now())
        f.continuation.resume(returning: Result(
            seq: f.seq, command: f.command, raw: assembler.pending, reply: nil,
            latencyMs: Int((now() - f.startedAt) * 1000), failure: "timeout"))
        assembler.reset()
    }

    /// Выбросить недособранный ответ (после паузы опроса, когда адаптер уже договорил).
    func discardPending() {
        assembler.reset()
    }

    /// Обрыв связи: незавершённая команда завершается с ошибкой.
    func cancelAll(reason: String) {
        if let f = inFlight {
            inFlight = nil
            ownLate.expect(at: now())
            f.continuation.resume(returning: Result(
                seq: f.seq, command: f.command, raw: "", reply: nil,
                latencyMs: Int((now() - f.startedAt) * 1000), failure: reason))
        }
        assembler.reset()
    }
}
