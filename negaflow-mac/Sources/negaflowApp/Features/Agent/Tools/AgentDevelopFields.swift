import Chromabase
import Foundation

extension DevelopmentProcess {
    /// 도구가 쓰는 이름. 화면 이름과 달리 언어·표기가 바뀌어도 그대로다.
    var agentName: String {
        switch self {
        case .c41: "c41"
        case .e6: "e6"
        case .d76: "bw_negative"
        case .bwReversal: "bw_reversal"
        case .digitalColor: "digital_color"
        case .digitalBW: "digital_bw"
        }
    }

    init(agentName: String) throws {
        guard let process = Self.allCases.first(where: { $0.agentName == agentName }) else {
            throw AgentToolError("process must be one of \(Self.allCases.map(\.agentName).joined(separator: ", "))")
        }
        self = process
    }
}

/// `develop_set` 이 받는 숫자 칸과 범위. 화면 슬라이더와 같은 범위를 쓴다.
enum AgentDevelopFields {
    static let ranges: [String: ClosedRange<Double>] = {
        var ranges: [String: ClosedRange<Double>] = [
            "exposure": DevelopToneRange.exposure,
            "whites": DevelopToneRange.whites,
            "blacks": DevelopToneRange.blacks,
            "warmth": -WhiteBalanceGains.maximum...WhiteBalanceGains.maximum,
            "tint": -WhiteBalanceGains.maximum...WhiteBalanceGains.maximum,
            "baseScale": FilmBaseScale.range,
        ]
        for key in [
            "contrast", "density", "highlight", "shadow", "curveHighlights", "curveLights", "curveDarks",
            "curveShadows", "colorDepth", "vibrance", "saturation", "redPrimary", "greenPrimary", "bluePrimary",
            "clarity", "vignette",
        ] { ranges[key] = -1...1 }
        for key in [
            "grain", "sharpness", "halation", "filmEmulationIntensity", "noiseReduction", "noiseReductionLuma",
            "noiseReductionChroma", "noiseReductionDarkTone", "noiseReductionDetail", "noiseReductionGrainProtect",
        ] { ranges[key] = 0...1 }
        return ranges
    }()

    /// 모델에게 주는 범위. 범위가 같은 칸을 묶는다.
    static let sliders: AgentJSON = .object(Dictionary(grouping: ranges.keys) { key in
        let range = ranges[key]!
        return [range.lowerBound, range.upperBound].map { AgentJSON.number($0).text }.joined(separator: " to ")
    }.mapValues { .array($0.sorted().map(AgentJSON.string)) })

    static let flags: Set<String> = ["autoBalance", "autoLevels", "autoNeutralBalance"]
    static let groups: Set<String> = ["pointCurves", "colorMixer", "colorGrading", "calibration", "bwToning"]

    /// 색상별 믹서 순서. 모델은 색 이름으로 쓰고 저장은 배열이다.
    static let mixerBands = MixerBand.allCases.map { String(describing: $0) }

    /// 겹치기 전에 이름과 범위를 본다. 모르는 이름을 조용히 버리면 모델은 적용됐다고 믿는다.
    static func validated(_ change: AgentJSON) throws -> AgentJSON {
        guard let fields = change.objectValue else { throw AgentToolError("set must be an object") }
        var result: [String: AgentJSON] = [:]
        for (key, value) in fields {
            if let range = ranges[key] {
                if value == .null { result[key] = .null; continue }
                guard let number = value.doubleValue, range.contains(number) else {
                    throw AgentToolError("\(key) must be a number between \(range.lowerBound) and \(range.upperBound)")
                }
                result[key] = value
            } else if flags.contains(key) {
                guard value.boolValue != nil else { throw AgentToolError("\(key) must be true or false") }
                result[key] = value
            } else if groups.contains(key) {
                result[key] = key == "colorMixer" ? try mixer(value) : value
            } else {
                let known = (Array(ranges.keys) + flags + groups).sorted().joined(separator: ", ")
                throw AgentToolError("unknown setting \(key); use \(known)")
            }
        }
        return .object(result)
    }

    /// `{"hue":{"orange":-0.1}}` 를 배열로 옮긴다. 배열을 그대로 준 것도 받는다.
    private static func mixer(_ value: AgentJSON) throws -> AgentJSON {
        guard let axes = value.objectValue else { return value }
        for axis in axes.keys where !["hue", "saturation", "luminance"].contains(axis) {
            throw AgentToolError("colorMixer uses hue, saturation, luminance")
        }
        for bands in axes.values {
            for (band, amount) in bands.objectValue ?? [:] {
                guard mixerBands.contains(band) else {
                    throw AgentToolError("colorMixer bands are \(mixerBands.joined(separator: ", "))")
                }
                guard let number = amount.doubleValue, (-1...1).contains(number) else {
                    throw AgentToolError("colorMixer values must be between -1 and 1")
                }
            }
        }
        return value
    }

    /// 지금 값 위에 겹쳐 현상 파라미터로 되돌린다.
    static func merge(_ change: AgentJSON, into params: DevelopParameters) throws -> DevelopParameters {
        var change = change
        if case .object(var fields) = change, let axes = fields["colorMixer"]?.objectValue {
            let current = params.colorMixer
            let arrays = ["hue": current.hue, "saturation": current.saturation, "luminance": current.luminance]
            var merged: [String: AgentJSON] = [:]
            for (axis, value) in axes {
                guard let bands = value.objectValue else { merged[axis] = value; continue }
                var values = arrays[axis] ?? []
                for (band, amount) in bands {
                    if let index = mixerBands.firstIndex(of: band), values.indices.contains(index) {
                        values[index] = amount.doubleValue ?? 0
                    }
                }
                merged[axis] = .array(values.map(AgentJSON.number))
            }
            fields["colorMixer"] = .object(merged)
            change = .object(fields)
        }
        var base = params
        // 톤 모드를 바꾸면 화면처럼 그 모드의 기본 색상각에서 시작한다.
        if let name = change["bwToning"]?["mode"]?.stringValue, let mode = BWToningMode(rawValue: name),
           mode != params.bwToning.mode {
            base.bwToning = BWToning(mode: mode, strength: mode == .none ? 0 : max(params.bwToning.clampedStrength, BWToning.engagedStrength))
        }
        do {
            var result = try AgentJSON.encoding(base).merging(change).decoded(as: DevelopParameters.self)
            // 강도 칸이 없는 옛 기록은 1.0 으로 읽힌다. 겹치기에서는 지금 값을 지킨다.
            if change["filmEmulationIntensity"] == nil { result.filmEmulationIntensity = params.filmEmulationIntensity }
            guard isFinite(result) else { throw AgentToolError("values must be finite numbers") }
            return result
        } catch let error as AgentToolError { throw error } catch {
            throw AgentToolError("a grouped setting has the wrong shape; call develop_options for its format")
        }
    }

    private static func isFinite(_ params: DevelopParameters) -> Bool {
        let grading = params.colorGrading
        let regions = [grading.shadows, grading.midtones, grading.highlights]
        return params.colorMixer.hue.count == mixerBands.count
            && params.colorMixer.saturation.count == mixerBands.count
            && params.colorMixer.luminance.count == mixerBands.count
            && regions.allSatisfy { (0...360).contains($0.hue) && (0...1).contains($0.saturation) && (-1...1).contains($0.luminance) }
            && (0...1).contains(grading.blending) && (-1...1).contains(grading.balance)
            && [params.pointCurves.rgb, params.pointCurves.red, params.pointCurves.green, params.pointCurves.blue]
                .allSatisfy { curve in
                    curve.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }
                        && zip(curve, curve.dropFirst()).allSatisfy { $0.x < $1.x }
                }
    }

    /// 기본값과 다른 칸만. 모델이 읽는 양이 몇 배로 준다.
    static func changes(_ params: DevelopParameters) -> AgentJSON {
        let hidden = [
            "filmType", "isDigitalSource", "developTarget", "scannerProfileID", "filmEmulation", "imageTransform",
            "localDodgeBurn", "inputGamma", "filmStockDminID", "lightSourceProfileID", "baseEstimationMode",
            "manualBaseRGB", "channelRange", "defectRemoval",
        ]
        guard let current = try? AgentJSON.encoding(params), let base = try? AgentJSON.encoding(DevelopParameters()),
              case .object(var fields)? = current.difference(from: base) else { return [:] }
        for key in hidden { fields[key] = nil }
        if let mixer = fields["colorMixer"]?.objectValue {
            fields["colorMixer"] = .object(mixer.mapValues(namedBands))
        }
        return AgentJSON.object(fields).rounded
    }

    private static func namedBands(_ value: AgentJSON) -> AgentJSON {
        guard let values = value.arrayValue, values.count == mixerBands.count else { return value }
        return .object(Dictionary(uniqueKeysWithValues: zip(mixerBands, values).filter { $0.1.doubleValue != 0 }))
    }
}
