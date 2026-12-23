import AppKit
import Foundation
import ImageIO

struct SourceRelinkPlan: Equatable, Sendable {
    struct Mapping: Equatable, Sendable {
        let oldSourceURL: URL
        let newSourceURL: URL
    }

    let mappings: [Mapping]
    let companionMappings: [Mapping]
    let unresolvedSourceURLs: [URL]
    let oldFolderURL: URL?
    let newFolderURL: URL?

    init(
        mappings: [Mapping],
        companionMappings: [Mapping] = [],
        unresolvedSourceURLs: [URL] = [],
        oldFolderURL: URL? = nil,
        newFolderURL: URL? = nil
    ) {
        self.mappings = mappings
        self.companionMappings = companionMappings
        self.unresolvedSourceURLs = unresolvedSourceURLs
        self.oldFolderURL = oldFolderURL
        self.newFolderURL = newFolderURL
    }

    var isComplete: Bool { unresolvedSourceURLs.isEmpty }
}

enum SourceRelinkPlanner {
    static func filePlan(
        oldSourceURL: URL,
        newSourceURL: URL,
        isReadable: (URL) -> Bool
    ) -> SourceRelinkPlan? {
        let candidate = newSourceURL.standardizedFileURL
        guard isReadable(candidate) else { return nil }
        return SourceRelinkPlan(mappings: [
            .init(oldSourceURL: oldSourceURL.standardizedFileURL, newSourceURL: candidate)
        ])
    }

    static func folderPlan(
        oldFolderURL: URL,
        newFolderURL: URL,
        sourceURLs: [URL],
        isReadable: (URL) -> Bool
    ) -> SourceRelinkPlan {
        let oldRoot = oldFolderURL.standardizedFileURL
        let newRoot = newFolderURL.standardizedFileURL
        let uniqueSources = Dictionary(
            grouping: sourceURLs.map(\.standardizedFileURL),
            by: { $0.path }
        )
        .values
        .compactMap(\.first)
        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        var mappings: [SourceRelinkPlan.Mapping] = []
        var unresolved: [URL] = []
        for source in uniqueSources {
            guard let relativeComponents = relativeComponents(of: source, under: oldRoot) else {
                continue
            }
            let candidate = relativeComponents.reduce(newRoot) {
                $0.appendingPathComponent($1, isDirectory: false)
            }
            if isReadable(candidate) {
                mappings.append(.init(oldSourceURL: source, newSourceURL: candidate))
            } else {
                unresolved.append(source)
            }
        }

        return SourceRelinkPlan(
            mappings: mappings,
            unresolvedSourceURLs: unresolved,
            oldFolderURL: oldRoot,
            newFolderURL: newRoot
        )
    }

    static func relocatedCompanionURL(
        _ url: URL?,
        using plan: SourceRelinkPlan,
        fileExists: (URL) -> Bool
    ) -> URL? {
        guard let url else { return nil }
        let standardized = url.standardizedFileURL
        if let direct = plan.companionMappings.first(where: {
            $0.oldSourceURL.standardizedFileURL == standardized
        }) {
            let candidate = direct.newSourceURL.standardizedFileURL
            return fileExists(candidate) ? candidate : url
        }
        guard
              let oldRoot = plan.oldFolderURL,
              let newRoot = plan.newFolderURL,
              let relativeComponents = relativeComponents(of: url, under: oldRoot) else {
            return url
        }
        let candidate = relativeComponents.reduce(newRoot) {
            $0.appendingPathComponent($1, isDirectory: false)
        }
        return fileExists(candidate) ? candidate : url
    }

    /// 원본을 옮길 때 IR 도 같은 폴더로 함께 옮겼으면 그 새 자리. 옛 자리에 그대로 있거나 새
    /// 폴더에 없으면 없다.
    static func movedCompanionMapping(
        _ companionURL: URL?,
        besideMovedSource sourceURL: URL,
        fileExists: (URL) -> Bool
    ) -> SourceRelinkPlan.Mapping? {
        guard let companionURL, !fileExists(companionURL) else { return nil }
        let candidate = sourceURL.deletingLastPathComponent()
            .appendingPathComponent(companionURL.lastPathComponent, isDirectory: false)
        guard fileExists(candidate) else { return nil }
        return .init(oldSourceURL: companionURL, newSourceURL: candidate)
    }

    private static func relativeComponents(of url: URL, under root: URL) -> [String]? {
        let rootComponents = root.standardizedFileURL.pathComponents
        let sourceComponents = url.standardizedFileURL.pathComponents
        guard sourceComponents.count > rootComponents.count,
              Array(sourceComponents.prefix(rootComponents.count)) == rootComponents else {
            return nil
        }
        return Array(sourceComponents.dropFirst(rootComponents.count))
    }
}
