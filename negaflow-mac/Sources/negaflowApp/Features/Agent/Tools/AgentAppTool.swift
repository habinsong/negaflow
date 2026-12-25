import Foundation

/// 지금 화면·선택 상태와 화면 이동, 앱 전체 되돌리기.
@MainActor
struct AgentAppTool: AgentTool {
    let name = "app"
    let model: AppModel
    let photos: AgentPhotoIndex

    private enum Action: String, CaseIterable { case state, select, show, undo, redo }

    func effect(of arguments: AgentArguments) -> AgentToolEffect {
        switch arguments.optionalString("action") {
        case "undo", "redo": .change
        default: .read
        }
    }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        switch try arguments.value("action", as: Action.self) ?? .state {
        case .state: break
        case .select: select(try photos.resolve(arguments))
        case .show:
            if let module = try arguments.value("tab", as: WorkspaceModule.self) { model.activeWorkspaceModule = module }
            if arguments["photo"] != nil { select([try photos.one(arguments)]) }
        case .undo:
            guard model.catalogUndoManager?.canUndo == true else { throw AgentToolError("nothing to undo") }
            model.performUndo()
        case .redo:
            guard model.catalogUndoManager?.canRedo == true else { throw AgentToolError("nothing to redo") }
            model.performRedo()
        }
        return AgentReply(state)
    }

    private func select(_ frames: [ScanFrame]) {
        // 화면이 다른 폴더를 보고 있으면 선택이 범위 밖으로 버려진다. 범위를 먼저 넓힌다.
        let ids = Set(frames.map(\.id))
        if let scope = model.interactionScopeFrameIDs, !ids.isSubset(of: scope) {
            model.updateInteractionScope(model.frames.map(\.id))
        }
        model.selectedFrameIDs = ids
        model.activateFrame(frames.first?.id)
        model.selectedFrameIDs = ids
    }

    private var state: AgentJSON {
        let selected = model.actionableSelectedFrames
        let count = model.frames.count { !$0.isPreviewScan }, shown = AgentPhotoIndex(model: model).shown.count
        return .compact([
            "tab": .string(model.activeWorkspaceModule.rawValue),
            "library": model.libraryLifecycleState == .ready ? nil : "loading",
            "photo_count": AgentJSON(count),
            "shown_count": shown == count ? nil : AgentJSON(shown),
            "selected_count": AgentJSON(selected.count),
            "selected": .array(selected.prefix(50).map { .string(AgentPhotoIndex.reference($0.id)) }),
            "active": AgentJSON(model.selectedFrame.map { AgentPhotoIndex.reference($0.id) }),
            "scanner": model.hasScanner ? true : nil,
            "scanning": model.isScanning ? true : nil,
            "exporting": model.exportBatchStore.isRunning || model.isPrintPackageExporting ? true : nil,
            "message": model.statusMessage.isEmpty ? nil : .string(model.statusMessage),
        ])
    }
}
