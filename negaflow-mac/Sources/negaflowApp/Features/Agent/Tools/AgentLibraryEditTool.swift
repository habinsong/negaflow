import Chromabase
import Foundation

/// 불러오기, 폴더·컬렉션·롤·스택 정리, 별점·깃발·메타데이터.
@MainActor
struct AgentLibraryEditTool: AgentTool {
    let name = "library_edit"
    let model: AppModel
    let photos: AgentPhotoIndex

    private enum Action: String, CaseIterable {
        case importFiles = "import"
        case createFolder = "create_folder", renameFolder = "rename_folder", removeFolder = "remove_folder"
        case moveFiles = "move_files"
        case createCollection = "create_collection", renameCollection = "rename_collection"
        case deleteCollection = "delete_collection"
        case addToCollection = "add_to_collection", removeFromCollection = "remove_from_collection"
        case saveSearch = "save_search"
        case createRoll = "create_roll", renameRoll = "rename_roll", deleteRoll = "delete_roll"
        case activateRoll = "activate_roll", moveToRoll = "move_to_roll"
        case rollRecord = "roll_record", fillFromRoll = "fill_from_roll"
        case stack, unstack
        case rate, metadata, rename
        case virtualCopy = "virtual_copy", proofCopy = "proof_copy"
        case removeFromLibrary = "remove_from_library", trashFiles = "trash_files"
        case relink, refresh, backup
    }

    func effect(of arguments: AgentArguments) -> AgentToolEffect {
        switch arguments.optionalString("action").flatMap(Action.init) {
        case .trashFiles, .moveFiles, .renameFolder, .removeFromLibrary, .removeFolder: .destructive
        case .deleteCollection, .deleteRoll: .risky
        default: .change
        }
    }

    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] {
        guard arguments["photos"] != nil else { return [] }
        let chosen = try photos.resolve(arguments)
        guard arguments.optionalString("action") == Action.trashFiles.rawValue,
              let plan = model.sourceDeletionPlan(for: chosen) else { return chosen }
        let lost = Set(plan.groups.flatMap(\.frameIDs))
        return model.frames.filter { lost.contains($0.id) }
    }

    /// 라이브러리 정리 가운데 차례 기록에 담기는 값은 별점과 깃발뿐이다.
    func canRevert(_ arguments: AgentArguments) -> Bool {
        arguments.optionalString("action") == Action.rate.rawValue
    }

    func approvalDetail(_ arguments: AgentArguments) -> String {
        let target = arguments.optionalString("path") ?? arguments.optionalString("folder")
            ?? arguments.optionalString("collection").map(collectionTitle)
            ?? arguments.optionalString("roll").map { (try? photos.roll($0))?.name ?? $0 }
        let title = [target, arguments.optionalString("name")].compactMap { $0 }.joined(separator: " → ")
        let files = arguments.strings("paths").map { ($0 as NSString).lastPathComponent }
        let names = (try? affectedPhotos(arguments))?.map(\.displayName) ?? []
        return [title.isEmpty ? nil : title, Self.list(files), Self.list(names)]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private func collectionTitle(_ name: String) -> String {
        (try? photos.manualCollection(name))?.name ?? (try? photos.smartCollection(name))?.name
            ?? (try? photos.savedSearch(name))?.name ?? name
    }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        guard let action = try arguments.value("action", as: Action.self) else {
            throw AgentToolError("action is required")
        }
        switch action {
        case .importFiles: return try await importFiles(arguments)
        case .createFolder, .renameFolder, .removeFolder, .moveFiles: return try await folder(action, arguments)
        case .createCollection, .renameCollection, .deleteCollection, .addToCollection, .removeFromCollection,
             .saveSearch:
            return try collection(action, arguments)
        case .createRoll, .renameRoll, .deleteRoll, .activateRoll, .moveToRoll, .rollRecord, .fillFromRoll:
            return try roll(action, arguments)
        case .stack:
            let frames = try photos.resolve(arguments)
            guard let stack = model.createStack(frameIDs: frames.map(\.id)) else {
                throw AgentToolError("these photos cannot be stacked; pass two or more library photos")
            }
            return AgentReply(["stack": .string(AgentPhotoIndex.reference(stack.id))])
        case .unstack:
            for id in Set(try photos.resolve(arguments).compactMap({ frame in
                model.stackStore.stacks.first { $0.frameIDs.contains(frame.id) }?.id
            })) { model.ungroupStack(id: id) }
        case .rate: try rate(arguments)
        case .metadata: try metadata(arguments)
        case .rename:
            let frame = try photos.one(arguments)
            guard let number = try arguments.int("number", in: 1...Int.max) else { throw AgentToolError("number is required") }
            guard model.renamePhotoNumber(number, for: frame) else {
                throw AgentToolError("photo number \(number) is already used in this folder")
            }
        case .virtualCopy:
            let before = Set(model.frames.map(\.id))
            try await framesReadyToCopy(arguments).forEach(model.createVirtualCopy)
            let created = newPhotos(since: before)
            try require(!created.isEmpty)
            return AgentReply(["created": .array(created)])
        case .proofCopy:
            let frames = try await framesReadyToCopy(arguments)
            let copies = frames.compactMap { model.createProofCopy(from: $0) }
            guard !copies.isEmpty else {
                throw AgentToolError("proof copies need soft proof; turn it on with export settings soft_proof")
            }
            return AgentReply(["created": .array(copies.map { .string(AgentPhotoIndex.reference($0.id)) })])
        case .removeFromLibrary: model.removeFramesFromLibrary(try photos.resolve(arguments))
        case .trashFiles:
            guard let plan = model.sourceDeletionPlan(for: try photos.resolve(arguments)) else {
                throw AgentToolError("these photos own no original file; use remove_from_library")
            }
            guard await model.performSourceDeletion(plan) else { throw AgentToolError(model.statusMessage) }
        case .relink: return try relink(arguments)
        case .refresh: model.refreshLibrary()
        case .backup:
            guard await model.createLibraryBackupNow() else { throw AgentToolError(model.statusMessage) }
        }
        return AgentReply()
    }

    /// 결함 제거 기록을 읽기 전에 복사하면 사본이 그 기록을 잃는다.
    private func framesReadyToCopy(_ arguments: AgentArguments) async throws -> [ScanFrame] {
        let frames = try photos.resolve(arguments)
        for frame in frames {
            guard await model.loadDeferredDefectEdits(frame) else {
                throw AgentToolError("the dust removal of \(AgentPhotoIndex.reference(frame.id)) could not be read")
            }
        }
        return frames
    }

    private func newPhotos(since before: Set<UUID>) -> [AgentJSON] {
        model.frames.filter { !before.contains($0.id) }.map { .string(AgentPhotoIndex.reference($0.id)) }
    }

    private func importFiles(_ arguments: AgentArguments) async throws -> AgentReply {
        let urls = arguments.strings("paths").map(Self.fileURL)
        guard !urls.isEmpty else { throw AgentToolError("paths is required") }
        let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
        guard missing.isEmpty else {
            throw AgentToolError("not found: \(missing.map(\.path).joined(separator: ", "))")
        }
        let before = Set(model.frames.map(\.id))
        let folders = urls.filter(\.hasDirectoryPath)
        let files = urls.filter { !$0.hasDirectoryPath }
        if !folders.isEmpty { await model.importFolders(urls: folders).value }
        if !files.isEmpty { await model.importImagesWithProgress(urls: files) }
        let created = newPhotos(since: before)
        return AgentReply(.compact([
            "imported": AgentJSON(created.count),
            "photos": .array(Array(created.prefix(200))),
            "message": created.isEmpty ? .string(model.statusMessage) : nil,
        ]))
    }

    /// 옮겨진 원본을 다시 잇는다. 사진 한 장이면 새 파일을, 폴더면 옛 폴더와 새 폴더를 받는다.
    private func relink(_ arguments: AgentArguments) throws -> AgentReply {
        guard let target = arguments.strings("paths").first.map(Self.fileURL),
              FileManager.default.fileExists(atPath: target.path) else {
            throw AgentToolError("paths needs the new file or folder")
        }
        let readable: (URL) -> Bool = { FileManager.default.isReadableFile(atPath: $0.path) }
        let plan: SourceRelinkPlan? = if target.hasDirectoryPath {
            SourceRelinkPlanner.folderPlan(
                oldFolderURL: Self.fileURL(try arguments.string("path")), newFolderURL: target,
                sourceURLs: model.frames.map(\.rawScanURL), isReadable: readable
            )
        } else {
            SourceRelinkPlanner.filePlan(
                oldSourceURL: try photos.one(arguments).rawScanURL, newSourceURL: target, isReadable: readable
            )
        }
        guard let plan else { throw AgentToolError("the new file cannot replace this photo") }
        let outcome = model.applySourceRelink(plan)
        guard outcome.frameCount > 0 else { throw AgentToolError("no photo matched; the files differ from the originals") }
        return AgentReply(["relinked": AgentJSON(outcome.frameCount)])
    }

    /// 폴더인지 아닌지까지 채운 파일 주소.
    static func fileURL(_ path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory)
        return URL(fileURLWithPath: expanded, isDirectory: isDirectory.boolValue).standardizedFileURL
    }

    private func folder(_ action: Action, _ arguments: AgentArguments) async throws -> AgentReply {
        switch action {
        case .createFolder:
            let parent = Self.fileURL(try arguments.string("path"))
            guard let folder = model.createLibraryFolder(named: try arguments.string("name"), in: parent) else {
                throw AgentToolError(model.statusMessage)
            }
            return AgentReply(["path": .string(folder.path)])
        case .renameFolder:
            let path = Self.fileURL(try arguments.string("path"))
            try await finished(model.renameLibraryFolder(at: path, to: try arguments.string("name")))
        case .removeFolder:
            let path = Self.fileURL(try arguments.string("path")).path
            guard let folder = model.libraryFolders.first(where: { $0.url.path == path }) else {
                throw AgentToolError("\(path) is not a library folder")
            }
            model.removeLibraryFolder(folder)
            return AgentReply()
        default:
            let folder = Self.fileURL(try arguments.string("folder"))
            guard folder.hasDirectoryPath else { throw AgentToolError("\(folder.path) is not a folder") }
            try await finished(model.moveSourceFiles(for: try photos.resolve(arguments), to: folder))
        }
        return AgentReply(["message": .string(model.statusMessage)])
    }

    private func finished(_ move: Task<Bool, Never>?) async throws {
        guard await move?.value == true else { throw AgentToolError(model.statusMessage) }
    }

    private func collection(_ action: Action, _ arguments: AgentArguments) throws -> AgentReply {
        switch action {
        case .createCollection:
            let ids = arguments["photos"] == nil ? [] : try photos.resolve(arguments).map(\.id)
            let name = try arguments.string("name")
            if arguments["filter"] != nil {
                let definition = try AgentLibraryBrowseTool(model: model, photos: photos).searchDefinition(arguments)
                try require(model.createSmartCollection(named: name, definition: definition) != nil)
            } else {
                try require(model.createManualCollection(named: name, frameIDs: ids) != nil)
            }
        case .saveSearch:
            let definition = try AgentLibraryBrowseTool(model: model, photos: photos).searchDefinition(arguments)
            try require(model.createSavedSearch(named: try arguments.string("name"), definition: definition) != nil)
        case .addToCollection:
            let target = try photos.manualCollection(try arguments.string("collection"))
            try require(model.addFrameIDs(try photos.resolve(arguments).map(\.id), toManualCollection: target.id))
        case .removeFromCollection:
            let target = try photos.manualCollection(try arguments.string("collection"))
            try require(model.removeFrameIDs(
                Set(try photos.resolve(arguments).map(\.id)), fromManualCollection: target.id
            ))
        default:
            let name = try arguments.string("collection")
            let title = action == .renameCollection ? try arguments.string("name") : nil
            if let target = try? photos.manualCollection(name) {
                try require(title.map { model.renameManualCollection(id: target.id, to: $0) }
                    ?? model.deleteManualCollection(id: target.id))
            } else if let target = try? photos.smartCollection(name) {
                try require(title.map { model.renameSmartCollection(id: target.id, to: $0) }
                    ?? model.deleteSmartCollection(id: target.id))
            } else {
                let target = try photos.savedSearch(name)
                try require(title.map { model.renameSavedSearch(id: target.id, to: $0) }
                    ?? model.deleteSavedSearch(id: target.id))
            }
        }
        return AgentReply()
    }

    private func roll(_ action: Action, _ arguments: AgentArguments) throws -> AgentReply {
        if action == .createRoll {
            let film = try arguments.value("film_type", as: FilmType.self) ?? .colorNegative
            let frames = arguments["photos"] == nil ? [] : try photos.resolve(arguments)
            guard let roll = model.createPhysicalRoll(
                name: try arguments.string("name"), filmType: film, activate: arguments.bool("activate") == true
            ) else { throw AgentToolError("the roll could not be created") }
            for frame in frames { try require(model.moveOriginalFrameFamily(containing: frame, toRollID: roll.id)) }
            return AgentReply(["roll": .string(AgentPhotoIndex.reference(roll.id))])
        }
        let roll = try photos.roll(try arguments.string("roll"))
        switch action {
        case .renameRoll: try require(model.renamePhysicalRoll(id: roll.id, name: try arguments.string("name")))
        case .deleteRoll: try require(model.deletePhysicalRoll(id: roll.id))
        case .activateRoll: try require(model.activatePhysicalRoll(id: roll.id))
        case .moveToRoll:
            for frame in try photos.resolve(arguments) {
                try require(model.moveOriginalFrameFamily(containing: frame, toRollID: roll.id))
            }
        case .fillFromRoll:
            return AgentReply(["filled": AgentJSON(model.fillFramesFromRollRecord(rollID: roll.id))])
        default:
            let shot = try shotMetadata(arguments, over: roll.record?.shot)
            let record = RollRecord(
                code: arguments.optionalString("code") ?? roll.record?.code,
                shot: shot,
                notes: arguments.optionalString("notes") ?? roll.record?.notes
            )
            try require(model.updateRollRecord(id: roll.id, record: record.isEmpty ? nil : record))
        }
        return AgentReply()
    }

    private func rate(_ arguments: AgentArguments) throws {
        let rating = try arguments.int("rating", in: 0...5)
        let flag = try arguments.value("flag", as: FramePickState.self)
        guard rating != nil || flag != nil else { throw AgentToolError("rating or flag is required") }
        for frame in try photos.resolve(arguments) {
            if let rating { frame.setRating(rating) }
            if let flag { frame.pickState = flag }
        }
    }

    private func metadata(_ arguments: AgentArguments) throws {
        let frames = try photos.resolve(arguments)
        for frame in frames {
            var draft = AppMetadataOverlayDraft(frame.appMetadataOverlay)
            if let title = arguments["title"]?.stringValue { draft.title = title }
            if let caption = arguments["caption"]?.stringValue { draft.caption = caption }
            if let copyright = arguments["copyright"]?.stringValue { draft.copyright = copyright }
            if arguments["keywords"] != nil { draft.keywords = arguments.strings("keywords").joined(separator: ", ") }
            if arguments["shot"] != nil {
                draft.shot = FilmShotDraft(try shotMetadata(arguments, over: frame.appMetadataOverlay?.filmShot))
            }
            try require(model.applyAppMetadataOverlay(draft, to: [frame]))
        }
    }

    private func shotMetadata(_ arguments: AgentArguments, over current: FilmShotMetadata?) throws -> FilmShotMetadata? {
        guard let change = arguments["shot"] else { return current }
        let base = try AgentJSON.encoding(current ?? FilmShotMetadata())
        do { return try base.merging(change).decoded(as: FilmShotMetadata.self) } catch {
            throw AgentToolError("shot is not valid; use cameraMake, cameraModel, lensModel, filmStock, isoSpeed, exposureTimeSeconds, fNumber, focalLengthMM")
        }
    }

    private func require(_ succeeded: Bool) throws {
        guard succeeded else { throw AgentToolError("the change was not accepted") }
    }
}
