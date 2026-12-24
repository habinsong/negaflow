import Chromabase
import Foundation

/// 사진 여러 장에 현상 설정을 한 번에 적용한다. 되돌리기 한 단계로 묶인다.
@MainActor
struct AgentDevelopSetTool: AgentTool {
    let name = "develop_set"
    let model: AppModel
    let photos: AgentPhotoIndex

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .change }
    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] { try photos.resolve(arguments) }

    private struct Change {
        var process: DevelopmentProcess?
        var target: DevelopTarget?
        var profile: ScannerProfile?
        var clearsProfile = false
        var look: LookPreset?
        var filmLook: FilmEmulation?
        var filmStock: String?
        var clearsFilmStock = false
        var lightSource: String?
        var baseMode: DevelopParameters.BaseMode?
        var settings: AgentJSON?
        var offsets: [String: Double] = [:]
    }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let frames = try photos.resolve(arguments).filter { model.ownsFrame($0) }
        let change = try change(arguments)
        // 한 장이라도 값이 맞지 않으면 아무것도 바꾸지 않는다. 먼저 모두 계산하고 나서 넣는다.
        var results: [UUID: DevelopParameters] = [:]
        for frame in frames { results[frame.id] = try result(of: change, on: frame) }

        model.applyTransferredSettings(to: frames) { frame in
            guard let params = results[frame.id] else { return }
            if let look = change.look { frame.preset = look }
            frame.filmType = params.filmType
            frame.updateParams { $0 = params }
        }
        if let active = model.selectedFrame, results[active.id] != nil {
            model.filmType = active.filmType
            model.isDigitalSource = active.params.isDigitalSource == true
            model.developTarget = active.params.developTarget
            model.scannerProfileID = active.params.scannerProfileID
        }
        if let gamma = arguments["input_gamma"] { try await setInputGamma(gamma, on: frames) }

        let isQueued = await AgentRendering(model: model).render(frames)
        return AgentReply(.compact([
            "photos": AgentJSON(frames.count),
            "rendering": isQueued ? true : nil,
            "settings": frames.count == 1 ? AgentDevelopFields.changes(frames[0].params) : nil,
        ]))
    }

    private func change(_ arguments: AgentArguments) throws -> Change {
        var change = Change()
        change.process = try arguments.optionalString("process").map(DevelopmentProcess.init(agentName:))
        change.target = try arguments.value("target", as: DevelopTarget.self)
        if let id = arguments.optionalString("profile") {
            if id == "none" { change.clearsProfile = true } else {
                guard let profile = model.scannerProfiles.first(where: { $0.id == id }) else {
                    throw AgentToolError("unknown profile \(id); see develop_options topics profiles")
                }
                change.profile = profile
            }
        }
        if let id = arguments.optionalString("look") {
            guard let look = model.presets.first(where: { $0.id == id || $0.name == id }) else {
                throw AgentToolError("unknown look \(id); see develop_options topics looks")
            }
            change.look = look
        }
        change.filmLook = try arguments.value("film_look", as: FilmEmulation.self)
        if let id = arguments.optionalString("film_stock") {
            if id == "none" { change.clearsFilmStock = true } else {
                guard FilmStockDminRegistry.find(id) != nil else {
                    throw AgentToolError("unknown film_stock \(id); see develop_options topics film_stocks")
                }
                change.filmStock = id
            }
        }
        if let id = arguments.optionalString("light_source") {
            guard LightSourceProfileRegistry.find(id) != nil else {
                throw AgentToolError("unknown light_source \(id); see develop_options topics light_sources")
            }
            change.lightSource = id
        }
        if let mode = arguments.optionalString("film_base") {
            guard let value = DevelopParameters.BaseMode(rawValue: mode) else {
                throw AgentToolError("film_base must be auto, manual or preset")
            }
            change.baseMode = value
        }
        change.settings = try arguments["set"].map(AgentDevelopFields.validated)
        for (key, value) in arguments["adjust"]?.objectValue ?? [:] {
            guard AgentDevelopFields.ranges[key] != nil, let number = value.doubleValue, number.isFinite else {
                throw AgentToolError("adjust.\(key) is not a numeric setting")
            }
            change.offsets[key] = number
        }
        return change
    }

    private func result(of change: Change, on frame: ScanFrame) throws -> DevelopParameters {
        var params = frame.params
        if let process = change.process {
            params.filmType = process.filmType
            params.isDigitalSource = process.isDigitalSource ? true : nil
        }
        if let target = change.target { params.developTarget = target }
        if let profile = change.profile { params.scannerProfileID = profile.id }
        params.scannerProfileID = change.clearsProfile ? nil : compatibleProfile(params)
        if let profile = change.profile, params.scannerProfileID != profile.id {
            throw AgentToolError(
                "profile \(profile.id) does not match target \(params.developTarget.rawValue) and this process"
            )
        }
        if let film = change.filmLook { params.filmEmulation = film }
        if let stock = change.filmStock {
            params.filmStockDminID = stock
            params.baseEstimationMode = .preset
        } else if change.clearsFilmStock {
            params.filmStockDminID = nil
            if params.baseEstimationMode == .preset { params.baseEstimationMode = .auto }
        }
        if let light = change.lightSource { params.lightSourceProfileID = light == "neutral" ? nil : light }
        if let mode = change.baseMode {
            guard mode != .manual || params.manualBaseRGB != nil else {
                throw AgentToolError("pick a film base first with develop_action pick_film_base")
            }
            guard mode != .preset || params.filmStockDminID != nil else { throw AgentToolError("film_stock is required") }
            params.baseEstimationMode = mode
        }
        if let settings = change.settings { params = try AgentDevelopFields.merge(settings, into: params) }
        if !change.offsets.isEmpty {
            let current = try AgentJSON.encoding(params)
            var fields: [String: AgentJSON] = [:]
            for (key, offset) in change.offsets {
                guard let range = AgentDevelopFields.ranges[key] else { continue }
                let value = (current[key]?.doubleValue ?? 0) + offset
                fields[key] = .number(min(max(value, range.lowerBound), range.upperBound))
            }
            params = try AgentDevelopFields.merge(.object(fields), into: params)
        }
        return params
    }

    /// 화면에서 타깃·프로세스를 바꿀 때와 같은 규칙. 스캐너 타깃은 프로파일을 쓰지 않는다.
    private func compatibleProfile(_ params: DevelopParameters) -> String? {
        guard let id = params.scannerProfileID, !params.developTarget.isScannerEmulation else { return nil }
        let matches = ScannerProfileMatcher.matchingProfiles(
            target: params.developTarget, filmType: params.filmType, profiles: model.scannerProfiles
        )
        return matches.contains { $0.id == id } ? id : nil
    }

    private func setInputGamma(_ value: AgentJSON, on frames: [ScanFrame]) async throws {
        let gamma: InputGammaInterpretation
        if value.stringValue == "auto" { gamma = .automatic } else {
            guard let number = value.doubleValue, let power = try? InputGammaInterpretation.power(number) else {
                throw AgentToolError("input_gamma must be \"auto\" or a number between \(InputGammaInterpretation.range.lowerBound) and \(InputGammaInterpretation.range.upperBound)")
            }
            gamma = power
        }
        for frame in frames where frame.params.inputGamma != gamma {
            guard await model.setInputGamma(gamma, for: frame) else { throw AgentToolError(model.statusMessage) }
        }
    }
}
