import Foundation

/// 내보내기 설정 하나를 넣는 일. 돌려주는 것은 넣기 전 값으로 되돌리는 일이다.
typealias AgentExportChange = @MainActor () -> @MainActor () -> Void

/// 내보내기 한 번의 준비와 진행. 화면의 내보내기는 현상이 끝난 사진만 받으므로,
/// 아직 그리지 않았거나 먼지를 지우는 중인 사진이 섞이면 뒤에서 먼저 끝내고 이어서 내보낸다.
@MainActor
final class AgentExportRun {
    private let model: AppModel
    private var task: Task<Void, Never>?
    private var remaining = 0
    private var failure: String?
    /// 여러 장을 판으로 묶는 인화.
    private var isPackage = false

    init(model: AppModel) { self.model = model }

    var isRunning: Bool { task != nil || model.exportBatchStore.isRunning || model.isPrintPackageExporting }

    /// 내보내기는 시작할 때 설정을 읽어 간다. 그동안만 넣었다가 되돌린다.
    private static func with<Value>(_ changes: [AgentExportChange], _ body: () throws -> Value) rethrows -> Value {
        let restores = changes.map { $0() }
        defer { restores.reversed().forEach { $0() } }
        return try body()
    }

    /// 선택을 옮기고 앱의 내보내기 단추와 같은 일을 시킨다. `changes` 는 이번에만 쓴다.
    func start(
        _ frames: [ScanFrame], module: WorkspaceModule, quick: Bool, changes: [AgentExportChange] = []
    ) throws -> AgentReply {
        let model = model
        let (bypassesLayout, folder) = Self.with(changes) {
            quick
                ? (model.quickExportFormat == .rawScanTIFF, model.quickExportFolderURL)
                : (model.exportFormat.bypassesPrintLayout, model.exportFolderURL)
        }
        try start(frames, drawsFirst: module != .print || bypassesLayout) { [weak self] in try Self.with(changes) {
            // 내보내는 동안만 고른 사진이 목록 앞에 온다. 화면이 보여 주던 차례로 돌려놓는다.
            let shown = model.interactionScopeFrameIDs
            defer {
                if let shown { model.updateInteractionScope(shown + frames.map(\.id)) } else { model.interactionScopeFrameIDs = nil }
            }
            try AgentPhotoSelection(model: model).select(frames)
            guard quick ? model.canQuickExportSelection(for: module) : model.canExportSelection(for: module) else {
                throw AgentToolError("these photos cannot be exported with the current settings")
            }
            let before = Set(model.exportBatchStore.items.map(\.id))
            let message = model.statusMessage
            quick ? model.quickExportSelection(for: module) : model.exportSelectionToFolder(for: module)
            let started = model.isPrintPackageExporting || model.exportBatchStore.isRunning
                || model.exportBatchStore.items.contains { !before.contains($0.id) }
            guard started else {
                throw AgentToolError(
                    model.statusMessage == message ? "the app did not start this export; check its settings" : model.statusMessage
                )
            }
            self?.isPackage = model.isPrintPackageExporting
        } }
        return AgentReply(status.merging(["folder": .string(folder.path)]))
    }

    private func start(
        _ frames: [ScanFrame], drawsFirst: Bool, export: @escaping @MainActor () throws -> Void
    ) throws {
        guard !isRunning else { throw AgentToolError("an export is already running; wait with job") }
        isPackage = false
        failure = nil
        model.lastPrintPackageOutputURLs = []
        model.lastPrintPackageFailure = nil
        let rendering = AgentRendering(model: model)
        let waiting = frames.filter { rendering.isBusy($0) || (drawsFirst && !$0.hasDevelopedOnce) }
        guard !waiting.isEmpty else { return try export() }
        remaining = waiting.count
        task = Task { [weak self] in
            for frame in waiting where !Task.isCancelled {
                await rendering.finish(frame)
                self?.remaining -= 1
            }
            while !Task.isCancelled, let frame = frames.first(where: rendering.isBusy) { await rendering.finish(frame) }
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
        let items = task == nil && !isPackage ? store.items : []
        let failures: [AgentJSON] = items.compactMap { item in
            guard case .failed(let message) = item.state else { return nil }
            return ["photo": .string(AgentPhotoIndex.reference(item.frameID)), "error": .string(message)]
        }
        let files = isPackage ? model.lastPrintPackageOutputURLs : items.compactMap { item -> URL? in
            guard case .succeeded = item.state else { return nil }
            return item.outputURL
        }
        return .compact([
            "running": .bool(isRunning),
            "developing_first": task == nil ? nil : AgentJSON(remaining),
            "error": (failure ?? (isPackage ? model.lastPrintPackageFailure : nil)).map(AgentJSON.string),
            "paused": store.isPaused ? true : nil,
            "done": items.isEmpty ? nil : AgentJSON(store.completedCount),
            "total": items.isEmpty ? nil : AgentJSON(items.count),
            "failed": failures.isEmpty ? nil : .array(Array(failures.prefix(20))),
            "files": isRunning ? nil : .array(files.prefix(40).map { .string($0.path) }),
            "print_pages": isPackage && isRunning ? model.printPackageExportProgress.map {
                [AgentJSON($0.completedPages), AgentJSON($0.totalPages)]
            } : nil,
        ])
    }
}
