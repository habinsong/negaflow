import Chromabase
import Foundation

/// 자동 보정, 스포이드, 복사·붙여넣기, 스냅샷, 사용자 프리셋, 초기화.
@MainActor
struct AgentDevelopActionTool: AgentTool {
    let name = "develop_action"
    let model: AppModel
    let photos: AgentPhotoIndex

    private enum Action: String, CaseIterable {
        case autoTone = "auto_tone", autoWhiteBalance = "auto_white_balance"
        case clearAutoTone = "clear_auto_tone", clearAutoWhiteBalance = "clear_auto_white_balance"
        case pickNeutral = "pick_neutral", pickFilmBase = "pick_film_base"
        case copySettings = "copy_settings"
        case saveSnapshot = "save_snapshot", applySnapshot = "apply_snapshot"
        case savePreset = "save_preset", applyPreset = "apply_preset", deletePreset = "delete_preset"
        case calibrateRoll = "calibrate_roll", render, reset
    }

    private enum Scope: String, CaseIterable { case base, tone, color, detail, geometry }

    func effect(of arguments: AgentArguments) -> AgentToolEffect {
        arguments.optionalString("action") == Action.deletePreset.rawValue ? .risky : .change
    }

    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] {
        guard arguments["photos"] != nil else { return [] }
        return try photos.resolve(arguments)
    }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        guard let action = try arguments.value("action", as: Action.self) else {
            throw AgentToolError("action is required")
        }
        if action == .deletePreset {
            model.deleteUserDevelopPreset(try preset(arguments))
            return AgentReply()
        }
        let frames = try photos.resolve(arguments)
        switch action {
        case .autoTone: for frame in frames { await model.autoTone(frame).value }
        case .autoWhiteBalance: for frame in frames { await model.autoWhiteBalance(frame).value }
        case .clearAutoTone: frames.forEach(model.resetAutoTone)
        case .clearAutoWhiteBalance: frames.forEach(model.resetAutoWhiteBalance)
        case .pickNeutral, .pickFilmBase:
            let frame = try photos.one(arguments, key: "photos")
            guard let point = try arguments.point("point") else { throw AgentToolError("point is required") }
            guard let base = frame.imageTransform.sourceUnit(
                atDisplayUnit: point, baseSize: model.sourcePixelSize(for: frame)
            ) else { throw AgentToolError("point is outside the photo") }
            let before = frame.params
            if action == .pickNeutral { model.pickNeutralWhiteBalance(at: base, frame: frame) }
            else { model.pickFilmBase(at: base, frame: frame) }
            // 고른 점은 원본에서 잰 뒤 값이 바뀐다. 이미 그 값이면 바뀌지 않으므로 오래 붙들지 않는다.
            let deadline = ContinuousClock.now + .seconds(8)
            while frame.params == before, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        case .copySettings: try await copySettings(arguments, to: frames)
        case .saveSnapshot: frames.forEach { _ = model.saveSnapshot(for: $0) }
        case .applySnapshot:
            let name = try arguments.string("name")
            for frame in frames {
                guard let snapshot = frame.developSnapshots.last(where: { $0.name == name }) else {
                    throw AgentToolError("\(AgentPhotoIndex.reference(frame.id)) has no snapshot \(name)")
                }
                model.applySnapshot(snapshot, to: frame)
            }
        case .savePreset:
            let frame = try photos.one(arguments, key: "photos")
            guard model.saveUserDevelopPreset(from: frame, name: try arguments.string("name")) != nil else {
                throw AgentToolError(model.statusMessage)
            }
        case .applyPreset:
            let preset = try self.preset(arguments)
            model.applyTransferredSettings(to: frames) { $0.applyUserDevelopPreset(preset, presets: model.presets) }
            await AgentRendering(model: model).render(frames)
        case .calibrateRoll: frames.forEach(model.calibrateChannelRange)
        case .render: await AgentRendering(model: model).render(frames)
        case .reset:
            let neutral = model.presets.first { $0.id == "neutral" }
            for frame in frames { model.resetAllDevelopAdjustments(frame, neutralPreset: neutral) }
        case .deletePreset: break
        }
        switch action {
        case .clearAutoTone, .clearAutoWhiteBalance, .pickNeutral, .pickFilmBase, .applySnapshot, .calibrateRoll, .reset:
            await AgentRendering(model: model).render(frames)
        default: break
        }
        return AgentReply(.compact([
            "photos": AgentJSON(frames.count),
            "settings": frames.count == 1 ? AgentDevelopFields.changes(frames[0].params) : nil,
        ]))
    }

    private func preset(_ arguments: AgentArguments) throws -> DevelopUserPreset {
        try photos.match(
            try arguments.string("name"), in: model.userDevelopPresets, id: \.id, title: \.name, kind: "preset"
        )
    }

    private func copySettings(_ arguments: AgentArguments, to frames: [ScanFrame]) async throws {
        let snapshot = try photos.one(arguments, key: "from").developSettingsSnapshot
        let names = arguments.strings("scope")
        var scope = DevelopSettingsPasteScope.all
        if !names.isEmpty {
            let chosen = try Set(names.map { name in
                guard let value = Scope(rawValue: name) else {
                    throw AgentToolError("scope is \(Scope.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                return value
            })
            scope = DevelopSettingsPasteScope(
                base: chosen.contains(.base), tone: chosen.contains(.tone), color: chosen.contains(.color),
                detail: chosen.contains(.detail), geometry: chosen.contains(.geometry)
            )
        }
        model.applyTransferredSettings(to: frames) { $0.applyDevelopSettingsSnapshot(snapshot, scope: scope) }
        await AgentRendering(model: model).render(frames)
    }
}
