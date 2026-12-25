import Foundation

/// 사진을 짧은 이름으로 부른다. UUID 전체는 스무 토큰이 넘어, 목록이 길면 그것만으로 문맥을 먹는다.
@MainActor
struct AgentPhotoIndex {
    static let referenceLength = 8
    let model: AppModel

    static func reference(_ id: UUID) -> String {
        String(id.uuidString.lowercased().prefix(referenceLength))
    }

    func resolve(_ arguments: AgentArguments, key: String = "photos") throws -> [ScanFrame] {
        let names = arguments.strings(key)
        guard !names.isEmpty else { throw AgentToolError("\(key) is required") }
        return try resolve(names)
    }

    func one(_ arguments: AgentArguments, key: String = "photo") throws -> ScanFrame {
        let names = arguments.strings(key) + (key == "photo" ? arguments.strings("photos") : [])
        guard !names.isEmpty else { throw AgentToolError("\(key) is required") }
        let photos = try resolve(names)
        guard photos.count == 1 else { throw AgentToolError("\(key) must be exactly one photo") }
        return photos[0]
    }

    /// 사진 이름, `selected`, `all`, `shown`, `shown:<자리>`, `folder:<경로>`, `collection:<이름>`, `roll:<이름>` 을 섞어 받는다.
    func resolve(_ names: [String]) throws -> [ScanFrame] {
        var seen = Set<UUID>()
        var result: [ScanFrame] = []
        for name in names {
            let photos = try expand(name)
            for photo in photos where seen.insert(photo.id).inserted { result.append(photo) }
        }
        guard !result.isEmpty else { throw AgentToolError("no photos match \(names.joined(separator: ", "))") }
        return result
    }

    private func expand(_ name: String) throws -> [ScanFrame] {
        switch name {
        case "selected": return model.actionableSelectedFrames
        case "all": return model.frames.filter { !$0.isPreviewScan }
        case "shown": return shown
        default: break
        }
        if let places = value(of: name, prefix: "shown:") { return try shown(at: places) }
        if let folder = value(of: name, prefix: "folder:") { return inFolder(folder) }
        if let collection = value(of: name, prefix: "collection:") {
            return try inCollection(collection)
        }
        if let roll = value(of: name, prefix: "roll:") { return ordered(try self.roll(roll).frameIDs) }
        let key = name.lowercased()
        guard key.count >= 6 else { throw AgentToolError("unknown photo \(name)") }
        let matches = model.frames.filter { $0.id.uuidString.lowercased().hasPrefix(key) }
        guard let match = matches.first else { throw AgentToolError("unknown photo \(name)") }
        guard matches.count == 1 else { throw AgentToolError("photo \(name) is ambiguous; use the full id \(match.id)") }
        return [match]
    }

    /// 화면에 보이는 차례의 사진. 폴더로 묶어 보는 중이면 열려 있는 사진의 폴더다.
    var shown: [ScanFrame] {
        let photos = ordered(model.interactionFrameIDs).filter { !$0.isPreviewScan }
        return photos.isEmpty ? model.frames.filter { !$0.isPreviewScan } : photos
    }

    /// `2` 는 두 번째, `1..3` 은 앞의 세 장, `-1` 은 마지막 사진이다.
    private func shown(at places: String) throws -> [ScanFrame] {
        let photos = shown
        let ends = places.components(separatedBy: "..").map { Int($0) }
        guard ends.count <= 2, let from = ends[0], let to = ends[ends.count - 1], from != 0, to != 0 else {
            throw AgentToolError("unknown place \(places); write shown:2, shown:1..3 or shown:-1")
        }
        let first = max(1, from < 0 ? photos.count + from + 1 : from)
        let last = min(photos.count, to < 0 ? photos.count + to + 1 : to)
        guard first <= last else { throw AgentToolError("no photo at place \(places); \(photos.count) are shown") }
        return Array(photos[(first - 1)..<last])
    }

    private func value(of name: String, prefix: String) -> String? {
        name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : nil
    }

    func inFolder(_ path: String) -> [ScanFrame] {
        let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        return model.frames.filter {
            guard !$0.isPreviewScan else { return false }
            let folder = $0.sourceFolderPath
            return folder == root || folder.hasPrefix(root + "/")
        }
    }

    private func ordered(_ ids: [UUID]) -> [ScanFrame] {
        let framesByID = model.uniqueLibraryFramesByID()
        return ids.compactMap { framesByID[$0] }
    }

    /// 사용자는 직접 담은 컬렉션과 스마트 컬렉션, 저장한 검색을 모두 "컬렉션"이라 부른다.
    private func inCollection(_ name: String) throws -> [ScanFrame] {
        enum Source { case photos([UUID]), search(LibraryStoredSearchEnvelope) }
        let all: [(id: UUID, name: String, source: Source)] =
            model.manualCollections.map { ($0.id, $0.name, .photos($0.frameIDs)) }
            + model.smartCollections.map { ($0.id, $0.name, .search($0.definition)) }
            + model.savedSearches.map { ($0.id, $0.name, .search($0.definition)) }
        switch try match(name, in: all, id: \.id, title: \.name, kind: "collection").source {
        case .photos(let ids): return ordered(ids)
        case .search(let envelope):
            let definition = try searchDefinition(envelope)
            let found = model.makeLibraryBrowserProjection(
                sourceFrameIDs: nil, query: definition.query, sort: definition.sort
            )
            return ordered(found.orderedFrameIDs).filter { !$0.isPreviewScan }
        }
    }

    func searchDefinition(_ envelope: LibraryStoredSearchEnvelope) throws -> LibrarySearchDefinition {
        guard let definition = envelope.decodedDefinition() else { throw AgentToolError("this search cannot be read") }
        return definition
    }

    func manualCollection(_ name: String) throws -> LibraryManualCollection {
        try match(name, in: model.manualCollections, id: \.id, title: \.name, kind: "collection")
    }

    func smartCollection(_ name: String) throws -> LibrarySmartCollection {
        try match(name, in: model.smartCollections, id: \.id, title: \.name, kind: "smart collection")
    }

    func savedSearch(_ name: String) throws -> LibrarySavedSearch {
        try match(name, in: model.savedSearches, id: \.id, title: \.name, kind: "saved search")
    }

    func roll(_ name: String) throws -> LibraryRoll {
        try match(name, in: model.rolls, id: \.id, title: { $0.name ?? "" }, kind: "roll")
    }

    func match<Item>(
        _ name: String, in items: [Item], id: (Item) -> UUID, title: (Item) -> String, kind: String
    ) throws -> Item {
        if let exact = items.first(where: { title($0) == name }) { return exact }
        let key = name.lowercased()
        let matches = items.filter {
            title($0).lowercased() == key || (key.count >= 6 && id($0).uuidString.lowercased().hasPrefix(key))
        }
        guard let match = matches.first else { throw AgentToolError("unknown \(kind) \(name)") }
        guard matches.count == 1 else { throw AgentToolError("\(kind) \(name) is ambiguous; use its id") }
        return match
    }
}
