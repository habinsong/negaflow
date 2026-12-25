import Chromabase
import Foundation
import ScannerKit

/// 스캐너 플러그인으로 프리뷰·본 스캔을 돌린다. 쓸 수 있는 기능은 스캐너가 보고한 것만이다.
@MainActor
struct AgentScanTool: AgentTool {
    let name = "scan"
    let model: AppModel
    let photos: AgentPhotoIndex
    let scan: AgentScanRun

    private enum Action: String, CaseIterable {
        case status, detect, setup, preview, scan, cancel
        case findFrames = "find_frames", setFrames = "set_frames"
    }

    static let maximumFrameCount = 40

    func effect(of arguments: AgentArguments) -> AgentToolEffect {
        switch arguments.optionalString("action") {
        case "status", nil: .read
        default: .change
        }
    }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        let action = try arguments.value("action", as: Action.self) ?? .status
        if action == .status { return AgentReply(status) }
        if action == .cancel {
            await model.cancelScan()
            return AgentReply(status)
        }
        guard !model.isScanning else { throw AgentToolError("a scan is already running; wait with job or cancel it") }
        if action == .detect {
            await model.refreshDevices()
            return AgentReply(status)
        }
        guard model.hasScanner else {
            throw AgentToolError(
                model.hasScannerPlugin
                    ? "no scanner is connected; ask the user to connect and turn it on, then use detect"
                    : "the scanner plugin (negaflow-scanner-sane) is not installed"
            )
        }
        try await setup(arguments)
        switch action {
        case .preview:
            guard model.canPreview else { throw AgentToolError("this scanner has no preview scan") }
            await scan.start { await model.runScan(preview: true) }
        case .scan:
            guard model.canStartFullScan else {
                throw AgentToolError(
                    model.usesFlatbedRegionWorkflow
                        ? "run preview first, then check frames before scanning"
                        : "the scanner is not ready"
                )
            }
            let count = try arguments.int("count", in: 1...Self.maximumFrameCount) ?? 1
            await scan.start { await model.scanFrames(count: count, preview: false) }
        case .findFrames:
            try requireFlatbedPreview()
            if model.flatbedFrameDetectionMode == .automatic { await model.refreshFlatbedScanRegions() }
            else { await model.setFlatbedFrameDetectionMode(.automatic) }
        case .setFrames: try setFrames(arguments)
        default: break
        }
        return AgentReply(status)
    }

    private func requireFlatbedPreview() throws {
        guard model.usesFlatbedRegionWorkflow else { throw AgentToolError("only flatbed scanners use film frames") }
        guard model.flatbedPreviewFrameID != nil else { throw AgentToolError("run preview first") }
    }

    private func setFrames(_ arguments: AgentArguments) throws {
        try requireFlatbedPreview()
        let frames = try (arguments["frames"]?.arrayValue ?? []).map { value -> (CGRect, Double?) in
            let frame = AgentArguments(value)
            guard let area = try frame.rect("area") else { throw AgentToolError("each frame needs area") }
            return (area, try frame.double("angle", in: -45...45))
        }
        guard !frames.isEmpty else { throw AgentToolError("frames is required") }
        while let first = model.flatbedScanRegions.first {
            model.selectFlatbedScanRegion(first.id)
            model.deleteSelectedFlatbedScanRegion()
        }
        for (area, angle) in frames { model.addFlatbedScanRegion(unitRect: area, straightenAngle: angle) }
    }

    private func setup(_ arguments: AgentArguments) async throws {
        let target = try arguments.value("target", as: DevelopTarget.self)
        guard target == nil || model.actionableFrame == nil else {
            throw AgentToolError("set the target after scanning with develop_set")
        }
        if let id = arguments.optionalString("device"), id != model.selectedDeviceID {
            guard model.devices.contains(where: { $0.id == id }) else { throw AgentToolError("unknown device \(id)") }
            model.selectedDeviceID = id
            await model.loadCapabilities()
        }
        guard let capabilities = model.capabilities else { return }
        if let film = try arguments.value("film_type", as: FilmType.self) { model.selectScanFilmType(film) }
        if let format = arguments.optionalString("frame_format") { try await setFrameFormat(format) }
        if let dpi = try arguments.int("dpi") {
            guard let resolution = capabilities.supportedResolutions.first(where: { $0.dpi == dpi }) else {
                throw AgentToolError("dpi must be one of \(capabilities.supportedResolutions.filter { $0.dpi > 0 }.map { "\($0.dpi)" }.joined(separator: ", "))")
            }
            model.resolutionChoice = resolution
        }
        if let bits = try arguments.int("bits") {
            guard let depth = BitDepth(rawValue: bits), capabilities.supportedBitDepths.contains(depth) else {
                throw AgentToolError("bits must be one of \(capabilities.supportedBitDepths.map { "\($0.rawValue)" }.joined(separator: ", "))")
            }
            model.bitDepthChoice = depth
        }
        if let mode = try arguments.value("color_mode", as: ColorMode.self) {
            guard capabilities.supportedModes.contains(mode) else { throw AgentToolError("this scanner does not support \(mode.rawValue)") }
            model.colorModeChoice = mode
        }
        if let infrared = arguments.bool("infrared") {
            if infrared {
                guard capabilities.supportsInfrared else { throw AgentToolError("this scanner has no infrared channel") }
                guard InfraredFilmCompatibility(filmType: model.scanFilmType).allowsAutomaticCorrection else {
                    throw AgentToolError("infrared cleaning does not work on this film type")
                }
            }
            model.infraredEnabled = infrared
        }
        try setLevel(arguments, "brightness", capabilities.brightnessRange) { model.scannerBrightness = $0 }
        try setLevel(arguments, "contrast", capabilities.contrastRange) { model.scannerContrast = $0 }
        if let folder = arguments.optionalString("folder_name") {
            model.updateScanFolderName(folder)
            model.commitScanFolderName()
        }
        if let target { model.applyDevelopTarget(target, to: nil) }
    }

    private func setLevel(
        _ arguments: AgentArguments, _ key: String, _ range: ScannerOptionRange?, _ set: (Double) -> Void
    ) throws {
        guard let value = try arguments.double(key) else { return }
        guard let range else { throw AgentToolError("this scanner has no \(key) control") }
        guard (range.minimum...range.maximum).contains(value) else {
            throw AgentToolError("\(key) must be between \(range.minimum) and \(range.maximum)")
        }
        set(value)
    }

    private func setFrameFormat(_ text: String) async throws {
        let parts = text.split(separator: "x").compactMap { Double($0) }
        if parts.count == 2 {
            await model.selectCustomScanFrameSize()
            guard await model.updateScanCustomFrameRatio(width: parts[0], height: parts[1]) else {
                throw AgentToolError("frame_format \(text) does not fit this scanner")
            }
            return
        }
        guard let format = FilmFrameFormat(rawValue: text), model.availableScanFrameFormats.contains(format) else {
            throw AgentToolError("frame_format must be one of \(model.availableScanFrameFormats.map(\.rawValue).joined(separator: ", ")) or like 24x36")
        }
        await model.selectScanFrameFormat(format)
    }

    private var status: AgentJSON {
        let capabilities = model.capabilities
        return .compact([
            "plugin_installed": .bool(model.hasScannerPlugin),
            "plugin_approved": .bool(model.hasApprovedScannerPlugin),
            "devices": .array(model.devices.map {
                ["id": .string($0.id), "name": .string($0.displayName)]
            }),
            "device": AgentJSON(model.selectedDeviceID),
            "can": capabilities.map { capabilities in
                .compact([
                    "preview": .bool(capabilities.supportsPreview),
                    "infrared": .bool(capabilities.supportsInfrared),
                    "flatbed_batch": .bool(model.usesFlatbedRegionWorkflow),
                    "dpi": .array(capabilities.supportedResolutions.filter { $0.dpi > 0 }.map { AgentJSON($0.dpi) }),
                    "bits": .array(capabilities.supportedBitDepths.map { AgentJSON($0.rawValue) }),
                    "color_modes": .array(capabilities.supportedModes.map { .string($0.rawValue) }),
                    "frame_formats": .array(model.availableScanFrameFormats.map { .string($0.rawValue) }),
                    "brightness": capabilities.brightnessRange.map { [.number($0.minimum), .number($0.maximum)] },
                    "contrast": capabilities.contrastRange.map { [.number($0.minimum), .number($0.maximum)] },
                ])
            },
            "setup": capabilities == nil ? nil : [
                "film_type": .string(model.scanFilmType.rawValue),
                "frame_format": .string(model.scanFrameFormat.rawValue),
                "dpi": AgentJSON(model.resolutionChoice.dpi),
                "bits": AgentJSON(model.bitDepthChoice.rawValue),
                "color_mode": .string(model.colorModeChoice.rawValue),
                "infrared": .bool(model.infraredEnabled),
                "folder_name": .string(model.resolvedScanFolderName),
            ],
            "frames": model.usesFlatbedRegionWorkflow ? .array(model.flatbedScanRegions.map { region in
                AgentJSON.compact([
                    "area": [.number(region.unitRect.minX), .number(region.unitRect.minY),
                             .number(region.unitRect.width), .number(region.unitRect.height)],
                    "angle": region.straightenAngle == 0 ? nil : .number(region.straightenAngle),
                ]).rounded
            }) : nil,
            "preview_photo": AgentJSON(model.flatbedPreviewFrameID.map(AgentPhotoIndex.reference)),
            "scanning": .bool(model.isScanning),
            "status_bar": model.statusMessage.isEmpty ? nil : .string(model.statusMessage),
        ])
    }
}
