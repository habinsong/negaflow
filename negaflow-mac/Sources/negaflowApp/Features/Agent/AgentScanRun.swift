import Chromabase
import Foundation
import ScannerKit

/// 스캔 한 번의 진행과 결과.
@MainActor
final class AgentScanRun {
    private let model: AppModel
    private var previousSessionID: UUID?
    private var failure: String?

    init(model: AppModel) { self.model = model }

    func start(_ body: @escaping @MainActor () async -> Void) async {
        previousSessionID = latestSession?.id
        failure = nil
        var isFinished = false
        Task {
            await body()
            if model.scanPhase == .error { failure = model.statusMessage }
            isFinished = true
        }
        while !model.isScanning, !isFinished { await Task.yield() }
    }

    var status: AgentJSON {
        let session = latestSession.flatMap { $0.id == previousSessionID ? nil : $0 }
        let arrived = session.map { session in
            model.frames.filter { $0.scanSessionID == session.id && !$0.isVirtualCopy && !$0.isPreviewScan }
        }
        let isBatch = model.isScanning && model.batchTotal > 1
        let missing = model.isScanning ? 0 : session?.jobs.count { $0.state != .succeeded } ?? 0
        let error = session?.jobs.compactMap(\.failure).first?.message ?? failure
        return .compact([
            "running": .bool(model.isScanning),
            "fraction": model.isScanning ? .number((model.scanFraction * 100).rounded() / 100) : nil,
            "frame": isBatch ? AgentJSON(model.batchIndex + 1) : nil,
            "frames": isBatch ? AgentJSON(model.batchTotal) : nil,
            "new_photos": arrived.map { .array($0.map { .string(AgentPhotoIndex.reference($0.id)) }) },
            "dust_removed": arrived.flatMap { values($0) { $0.infraredDefectCount.map { AgentJSON($0) } } },
            "dust_failed": arrived.flatMap { values($0) { $0.infraredCleanFailure.map(AgentJSON.string) } },
            "missing": missing == 0 ? nil : AgentJSON(missing),
            "error": model.isScanning ? nil : error.map(AgentJSON.string),
        ])
    }

    private func values(_ frames: [ScanFrame], _ value: (ScanFrame) -> AgentJSON?) -> AgentJSON? {
        let found = frames.compactMap { frame in value(frame).map { (AgentPhotoIndex.reference(frame.id), $0) } }
        return found.isEmpty ? nil : .object(Dictionary(found) { first, _ in first })
    }

    private var latestSession: ScanSession? { model.scanSessions.max { $0.createdAt < $1.createdAt } }
}
