import Chromabase
import Foundation

/// 회전·뒤집기·크롭·수평·원근 변환.
@MainActor
struct AgentTransformTool: AgentTool {
    let name = "transform"
    let model: AppModel
    let photos: AgentPhotoIndex

    func effect(of arguments: AgentArguments) -> AgentToolEffect { .change }
    func affectedPhotos(_ arguments: AgentArguments) throws -> [ScanFrame] { try photos.resolve(arguments) }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let frames = try photos.resolve(arguments)
        let rotate = try arguments.int("rotate")
        if let rotate, ![-90, 90, 180, 270].contains(rotate) {
            throw AgentToolError("rotate must be 90, -90, 180 or 270")
        }
        let straighten = try arguments.double("straighten", in: -45...45)
        let crop = try arguments.rect("crop")
        let aspect = try self.aspect(arguments)
        let perspective = AgentArguments(arguments["perspective"])
        let mode = try perspective.value("mode", as: PerspectiveMode.self)
        let guides = try self.guides(perspective)

        for frame in frames {
            if arguments.bool("reset") == true { model.resetTransform(frame) }
            for _ in 0..<(rotate.map { (($0 / 90) % 4 + 4) % 4 } ?? 0) { model.rotate(frame, clockwise: true) }
            if arguments.bool("flip_horizontal") == true { model.flipHorizontally(frame) }
            if arguments.bool("flip_vertical") == true { model.flipVertically(frame) }
            if let straighten { model.setStraighten(frame, angle: straighten) }
            if let aspect { model.applyCropAspect(frame, ratio: aspect.ratio) }
            if let crop {
                frame.updateTransform {
                    // 도구는 왼쪽 위가 원점이고 저장값은 왼쪽 아래가 원점이다.
                    $0.cropRect = SIMD4(crop.minX, 1 - crop.minY - crop.height, crop.width, crop.height)
                }
                model.applyTransformFast(frame)
            } else if arguments.bool("clear_crop") == true {
                model.applyCropAspect(frame, ratio: nil)
            }
            if let mode { model.selectPerspectiveMode(frame, mode: mode) }
            if let guides { model.setPerspectiveGuides(frame, guides: guides) }
            try applySliders(perspective, to: frame)
        }
        if frames.count <= 4 { for frame in frames { await frame.transformTask?.value } }
        return AgentReply(.compact([
            "photos": AgentJSON(frames.count),
            "transform": frames.count == 1 ? Self.describe(frames[0].imageTransform) : nil,
        ]))
    }

    private func aspect(_ arguments: AgentArguments) throws -> (ratio: Double?, Void)? {
        guard let value = arguments["aspect"] else { return nil }
        if value.stringValue == "free" { return (nil, ()) }
        if let number = value.doubleValue, number > 0 { return (number, ()) }
        let parts = value.stringValue?.split(separator: ":").compactMap { Double($0) } ?? []
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else {
            throw AgentToolError("aspect must be like \"3:2\", a number, or \"free\"")
        }
        return (parts[0] / parts[1], ())
    }

    private func guides(_ perspective: AgentArguments) throws -> [PerspectiveGuide]? {
        guard let values = perspective["guides"]?.arrayValue else { return nil }
        guard (1...PerspectiveCorrection.maximumGuides).contains(values.count) else {
            throw AgentToolError("guides takes 1 to \(PerspectiveCorrection.maximumGuides) lines")
        }
        return try values.map { line in
            guard let ends = line.arrayValue, ends.count == 2 else {
                throw AgentToolError("each guide is [[x1, y1], [x2, y2]]")
            }
            return PerspectiveGuide(
                start: try AgentArguments.point(ends[0], name: "guide"),
                end: try AgentArguments.point(ends[1], name: "guide")
            )
        }
    }

    private func applySliders(_ perspective: AgentArguments, to frame: ScanFrame) throws {
        let slider = PerspectiveCorrection.sliderRange
        let vertical = try perspective.double("vertical", in: slider)
        let horizontal = try perspective.double("horizontal", in: slider)
        let rotate = try perspective.double("rotate", in: PerspectiveCorrection.rotateRange)
        let aspect = try perspective.double("aspect", in: slider)
        let scale = try perspective.double("scale", in: PerspectiveCorrection.scaleRange)
        let offsetX = try perspective.double("offset_x", in: slider)
        let offsetY = try perspective.double("offset_y", in: slider)
        let constrain = perspective.bool("constrain_crop")
        let values: [Any?] = [vertical, horizontal, rotate, aspect, scale, offsetX, offsetY, constrain]
        guard values.contains(where: { $0 != nil }) else { return }
        model.updatePerspective(frame) {
            if let vertical { $0.vertical = vertical }
            if let horizontal { $0.horizontal = horizontal }
            if let rotate { $0.rotate = rotate }
            if let aspect { $0.aspect = aspect }
            if let scale { $0.scale = scale }
            if let offsetX { $0.offsetX = offsetX }
            if let offsetY { $0.offsetY = offsetY }
            if let constrain { $0.constrainCrop = constrain }
        }
    }

    static func describe(_ transform: ImageTransform) -> AgentJSON? {
        guard transform != .identity else { return nil }
        let correction = transform.perspective
        return AgentJSON.compact([
            "rotation": transform.rotation == .deg0 ? nil : AgentJSON(transform.rotation.rawValue * 90),
            "flip_horizontal": transform.flipHorizontal ? true : nil,
            "flip_vertical": transform.flipVertical ? true : nil,
            "straighten": transform.straightenAngle == 0 ? nil : .number(transform.straightenAngle),
            "crop": transform.cropRect.map { [.number($0.x), .number(1 - $0.y - $0.w), .number($0.z), .number($0.w)] },
            "aspect": transform.cropAspect.map(AgentJSON.number),
            "perspective": correction == .identity ? nil : .compact([
                "mode": .string(correction.mode.rawValue),
                "vertical": .number(correction.vertical), "horizontal": .number(correction.horizontal),
                "rotate": .number(correction.rotate), "aspect": .number(correction.aspect),
                "scale": .number(correction.scale), "offset_x": .number(correction.offsetX),
                "offset_y": .number(correction.offsetY), "constrain_crop": .bool(correction.constrainCrop),
            ]),
        ]).rounded
    }
}
