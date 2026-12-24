import Foundation

/// 오래 걸리는 일(스캔·내보내기·현상·결함 제거)의 진행과 기다리기.
@MainActor
struct AgentJobTool: AgentTool {
    let name = "job"
    let model: AppModel
    let photos: AgentPhotoIndex
    let run: AgentExportRun

    private enum Kind: String, CaseIterable { case any, scan, export, develop }

    static let maximumWaitSeconds = 600

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .read }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let kind = try arguments.value("kind", as: Kind.self) ?? .any
        let seconds = try arguments.int("wait_seconds", in: 0...Self.maximumWaitSeconds) ?? 0
        let deadline = ContinuousClock.now + .seconds(seconds)
        while isRunning(kind), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        return AgentReply(.compact([
            "running": .bool(isRunning(kind)),
            "scan": kind == .any || kind == .scan ? scanStatus : nil,
            "export": kind == .any || kind == .export ? run.status : nil,
            "developing": kind == .any || kind == .develop ? AgentJSON(model.frames.count { $0.isDeveloping || $0.isRemovingDefects }) : nil,
            "message": model.statusMessage.isEmpty ? nil : .string(model.statusMessage),
        ]))
    }

    private func isRunning(_ kind: Kind) -> Bool {
        let scan = model.isScanning
        let export = run.isRunning
        let develop = model.frames.contains { $0.isDeveloping || $0.isRemovingDefects }
        return switch kind {
        case .any: scan || export || develop
        case .scan: scan
        case .export: export
        case .develop: develop
        }
    }

    private var scanStatus: AgentJSON {
        .compact([
            "running": .bool(model.isScanning),
            "fraction": model.isScanning ? .number((model.scanFraction * 100).rounded() / 100) : nil,
            "frame": model.batchTotal > 1 ? AgentJSON(model.batchIndex) : nil,
            "frames": model.batchTotal > 1 ? AgentJSON(model.batchTotal) : nil,
            "new_photos": .array(model.frames.suffix(40).filter { $0.scanSessionID != nil && !$0.isPreviewScan }
                .map { .string(AgentPhotoIndex.reference($0.id)) }),
        ])
    }
}
