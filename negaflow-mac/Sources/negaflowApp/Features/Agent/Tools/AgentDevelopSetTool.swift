import Chromabase
import Foundation

/// 사진마다 제 현상 값을 넣고 바뀐 사진을 돌려준다. 여러 장이어도 되돌리기 한 단계로 묶인다.
@MainActor
struct AgentDevelopSetTool: AgentReportingTool {
    let name = "develop_set"
    let model: AppModel
    let photos: AgentPhotoIndex

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .change }
    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] {
        let names = try arguments.strings("photos") + list("asks", in: arguments).flatMap { $0.strings("photos") }
            + list("each", in: arguments).flatMap { $0.strings("photo") }
        guard !names.isEmpty else { throw AgentToolError("photos, asks or each is required") }
        return try photos.resolve(names)
    }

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

    func run(_ arguments: AgentArguments, report: (AgentJSON) -> Void) async throws -> AgentReply {
        let frames = try affectedPhotos(arguments).filter { model.ownsFrame($0) }
        let common = try change(arguments, sliders: AgentArguments(arguments["same"]))
        let own = try ownChanges(arguments)
        let gamma = try arguments["input_gamma"].map(inputGamma)
        // 한 장이라도 값이 맞지 않으면 아무것도 바꾸지 않는다. 먼저 모두 계산하고 나서 넣는다.
        var results: [UUID: DevelopParameters] = [:]
        for frame in frames {
            let shared = try result(of: common, on: frame.params)
            results[frame.id] = try own[frame.id].map { try result(of: $0, on: shared) } ?? shared
        }

        model.applyTransferredSettings(to: frames) { frame in
            guard let params = results[frame.id] else { return }
            if let look = common.look { frame.preset = look }
            frame.filmType = params.filmType
            frame.updateParams { $0 = params }
        }
        if let active = model.selectedFrame, results[active.id] != nil {
            model.filmType = active.filmType
            model.isDigitalSource = active.params.isDigitalSource == true
            model.developTarget = active.params.developTarget
            model.scannerProfileID = active.params.scannerProfileID
        }
        if let gamma {
            for frame in frames where frame.params.inputGamma != gamma {
                guard await model.setInputGamma(gamma, for: frame) else { throw AgentToolError(model.statusMessage) }
            }
        }

        await AgentRendering(model: model).render(frames)
        return try await AgentPhotoReport(model: model).reply(for: frames, report: report)
    }

    /// `asks` 로 맡긴 사진의 값을 받아 `each` 를 채운 뒤 넣는다. 값을 받지 못한 사진은 이유와 함께 `missed` 로 답한다.
    func run(
        _ arguments: AgentArguments, report: (AgentJSON) -> Void,
        deciding: ([AgentAsk]) async throws -> (each: [AgentJSON], problems: [UUID: String])
    ) async throws -> AgentReply {
        let asks = try asks(arguments)
        let asked = asks.flatMap(\.frames)
        guard !asked.isEmpty else { return try await run(arguments, report: report) }
        let answer = try await deciding(asks)
        var usable: [UUID: AgentJSON] = [:], problems = answer.problems
        for entry in answer.each {
            guard let frame = try? photos.one(AgentArguments(entry)), asked.contains(where: { $0 === frame }) else { continue }
            let own: AgentJSON = ["photo": .string(AgentPhotoIndex.reference(frame.id)), "set": entry["set"] ?? [:]]
            do {
                _ = try result(of: change(AgentArguments(nil), sliders: AgentArguments(own)), on: frame.params)
                usable[frame.id] = own
            } catch {
                problems[frame.id] = (error as? AgentToolError)?.message ?? error.localizedDescription
            }
        }
        guard !usable.isEmpty else {
            throw AgentToolError("no photo got values: \(problems.values.min() ?? "the model named no photo"); give each")
        }
        let missed = asked.filter { usable[$0.id] == nil }.map {
            ["photo": .string(AgentPhotoIndex.reference($0.id)), "reason": .string(problems[$0.id] ?? "no values")] as AgentJSON
        }
        var fields = arguments.fields
        fields["each"] = .array((arguments["each"]?.arrayValue ?? []) + asked.compactMap { usable[$0.id] })
        var reply = try await run(AgentArguments(.object(fields)), report: report)
        if !missed.isEmpty { reply.body = reply.body.merging(["missed": .array(missed)]) }
        return reply
    }

    private func list(_ key: String, in arguments: AgentArguments) throws -> [AgentArguments] {
        guard let value = arguments[key] else { return [] }
        guard let items = value.arrayValue else { throw AgentToolError("\(key) must be a list") }
        return items.map { AgentArguments($0) }
    }

    /// 같은 말을 들을 사진끼리 묶는다. 여러 번 이름이 오른 사진은 마지막 말만 듣는다.
    private func asks(_ arguments: AgentArguments) throws -> [AgentAsk] {
        let own = try Set(list("each", in: arguments).map { try photos.one($0).id })
        var order: [ScanFrame] = [], words: [UUID: String] = [:]
        for item in try list("asks", in: arguments) {
            let ask = try item.string("ask")
            for frame in try photos.resolve(item) where model.ownsFrame(frame) && !own.contains(frame.id) {
                if words[frame.id] == nil { order.append(frame) }
                words[frame.id] = ask
            }
        }
        var result: [AgentAsk] = []
        for frame in order {
            let text = words[frame.id, default: ""]
            if let index = result.firstIndex(where: { $0.text == text }) { result[index].frames.append(frame) } else {
                result.append(AgentAsk(text: text, frames: [frame]))
            }
        }
        return result
    }

    /// 사진마다 따로 넣을 값. 함께 넣는 값 다음에 적용한다.
    private func ownChanges(_ arguments: AgentArguments) throws -> [UUID: Change] {
        var result: [UUID: Change] = [:]
        for item in try list("each", in: arguments) {
            let photo = try photos.one(item)
            guard result.updateValue(try change(AgentArguments(nil), sliders: item), forKey: photo.id) == nil else {
                throw AgentToolError("photo \(AgentPhotoIndex.reference(photo.id)) is in each twice")
            }
        }
        return result
    }

    private func change(_ arguments: AgentArguments, sliders: AgentArguments) throws -> Change {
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
        change.settings = try sliders["set"].map(AgentDevelopFields.validated)
        for (key, value) in sliders["adjust"]?.objectValue ?? [:] {
            guard let range = AgentDevelopFields.ranges[key], let number = value.doubleValue, number.isFinite else {
                throw AgentToolError("adjust.\(key) is not a numeric setting")
            }
            guard abs(number) <= range.upperBound - range.lowerBound else {
                throw AgentToolError("adjust.\(key) is too large; \(key) goes from \(range.lowerBound) to \(range.upperBound)")
            }
            change.offsets[key] = number
        }
        return change
    }

    private func result(of change: Change, on current: DevelopParameters) throws -> DevelopParameters {
        var params = current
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

    private func inputGamma(_ value: AgentJSON) throws -> InputGammaInterpretation {
        if value.stringValue == "auto" { return .automatic }
        guard let number = value.doubleValue, let power = try? InputGammaInterpretation.power(number) else {
            throw AgentToolError("input_gamma must be \"auto\" or a number between \(InputGammaInterpretation.range.lowerBound) and \(InputGammaInterpretation.range.upperBound)")
        }
        return power
    }
}
