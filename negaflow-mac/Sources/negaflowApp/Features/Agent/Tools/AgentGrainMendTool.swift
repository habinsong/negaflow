import Chromabase
import Foundation

/// GrainMend 결함 제거. 자동·가이드·IR·브러시·복제 도장과 레이어 관리.
@MainActor
struct AgentGrainMendTool: AgentTool {
    let name = "grainmend"
    let model: AppModel
    let photos: AgentPhotoIndex

    private enum Action: String, CaseIterable { case auto, region, infrared, brush, clone, layer, clear }

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .change }
    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] { try photos.resolve(arguments) }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        guard let action = try arguments.value("action", as: Action.self) else {
            throw AgentToolError("action is required")
        }
        let frames = try photos.resolve(arguments)
        let busy = frames.filter { $0.isRemovingDefects || $0.defectIsDetecting }
        guard busy.isEmpty else {
            throw AgentToolError("still working on \(busy.map { AgentPhotoIndex.reference($0.id) }.joined(separator: ", ")); wait with job")
        }
        var removed: [String: AgentJSON] = [:]
        for frame in frames {
            try Task.checkCancellation()
            switch action {
            case .auto: removed[AgentPhotoIndex.reference(frame.id)] = try await detect(
                frame, automatic: true, area: CGRect(x: 0, y: 0, width: 1, height: 1), arguments
            )
            case .region:
                guard let area = try arguments.rect("area") else { throw AgentToolError("area is required") }
                removed[AgentPhotoIndex.reference(frame.id)] = try await detect(frame, automatic: false, area: area, arguments)
            case .infrared: try await infrared(frame)
            case .brush: try brush(frame, arguments)
            case .clone: try clone(frame, arguments)
            case .layer: try layer(frame, arguments)
            case .clear: model.clearAllDefects(frame)
            }
            await settle(frame)
        }
        return AgentReply(.compact([
            "photos": AgentJSON(frames.count),
            "removed": removed.isEmpty ? nil : .object(removed),
            "layers": frames.count == 1 ? .array(frames[0].defectEdits.map(Self.describe)) : nil,
        ]))
    }

    /// 화면의 자동·가이드와 같은 검출을 돌리고 끝나면 바로 지운다.
    private func detect(
        _ frame: ScanFrame, automatic: Bool, area: CGRect, _ arguments: AgentArguments
    ) async throws -> AgentJSON {
        let range = GrainMendSensitivity.range(automatic: automatic)
        // 도구는 0…1 로 받고 슬라이더 값으로 옮긴다.
        let sensitivity = try arguments.double("sensitivity", in: 0...1)
            .map { range.lowerBound + $0 * (range.upperBound - range.lowerBound) }
        frame.defectAutoMode = automatic
        if automatic {
            if let sensitivity { frame.defectAutoSensitivity = sensitivity }
            if let specks = arguments.bool("micro_specks") { frame.defectAutoMicroSpecks = specks }
        } else {
            if let sensitivity { frame.defectGuidedSensitivity = sensitivity }
            if let specks = arguments.bool("micro_specks") { frame.defectGuidedMicroSpecks = specks }
        }
        let skip = try Set(arguments.strings("skip").map { name in
            guard let value = DefectClass(rawValue: name) else {
                throw AgentToolError("skip takes \(DefectClass.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return value
        })
        model.runRegionDetect(frame, displayROI: area)
        while frame.defectIsDetecting {
            if Task.isCancelled { model.cancelRegionDefect(frame); throw CancellationError() }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let classes = model.defectClassSummaries(frame)
        for summary in classes where skip.contains(summary.classification) && !summary.allExcluded {
            model.toggleRegionClass(frame, classification: summary.classification)
        }
        let found = classes.filter { !skip.contains($0.classification) }
        guard !found.isEmpty else {
            model.cancelRegionDefect(frame)
            return [:]
        }
        model.commitRegionDefect(frame)
        return .object(Dictionary(uniqueKeysWithValues: found.map { ($0.classification.rawValue, AgentJSON($0.count)) }))
    }

    private func infrared(_ frame: ScanFrame) async throws {
        guard frame.infraredScanURL != nil else {
            throw AgentToolError("\(AgentPhotoIndex.reference(frame.id)) has no infrared scan")
        }
        guard !frame.defectEdits.contains(where: \.isInfrared) else { return }
        guard InfraredFilmCompatibility(filmType: frame.filmType).allowsAutomaticCorrection else {
            throw AgentToolError("infrared cleaning does not work on this film type")
        }
        let rendering = AgentRendering(model: model)
        if !rendering.isCleaningDust(frame) { model.runInfraredClean(frame) }
        while rendering.isCleaningDust(frame) { try await Task.sleep(for: .milliseconds(100)) }
        await settle(frame)
        if let reason = frame.infraredCleanFailure {
            throw AgentToolError("infrared cleaning failed on \(AgentPhotoIndex.reference(frame.id)): \(reason)")
        }
    }

    private func brush(_ frame: ScanFrame, _ arguments: AgentArguments) throws {
        let strokes = try (arguments["strokes"]?.arrayValue ?? []).map { stroke in
            try (stroke.arrayValue ?? []).map { try AgentArguments.point($0, name: "strokes") }
        }.filter { !$0.isEmpty }
        guard !strokes.isEmpty else { throw AgentToolError("strokes is required: a list of point lists") }
        let thickness = try thickness(arguments)
        model.applyDefectStrokes(strokes.map { DefectStroke(points: $0, thickness: thickness) }, to: frame)
    }

    private func clone(_ frame: ScanFrame, _ arguments: AgentArguments) throws {
        guard let source = try arguments.point("source") else { throw AgentToolError("source is required") }
        let line = try (arguments["strokes"]?.arrayValue?.first?.arrayValue ?? [])
            .map { try AgentArguments.point($0, name: "strokes") }
        guard !line.isEmpty else { throw AgentToolError("strokes is required: one list of points") }
        let size = model.sourcePixelSize(for: frame)
        guard let base = frame.imageTransform.sourceUnit(atDisplayUnit: source, baseSize: size) else {
            throw AgentToolError("source is outside the photo")
        }
        let thickness = try thickness(arguments)
        guard let hardness = try arguments.double("hardness", in: 0...1) else { throw AgentToolError("hardness is required") }
        _ = model.applyCloneStampStroke(
            displayUnits: line, sourceBase: base, existingOffset: nil,
            diameterPx: max(1, thickness * min(size.width, size.height)),
            hardness: hardness, to: frame
        )
    }

    private func thickness(_ arguments: AgentArguments) throws -> Double {
        guard let value = try arguments.double("thickness", in: 0.001...0.2) else {
            throw AgentToolError("thickness is required")
        }
        return value
    }

    private func layer(_ frame: ScanFrame, _ arguments: AgentArguments) throws {
        let layer = try photos.match(
            try arguments.string("layer"), in: frame.defectEdits, id: \.id, title: { _ in "" }, kind: "layer"
        )
        if arguments.bool("remove") == true {
            model.removeDefectEdit(frame, id: layer.id)
            return
        }
        if let enabled = arguments.bool("enabled") { model.setDefectEditEnabled(frame, id: layer.id, enabled: enabled) }
        if let strength = try arguments.double("strength", in: 0.1...1) {
            model.setDefectEditStrength(frame, id: layer.id, strength: strength)
        }
    }

    /// 제거 결과가 사진에 반영될 때까지 기다린다.
    private func settle(_ frame: ScanFrame) async {
        while frame.isRemovingDefects || frame.defectIsDetecting {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    static func describe(_ item: DefectEditItem) -> AgentJSON {
        AgentJSON.compact([
            "id": .string(AgentPhotoIndex.reference(item.id)),
            "name": .string(item.title(language: .english)),
            "enabled": item.enabled ? nil : false,
            "strength": item.strength == 1 ? nil : .number(item.strength),
        ]).rounded
    }
}
