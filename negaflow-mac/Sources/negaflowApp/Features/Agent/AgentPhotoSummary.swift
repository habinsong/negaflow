import Chromabase
import Foundation

/// 목록 한 줄에 담는 사진 정보. 기본값인 칸은 빼서 짧게 만든다.
@MainActor
struct AgentPhotoSummary {
    let model: AppModel

    func brief(_ photo: ScanFrame) -> AgentJSON {
        .compact([
            "id": .string(AgentPhotoIndex.reference(photo.id)),
            "name": .string(photo.displayName),
            "flag": photo.pickState == .unflagged ? nil : .string(photo.pickState.rawValue),
            "rating": photo.rating == 0 ? nil : AgentJSON(photo.rating),
            "process": .string(DevelopmentProcess(photo).agentName),
            "target": photo.params.developTarget == .main ? nil : .string(photo.params.developTarget.rawValue),
            "copy": photo.isVirtualCopy ? true : nil,
            "preview": photo.isPreviewScan ? true : nil,
            "ir": photo.infraredScanURL == nil ? nil : true,
        ])
    }

    func detail(_ photo: ScanFrame) -> AgentJSON {
        let overlay = photo.appMetadataOverlay
        let roll = model.rolls.first { $0.frameIDs.contains(photo.id) }
        return brief(photo).merging(.compact([
            "file": .string(photo.rawScanURL.path),
            "available": .bool(model.isSourceAvailable(photo)),
            "pixels": photo.sourcePixelWidth.flatMap { width in
                photo.sourcePixelHeight.map { [AgentJSON(width), AgentJSON($0)] }
            },
            "dpi": photo.sourceResolutionDPI.map { AgentJSON($0) },
            "bits": photo.sourceBitDepth.map { AgentJSON($0) },
            "title": AgentJSON(overlay?.title),
            "caption": AgentJSON(overlay?.caption),
            "keywords": overlay.flatMap { $0.keywords.isEmpty ? nil : .array($0.keywords.map(AgentJSON.string)) },
            "copyright": AgentJSON(overlay?.copyright),
            "shot": overlay?.filmShot.flatMap { try? AgentJSON.encoding($0) },
            "roll": AgentJSON(roll?.name),
            "collections": collections(of: photo),
            "defect_layers": photo.defectEdits.isEmpty ? nil : AgentJSON(photo.defectEdits.count),
            "busy": photo.isDeveloping || photo.isRemovingDefects ? true : nil,
        ]))
    }

    private func collections(of photo: ScanFrame) -> AgentJSON? {
        let names = model.manualCollections.filter { $0.frameIDs.contains(photo.id) }.map(\.name)
        return names.isEmpty ? nil : .array(names.map(AgentJSON.string))
    }
}

extension DevelopmentProcess {
    @MainActor
    init(_ photo: ScanFrame) {
        self = DevelopmentProcess(filmType: photo.filmType, isDigitalSource: photo.params.isDigitalSource == true)
    }
}
