import Chromabase
import Foundation

/// 사진의 현재 현상 설정. 기본값은 빼고 준다.
@MainActor
struct AgentDevelopGetTool: AgentTool {
    let name = "develop_get"
    let model: AppModel
    let photos: AgentPhotoIndex

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .read }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let frames = try photos.resolve(arguments)
        guard frames.count <= 40 else { throw AgentToolError("ask for at most 40 photos at once") }
        return AgentReply(.array(frames.map { settings($0, full: frames.count == 1) }))
    }

    func settings(_ photo: ScanFrame, full: Bool) -> AgentJSON {
        let params = photo.params
        return .compact([
            "id": .string(AgentPhotoIndex.reference(photo.id)),
            "process": .string(DevelopmentProcess(photo).agentName),
            "target": .string(params.developTarget.rawValue),
            "profile": AgentJSON(params.scannerProfileID),
            "look": photo.preset.flatMap { $0.id == "neutral" ? nil : .string($0.id) },
            "film_look": params.filmEmulation == .none ? nil : .string(params.filmEmulation.rawValue),
            "input_gamma": params.inputGamma.value.map(AgentJSON.number),
            "film_base": .compact([
                "mode": .string(params.baseEstimationMode.rawValue),
                "film_stock": AgentJSON(params.filmStockDminID),
                "light_source": AgentJSON(params.lightSourceProfileID),
            ]),
            "settings": AgentDevelopFields.changes(params),
            "transform": AgentTransformTool.describe(photo.imageTransform),
            "local_adjustments": params.localDodgeBurn.isEmpty ? nil
                : full ? .array(params.localDodgeBurn.map(AgentLocalAdjustTool.describe))
                : AgentJSON(params.localDodgeBurn.count),
            "defect_layers": full && !photo.defectEdits.isEmpty
                ? .array(photo.defectEdits.map(AgentGrainMendTool.describe)) : nil,
            "snapshots": full && !photo.developSnapshots.isEmpty
                ? .array(photo.developSnapshots.map { .string($0.name) }) : nil,
        ])
    }
}
