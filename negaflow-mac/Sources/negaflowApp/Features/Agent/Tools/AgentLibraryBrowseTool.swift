import Chromabase
import Foundation

/// 폴더·컬렉션·롤 목록과 사진 검색.
@MainActor
struct AgentLibraryBrowseTool: AgentTool {
    let name = "library_browse"
    let model: AppModel
    let photos: AgentPhotoIndex

    static let pageSize = 60
    static let maximumPageSize = 200

    private enum Subject: String, CaseIterable { case photos, photo, folders, collections, rolls, stacks, presets, duplicates }

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .read }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        switch try arguments.value("list", as: Subject.self) ?? .photos {
        case .photos: return AgentReply(try list(arguments))
        case .photo:
            let summary = AgentPhotoSummary(model: model)
            return AgentReply(.array(try photos.resolve(arguments).prefix(20).map(summary.detail)))
        case .folders: return AgentReply(folders)
        case .collections: return AgentReply(collections)
        case .rolls: return AgentReply(.array(model.rolls.map(roll)))
        case .stacks:
            return AgentReply(.array(model.stackStore.stacks.map { stack in
                ["id": .string(AgentPhotoIndex.reference(stack.id)),
                 "photos": .array(stack.frameIDs.map { .string(AgentPhotoIndex.reference($0)) })]
            }))
        case .presets: return AgentReply(presets)
        case .duplicates: return AgentReply(try await duplicates(arguments))
        }
    }

    private func list(_ arguments: AgentArguments) throws -> AgentJSON {
        let limit = try arguments.int("limit", in: 1...Self.maximumPageSize) ?? Self.pageSize
        let offset = try arguments.int("offset", in: 0...Int.max) ?? 0
        let source = arguments["in"] == nil ? nil : try photos.resolve(arguments, key: "in").map(\.id)
        let definition = try searchDefinition(arguments)
        let projection = model.makeLibraryBrowserProjection(
            sourceFrameIDs: source, query: definition.query, sort: definition.sort
        )
        guard projection.queryWasValid else { throw AgentToolError("filter is not valid") }
        let framesByID = model.uniqueLibraryFramesByID()
        let page = projection.orderedFrameIDs.dropFirst(offset).prefix(limit)
        let summary = AgentPhotoSummary(model: model)
        return .compact([
            "total": AgentJSON(projection.matchedCount),
            "photos": .array(page.compactMap { framesByID[$0] }.map(summary.brief)),
            "next_offset": offset + page.count < projection.orderedFrameIDs.count
                ? AgentJSON(offset + page.count) : nil,
        ])
    }

    /// 파일 내용이 똑같은 사진 묶음. 가상 사본은 원본을 함께 쓰므로 뺀다.
    private func duplicates(_ arguments: AgentArguments) async throws -> AgentJSON {
        let frames = arguments["in"] == nil ? model.frames : try photos.resolve(arguments, key: "in")
        let report = try await LibraryDuplicateCandidateScanner.scan(frames.filter { !$0.isVirtualCopy }.map {
            LibraryDuplicateCandidateInput(frameID: $0.id, sourceURL: $0.rawScanURL)
        })
        return .array(report.groups.map { group in
            ["bytes": AgentJSON(group.fileSizeBytes), "photos": .array(group.members.map { member in
                ["id": .string(AgentPhotoIndex.reference(member.frameID)), "file": .string(member.sourceURL.path)]
            })]
        })
    }

    func searchDefinition(_ arguments: AgentArguments) throws -> LibrarySearchDefinition {
        if let name = arguments.optionalString("saved_search") {
            return try photos.searchDefinition(photos.savedSearch(name).definition)
        }
        if let name = arguments.optionalString("smart_collection") {
            return try photos.searchDefinition(photos.smartCollection(name).definition)
        }
        let key = try arguments.value("sort", as: LibrarySortKey.self) ?? .inputOrder
        return LibrarySearchDefinition(
            query: try AgentLibraryFilter(photos: photos).query(arguments),
            sort: LibrarySortDescriptor(key: key, ascending: arguments.bool("descending") != true)
        )
    }

    private var folders: AgentJSON {
        var counts: [String: Int] = [:]
        for photo in model.frames where !photo.isPreviewScan { counts[photo.sourceFolderPath, default: 0] += 1 }
        let registered = Set(model.libraryFolders.map(\.url.path))
        return .array(Set(counts.keys).union(registered).sorted().map { path in
            .compact([
                "path": .string(path),
                "photos": AgentJSON(counts[path] ?? 0),
                "registered": registered.contains(path) ? true : nil,
            ])
        })
    }

    private var collections: AgentJSON {
        func item(_ id: UUID, _ name: String, _ kind: String, _ count: Int?) -> AgentJSON {
            .compact(["id": .string(AgentPhotoIndex.reference(id)), "name": .string(name),
                      "kind": .string(kind), "photos": count.map { AgentJSON($0) }])
        }
        return .array(
            model.manualCollections.map { item($0.id, $0.name, "manual", $0.frameIDs.count) }
                + model.smartCollections.map { item($0.id, $0.name, "smart", nil) }
                + model.savedSearches.map { item($0.id, $0.name, "saved_search", nil) }
        )
    }

    private func roll(_ roll: LibraryRoll) -> AgentJSON {
        .compact([
            "id": .string(AgentPhotoIndex.reference(roll.id)),
            "name": AgentJSON(roll.name),
            "kind": .string(roll.kind.rawValue),
            "film": AgentJSON(roll.filmType?.rawValue),
            "photos": AgentJSON(roll.frameIDs.count),
            "record": roll.record.flatMap { try? AgentJSON.encoding($0) },
            "active": model.rollStore.activeRollID == roll.id ? true : nil,
        ])
    }

    private var presets: AgentJSON {
        [
            "looks": .array(model.presets.map { ["id": .string($0.id), "name": .string($0.name)] }),
            "user_presets": .array(model.userDevelopPresets.map {
                ["id": .string(AgentPhotoIndex.reference($0.id)), "name": .string($0.name)]
            }),
            "export_recipes": .array(model.exportRecipes.map {
                ["id": .string(AgentPhotoIndex.reference($0.id)), "name": .string($0.name)]
            }),
            "print_templates": .array(model.printLayoutTemplateStore.templates.map {
                ["id": .string(AgentPhotoIndex.reference($0.id)), "name": .string($0.name)]
            }),
        ]
    }
}
