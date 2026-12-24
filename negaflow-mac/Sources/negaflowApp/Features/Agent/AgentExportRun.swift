import Foundation

/// 내보내기 한 번의 준비와 진행. 화면의 내보내기는 현상이 끝난 사진만 받으므로,
/// 아직 그리지 않은 사진이 섞이면 뒤에서 먼저 그리고 이어서 내보낸다.
@MainActor
final class AgentExportRun {
    private let model: AppModel
    private var task: Task<Void, Never>?
    private var remaining = 0
    private var failure: String?
    private var isPrint = false

    init(model: AppModel) { self.model = model }

    var isRunning: Bool { task != nil || model.exportBatchStore.isRunning || model.isPrintPackageExporting }

    /// 선택을 옮기고 앱의 내보내기 단추와 같은 일을 시킨다.
    func start(_ frames: [ScanFrame], module: WorkspaceModule, quick: Bool) throws -> AgentReply {
        let model = model
        let bypassesLayout = quick ? model.quickExportFormat == .rawScanTIFF : model.exportFormat.bypassesPrintLayout
        try start(frames, isPrint: module == .print && !bypassesLayout) {
            try AgentPhotoSelection(model: model).select(frames)
            guard quick ? model.canQuickExportSelection(for: module) : model.canExportSelection(for: module) else {
                throw AgentToolError("these photos cannot be exported with the current settings")
            }
            let before = Set(model.exportBatchStore.items.map(\.id))
            quick ? model.quickExportSelection(for: module) : model.exportSelectionToFolder(for: module)
            let started = model.isPrintPackageExporting || model.exportBatchStore.isRunning
                || model.exportBatchStore.items.contains { !before.contains($0.id) }
            guard started else { throw AgentToolError(model.statusMessage) }
        }
        return AgentReply(status.merging([
            "folder": .string((quick ? model.quickExportFolderURL : model.exportFolderURL).path),
        ]))
    }

    private func start(_ frames: [ScanFrame], isPrint: Bool, export: @escaping @MainActor () throws -> Void) throws {
        guard !isRunning else { throw AgentToolError("an export is already running; wait with job") }
        self.isPrint = isPrint
        failure = nil
        if isPrint { model.lastPrintPackageOutputURLs = [] }
        let waiting = isPrint ? [] : frames.filter { !$0.hasDevelopedOnce || $0.isDeveloping }
        guard !waiting.isEmpty else { return try export() }
        remaining = waiting.count
        task = Task { [weak self, model] in
            let rendering = AgentRendering(model: model)
            for frame in waiting where !Task.isCancelled {
                await rendering.settle(frame)
                self?.remaining -= 1
            }
            guard let self else { return }
            if !Task.isCancelled {
                do { try export() } catch { failure = (error as? AgentToolError)?.message ?? error.localizedDescription }
            }
            remaining = 0
            task = nil
        }
    }

    func cancel() {
        task?.cancel()
        model.cancelExportBatch()
    }

    var status: AgentJSON {
        let store = model.exportBatchStore
        let failures: [AgentJSON] = store.items.compactMap { item in
            guard case .failed(let message) = item.state else { return nil }
            return ["photo": .string(AgentPhotoIndex.reference(item.frameID)), "error": .string(message)]
        }
        let files = isPrint ? model.lastPrintPackageOutputURLs : store.items.compactMap { item -> URL? in
            guard case .succeeded = item.state else { return nil }
            return item.outputURL
        }
        return .compact([
            "running": .bool(isRunning),
            "developing_first": task == nil ? nil : AgentJSON(remaining),
            "error": failure.map(AgentJSON.string),
            "paused": store.isPaused ? true : nil,
            "done": isPrint ? nil : AgentJSON(store.completedCount),
            "total": isPrint ? nil : AgentJSON(store.items.count),
            "failed": isPrint || failures.isEmpty ? nil : .array(Array(failures.prefix(20))),
            "files": isRunning ? nil : .array(files.prefix(40).map { .string($0.path) }),
            "print_pages": isPrint && isRunning ? model.printPackageExportProgress.map {
                [AgentJSON($0.completedPages), AgentJSON($0.totalPages)]
            } : nil,
        ])
    }
}
