import Chromabase
import Foundation

/// 현상 프로세스·타깃·프로파일·필름 룩 같은 선택지와 조정값 범위. 앱이 가진 목록을 그대로 준다.
@MainActor
struct AgentDevelopOptionsTool: AgentTool {
    let name = "develop_options"
    let model: AppModel

    private enum Topic: String, CaseIterable {
        case processes, targets, profiles, filmLooks = "film_looks", filmStocks = "film_stocks"
        case lightSources = "light_sources", looks, settings
    }

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .read }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let names = arguments.strings("topics")
        let topics = try names.map { name in
            guard let topic = Topic(rawValue: name) else {
                throw AgentToolError("topics are \(Topic.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return topic
        }
        guard !topics.isEmpty else { throw AgentToolError("topics is required") }
        return AgentReply(.object(Dictionary(uniqueKeysWithValues: Set(topics).map { ($0.rawValue, value($0)) })))
    }

    private func value(_ topic: Topic) -> AgentJSON {
        switch topic {
        case .processes: .array(DevelopmentProcess.allCases.map { .string($0.agentName) })
        case .targets:
            .array(DevelopTarget.allCases.map { ["id": .string($0.rawValue), "name": .string($0.displayName)] })
        case .profiles:
            .array(model.scannerProfiles.map {
                ["id": .string($0.id), "name": .string($0.displayName), "scanner": .string($0.scanner),
                 "kind": .string($0.kind)]
            })
        case .filmLooks: filmLooks
        case .filmStocks:
            .array(FilmStockDminRegistry.all.map {
                ["id": .string($0.id), "name": .string($0.displayName), "process": .string($0.process)]
            })
        case .lightSources:
            .array(LightSourceProfileRegistry.all.map { ["id": .string($0.id), "name": .string($0.displayName)] })
        case .looks: .array(model.presets.map { ["id": .string($0.id), "name": .string($0.name)] })
        case .settings: settings
        }
    }

    private var filmLooks: AgentJSON {
        let kinds: [(String, FilmEmulation.Kind)] = [
            ("slide", .slide), ("negative", .negative), ("bw_negative", .bwNegative),
            ("bw_reversal", .bwReversal), ("motion_picture", .motionPicture),
        ]
        return .object(Dictionary(uniqueKeysWithValues: kinds.map { name, kind in
            (name, .array(FilmEmulation.films(of: kind).map {
                ["id": .string($0.rawValue), "name": .string($0.displayName)]
            }))
        }))
    }

    private var settings: AgentJSON {
        [
            "ranges": .object(AgentDevelopFields.ranges.mapValues { [.number($0.lowerBound), .number($0.upperBound)] }),
            "flags": .array(AgentDevelopFields.flags.sorted().map(AgentJSON.string)),
            "pointCurves": ["rgb|red|green|blue": [["x": 0, "y": 0], ["x": 1, "y": 1]]],
            "colorMixer": [
                "hue|saturation|luminance": .object(Dictionary(
                    uniqueKeysWithValues: AgentDevelopFields.mixerBands.map { ($0, "-1…1") }
                )),
            ],
            "colorGrading": [
                "shadows|midtones|highlights": ["hue": "0…360", "saturation": "0…1", "luminance": "-1…1"],
                "blending": "0…1", "balance": "-1…1",
            ],
            "calibration": ["redHue|redSat|greenHue|greenSat|blueHue|blueSat": "-1…1"],
            "bwToning": [
                "mode": .array(BWToningMode.allCases.map { .string($0.rawValue) }),
                "shadowHue|highlightHue": "0…360", "strength": "0…1",
            ],
        ]
    }
}
