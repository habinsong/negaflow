import Foundation

/// 도구 호출이 앱에 남기는 결과의 무게. 권한 확인이 이 값으로 갈린다.
enum AgentToolEffect: Equatable, Sendable {
    case read
    case change
    /// 되돌리기로 원래대로 만들 수 없지만 사진은 그대로인 일.
    case risky
    /// 원본 파일을 움직이거나 사진의 보정을 잃는 일.
    case destructive
}

@MainActor
protocol AgentTool {
    var name: String { get }
    func effect(of arguments: AgentArguments) -> AgentToolEffect
    /// 이 호출이 바꿀 사진. 차례 되돌리기가 직전 값을 적어 둔다.
    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame]
    /// 되돌리기로 전 값을 살릴 수 있는 일인지. 아니면 그 차례에 되돌리기를 보이지 않는다.
    func canRevert(_ arguments: AgentArguments) -> Bool
    /// 확인창에 동작 이름과 함께 보일 대상. 동작 이름은 화면이 언어에 맞춰 쓴다.
    func approvalDetail(_ arguments: AgentArguments) -> String
    func run(_ arguments: AgentArguments) async throws -> AgentReply
}

/// 오래 기다리는 동안 진행을 알리는 도구.
@MainActor
protocol AgentReportingTool: AgentTool {
    /// `report` 는 기다리는 동안 바뀐 진행을 받는다. 끝나면 빈 값이 온다.
    func run(_ arguments: AgentArguments, report: (AgentJSON) -> Void) async throws -> AgentReply
}

extension AgentReportingTool {
    func run(_ arguments: AgentArguments) async throws -> AgentReply { try await run(arguments) { _ in } }
}

extension AgentTool {
    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] { [] }
    func canRevert(_ arguments: AgentArguments) -> Bool { true }

    func approvalDetail(_ arguments: AgentArguments) -> String {
        let named = ["name", "path", "recipe", "template"].compactMap { arguments.optionalString($0) }
        let photos = ((try? affectedPhotos(arguments)) ?? []).map(\.displayName)
        return (named + [Self.list(photos)]).compactMap { $0 }.joined(separator: "\n")
    }

    static func list(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " … (\(names.count))" : "")
    }
}

@MainActor
struct AgentToolRouter {
    private let tools: [String: any AgentTool]

    init(model: AppModel) {
        let photos = AgentPhotoIndex(model: model)
        let run = AgentExportRun(model: model)
        let scan = AgentScanRun(model: model)
        let all: [any AgentTool] = [
            AgentAppTool(model: model, photos: photos),
            AgentLibraryBrowseTool(model: model, photos: photos),
            AgentLibraryEditTool(model: model, photos: photos),
            AgentPhotoViewTool(model: model, photos: photos),
            AgentDevelopOptionsTool(model: model),
            AgentDevelopGetTool(model: model, photos: photos),
            AgentDevelopSetTool(model: model, photos: photos),
            AgentDevelopActionTool(model: model, photos: photos),
            AgentTransformTool(model: model, photos: photos),
            AgentLocalAdjustTool(model: model, photos: photos),
            AgentGrainMendTool(model: model, photos: photos),
            AgentExportTool(model: model, photos: photos, run: run),
            AgentPrintTool(model: model, photos: photos, run: run),
            AgentScanTool(model: model, photos: photos, scan: scan),
            AgentJobTool(model: model, run: run, scan: scan),
        ]
        tools = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    }

    func tool(named name: String) -> (any AgentTool)? { tools[name] }
    var names: Set<String> { Set(tools.keys) }
}
