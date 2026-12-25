import Foundation

/// 사진들과, 그 사진들에 대해 사용자가 한 말.
struct AgentAsk {
    let text: String
    var frames: [ScanFrame]
}

/// 사진을 나눠 대화창의 모델에게 묻는다. 사진 수가 늘어도 한꺼번에 물어 시간이 거의 늘지 않는다.
@MainActor
final class AgentDecisions {
    static let groups = 8
    static let photosPerGroup = 8
    private static let patience = Duration.seconds(600)

    private let model: AppModel
    private var waiting: [String: CheckedContinuation<AgentJSON, Never>] = [:]

    init(model: AppModel) { self.model = model }

    static func split(_ asks: [AgentAsk]) -> [AgentAsk] {
        let size = min(photosPerGroup, max(1, (asks.reduce(0) { $0 + $1.frames.count } + groups - 1) / groups))
        return asks.flatMap { ask in
            stride(from: 0, to: ask.frames.count, by: size).map {
                AgentAsk(text: ask.text, frames: Array(ask.frames[$0..<min($0 + size, ask.frames.count)]))
            }
        }
    }

    /// 사진마다 받은 값과, 값을 받지 못한 사진의 이유.
    func values(
        for asks: [AgentAsk], conversation: String, send: (AgentJSON) -> Void, report: (AgentJSON) -> Void
    ) async throws -> (each: [AgentJSON], problems: [UUID: String]) {
        var each: [AgentJSON] = [], problems: [UUID: String] = [:], done = 0
        defer { report([:]) }
        let total = asks.reduce(0) { $0 + $1.frames.count }
        let progress = { ["tool": "develop_set", "done": AgentJSON(done), "total": AgentJSON(total)] as AgentJSON }
        report(progress())
        var asked: [(group: [ScanFrame], answer: Task<AgentJSON, Never>)] = []
        for ask in Self.split(asks) {
            let group = ask.frames
            do {
                let sheet = try await AgentPhotoReport(model: model).reply(for: group, adding: ["sliders": AgentDevelopFields.sliders])
                let id = UUID().uuidString
                asked.append((group, Task { await self.answer(to: id) }))
                send([
                    "event": "decide", "decision": .string(id), "conversation": .string(conversation), "ask": .string(ask.text),
                    "body": sheet.body, "images": .array(sheet.images.map { .string($0.jpeg.base64EncodedString()) }),
                ])
            } catch {
                for frame in group { problems[frame.id] = (error as? AgentToolError)?.message ?? error.localizedDescription }
            }
        }
        for (group, answer) in asked {
            let answer = await answer.value
            // 멈춘 답변이 사진 일부만 바꾸지 않게 한다.
            if answer["stopped"]?.boolValue == true { throw AgentToolError("the reply was stopped; nothing was changed") }
            each += answer["each"]?.arrayValue ?? []
            if let reason = answer["error"]?.stringValue { for frame in group { problems[frame.id] = reason } }
            done += group.count
            report(progress())
        }
        return (each, problems)
    }

    private func answer(to id: String) async -> AgentJSON {
        let limit = Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { self?.answer(id, ["error": "no answer"]) }
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { waiting[id] = $0 }
    }

    func answer(_ id: String, _ value: AgentJSON) { waiting.removeValue(forKey: id)?.resume(returning: value) }

    func cancelAll() {
        let pending = waiting
        waiting.removeAll()
        pending.values.forEach { $0.resume(returning: ["stopped": true]) }
    }
}
