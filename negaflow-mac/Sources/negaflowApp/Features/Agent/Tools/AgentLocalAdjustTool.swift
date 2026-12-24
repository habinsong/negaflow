import Chromabase
import Foundation

/// 닷징·버닝 부분 보정. 좌표는 지금 화면에 보이는 사진 기준이다.
@MainActor
struct AgentLocalAdjustTool: AgentTool {
    let name = "local_adjust"
    let model: AppModel
    let photos: AgentPhotoIndex

    private enum Action: String, CaseIterable { case add, update, remove, clear }

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .change }
    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] { [try photos.one(arguments)] }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let frame = try photos.one(arguments)
        let amount = try arguments.double("amount", in: 0...1)
        let mode = try arguments.value("mode", as: LocalDodgeBurnMode.self)
        switch try arguments.value("action", as: Action.self) ?? .add {
        case .add:
            guard let mask = try self.mask(arguments, on: frame) else { throw AgentToolError("mask is required") }
            model.addLocalAdjustment(
                LocalDodgeBurnAdjustment(mode: mode ?? .dodge, amount: amount ?? 0.3, mask: mask), to: frame
            )
        case .update:
            let id = try adjustment(arguments, on: frame).id
            let mask = try self.mask(arguments, on: frame)
            model.updateLocalAdjustment(id: id, on: frame) {
                if let mode { $0.mode = mode }
                if let amount { $0.amount = amount }
                if let enabled = arguments.bool("enabled") { $0.isEnabled = enabled }
                if let mask { $0.mask = mask }
            }
        case .remove: model.removeLocalAdjustment(id: try adjustment(arguments, on: frame).id, from: frame)
        case .clear: for item in frame.params.localDodgeBurn { model.removeLocalAdjustment(id: item.id, from: frame) }
        }
        return AgentReply(["local_adjustments": .array(frame.params.localDodgeBurn.map(Self.describe))])
    }

    private func adjustment(_ arguments: AgentArguments, on frame: ScanFrame) throws -> LocalDodgeBurnAdjustment {
        try photos.match(
            try arguments.string("adjustment"), in: frame.params.localDodgeBurn, id: \.id,
            title: { _ in "" }, kind: "adjustment"
        )
    }

    private func mask(_ arguments: AgentArguments, on frame: ScanFrame) throws -> LocalDodgeBurnMask? {
        guard arguments["mask"] != nil else { return nil }
        let mask = AgentArguments(arguments["mask"])
        let feather = try mask.double("feather", in: 0...1)
        func base(_ point: CGPoint) -> LocalDodgeBurnPoint {
            let value = frame.imageTransform.displayUnitToBase(point, baseSize: model.sourcePixelSize(for: frame))
            return LocalDodgeBurnPoint(x: min(max(value.x, 0), 1), y: min(max(value.y, 0), 1))
        }
        func points(_ value: AgentJSON?) throws -> [LocalDodgeBurnPoint] {
            try (value?.arrayValue ?? []).map { base(try AgentArguments.point($0, name: "points")) }
        }
        switch try mask.value("kind", as: LocalDodgeBurnMask.Kind.self) {
        case .radial:
            guard let center = try mask.point("center") else { throw AgentToolError("mask.center is required") }
            return .radial(center: base(center), radius: try mask.double("radius", in: 0.01...1) ?? 0.25, feather: feather ?? 0.25)
        case .linear:
            guard let start = try mask.point("start"), let end = try mask.point("end") else {
                throw AgentToolError("mask.start and mask.end are required")
            }
            return .linear(start: base(start), end: base(end), feather: feather ?? 0.25)
        case .polygon:
            let corners = try points(mask["points"])
            guard corners.count >= 3 else { throw AgentToolError("mask.points needs at least 3 points") }
            return .polygon(points: corners, feather: feather ?? 0.05)
        case .brush:
            let line = try points(mask["points"])
            guard !line.isEmpty else { throw AgentToolError("mask.points is required") }
            return .brush(strokes: [LocalDodgeBurnStroke(
                points: line, thickness: try mask.double("thickness", in: 0.002...1) ?? 0.04, feather: feather ?? 0.02
            )])
        case nil: throw AgentToolError("mask.kind is required")
        }
    }

    static func describe(_ adjustment: LocalDodgeBurnAdjustment) -> AgentJSON {
        AgentJSON.compact([
            "id": .string(AgentPhotoIndex.reference(adjustment.id)),
            "mode": .string(adjustment.mode.rawValue), "amount": .number(adjustment.amount),
            "enabled": adjustment.isEnabled ? nil : false,
            "mask": .string(adjustment.mask.kind.rawValue),
        ]).rounded
    }
}
