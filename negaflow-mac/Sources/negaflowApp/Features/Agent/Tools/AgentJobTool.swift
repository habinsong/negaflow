import Foundation

/// 오래 걸리는 일(스캔·내보내기·현상·결함 제거)의 진행과 기다리기.
@MainActor
struct AgentJobTool: AgentReportingTool {
    let name = "job"
    let model: AppModel
    let run: AgentExportRun
    let scan: AgentScanRun

    private enum Kind: String, CaseIterable { case any, scan, export, develop }

    static let maximumWaitSeconds = 600

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .read }

    func run(_ arguments: AgentArguments, report: (AgentJSON) -> Void) async throws -> AgentReply {
        let kind = try arguments.value("kind", as: Kind.self) ?? .any
        let seconds = try arguments.int("wait_seconds", in: 0...Self.maximumWaitSeconds) ?? 0
        let deadline = ContinuousClock.now + .seconds(seconds)
        var shown: AgentJSON?
        var most: [String: Int] = [:]
        while isRunning(kind), ContinuousClock.now < deadline {
            if let now = progress(of: kind, most: &most), now != shown {
                report(now)
                shown = now
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        if shown != nil { report([:]) }
        let rendering = AgentRendering(model: model)
        let cleaning = model.frames.count(where: rendering.isCleaningDust)
        return AgentReply(.compact([
            "running": .bool(isRunning(kind)),
            "scan": kind == .any || kind == .scan ? scan.status : nil,
            "export": kind == .any || kind == .export ? run.status : nil,
            "developing": kind == .any || kind == .develop ? AgentJSON(model.frames.count(where: rendering.isRendering)) : nil,
            "infrared_cleaning": cleaning == 0 || kind == .export ? nil : AgentJSON(cleaning),
            "last_error": lastError.map(AgentJSON.string),
        ]))
    }

    /// 현상과 먼지 제거는 남은 수만 알 수 있어, 기다리는 동안 가장 많았던 수를 전체로 센다.
    private func progress(of kind: Kind, most: inout [String: Int]) -> AgentJSON? {
        if kind == .any || kind == .scan, model.isScanning {
            let status = scan.status
            return .compact([
                "tool": "scan", "done": status["frame"], "total": status["frames"], "fraction": status["fraction"],
            ])
        }
        if kind == .any || kind == .export, run.isRunning {
            let status = run.status
            let pages = status["print_pages"]?.arrayValue
            if let total = status["total"] ?? pages?.last {
                return .compact(["tool": "export", "done": status["done"] ?? pages?.first, "total": total])
            }
        }
        let rendering = AgentRendering(model: model)
        let cleaning = model.frames.count(where: rendering.isCleaningDust)
        let (tool, left) = cleaning > 0
            ? ("grainmend", cleaning) : ("develop_set", model.frames.count(where: rendering.isRendering))
        guard left > 0 else { return nil }
        let total = max(most[tool] ?? 0, left)
        most[tool] = total
        return ["tool": .string(tool), "done": AgentJSON(total - left), "total": AgentJSON(total)]
    }

    /// 상태 줄에 지금 떠 있는 오류. 다른 알림은 사진 한 장의 일이라 옮기지 않는다.
    private var lastError: String? {
        model.errorLog.latest.flatMap { $0.message == model.statusMessage ? $0.message : nil }
    }

    private func isRunning(_ kind: Kind) -> Bool {
        let rendering = AgentRendering(model: model)
        let scan = model.isScanning || model.frames.contains(where: rendering.isCleaningDust)
        let export = run.isRunning
        let develop = model.frames.contains(where: rendering.isBusy)
        return switch kind {
        case .any: scan || export || develop
        case .scan: scan
        case .export: export
        case .develop: develop
        }
    }
}
