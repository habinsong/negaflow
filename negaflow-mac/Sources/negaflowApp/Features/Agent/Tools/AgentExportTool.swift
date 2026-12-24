import Chromabase
import Foundation

/// 내보내기와 빠른 내보내기. 설정은 화면의 내보내기 패널과 같은 값이다.
@MainActor
struct AgentExportTool: AgentTool {
    let name = "export"
    let model: AppModel
    let photos: AgentPhotoIndex
    let run: AgentExportRun

    private enum Action: String, CaseIterable {
        case settings, export, quickExport = "quick_export"
        case saveRecipe = "save_recipe", applyRecipe = "apply_recipe", deleteRecipe = "delete_recipe"
        case pause, resume, cancel, retry
    }

    private static let formats: [ExportFormat] = [.jpeg, .png, .tiff16, .rawScanTIFF, .dng]

    func effect(of arguments: AgentArguments) -> AgentToolEffect {
        let action = arguments.optionalString("action")
        return action == Action.settings.rawValue && arguments["settings"] == nil && arguments["quick_settings"] == nil
            ? .read : .change
    }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        guard let action = try arguments.value("action", as: Action.self) else {
            throw AgentToolError("action is required")
        }
        if let name = arguments.optionalString("recipe"), action == .export || action == .applyRecipe {
            model.applyExportRecipe(try recipe(name))
        }
        try apply(AgentArguments(arguments["settings"]))
        try applyQuick(AgentArguments(arguments["quick_settings"]))
        switch action {
        case .settings, .applyRecipe: return AgentReply(settings)
        case .export, .quickExport:
            return try run.start(
                try photos.resolve(arguments), module: arguments.bool("print_layout") == true ? .print : .develop,
                quick: action == .quickExport
            )
        case .saveRecipe:
            guard model.saveCurrentExportRecipe(name: try arguments.string("recipe")) != nil else {
                throw AgentToolError("the recipe could not be saved; the name may already be used")
            }
        case .deleteRecipe: model.deleteExportRecipe(try recipe(try arguments.string("recipe")))
        case .pause: model.pauseExportBatch()
        case .resume: model.resumeExportBatch()
        case .cancel: run.cancel()
        case .retry: model.retryFailedExportBatchItems()
        }
        return AgentReply(run.status)
    }

    private func recipe(_ name: String) throws -> ExportRecipe {
        try photos.match(name, in: model.exportRecipes, id: \.id, title: \.name, kind: "recipe")
    }

    private func apply(_ values: AgentArguments) throws {
        if let format = try values.value("format", among: Self.formats) { model.exportFormat = format }
        if let space = try values.value("color_space", as: ExportColorSpace.self) { model.exportColorSpace = space }
        if let dpi = try values.int("dpi", in: 1...9_600) { model.exportDPI = dpi }
        if let edge = try values.int("long_edge", in: 0...60_000) { model.exportLongEdge = edge }
        if let quality = try values.double("jpeg_quality", in: 0...1) { model.exportJPEGQuality = quality }
        if let value = try values.value("tiff_compression", as: ExportTIFFCompression.self) { model.exportTIFFCompression = value }
        if let bits = try bitDepth(values, "tiff_bits") { model.exportTIFFBitDepth = bits }
        if let bits = try bitDepth(values, "png_bits") { model.exportPNGBitDepth = bits }
        if let value = values.bool("preserve_alpha") { model.exportPreserveAlpha = value }
        if let value = try values.value("metadata", as: ExportMetadataPolicy.self) { model.exportMetadataPolicy = value }
        if let amount = try values.double("sharpening", in: 0...1) { model.exportOutputSharpening = amount }
        if let value = try values.value("sharpening_medium", as: OutputSharpeningMedium.self) {
            model.exportOutputSharpeningMedium = value
        }
        if let value = values.bool("sidecar") { model.exportWriteSidecar = value }
        if let value = values.bool("flat_master") { model.exportWriteMainFlatMaster = value }
        if let value = values.bool("original_raw") { model.exportWriteOriginalRaw = value }
        if let pattern = values.optionalString("name_pattern") {
            guard ExportNamingTemplate.isValid(pattern) else {
                throw AgentToolError("name_pattern can use {\(ExportNamingTemplate.tokens.joined(separator: "}, {"))}")
            }
            model.exportNamingTemplate = pattern
        }
        if let start = try values.int("sequence_start", in: 1...999_999) { model.exportSequenceStart = start }
        if let value = try values.value("verification", as: ExportVerificationLevel.self) { model.exportVerificationLevel = value }
        if let path = values.optionalString("folder") { model.exportFolderPath = try folder(path) }
        if values["printer_profile"] != nil { try setPrinterProfile(values.optionalString("printer_profile")) }
        if values["soft_proof"] != nil { try setSoftProof(AgentArguments(values["soft_proof"])) }
    }

    private func applyQuick(_ values: AgentArguments) throws {
        if let format = try values.value("format", among: [ExportFormat.jpeg, .png]) { model.quickExportFormat = format }
        if let dpi = try values.int("dpi", in: 1...9_600) { model.quickExportDPI = dpi }
        if let edge = try values.int("long_edge", in: 0...60_000) { model.quickExportLongEdge = edge }
        if let quality = try values.double("jpeg_quality", in: 0...1) { model.quickExportJPEGQuality = quality }
        if let bits = try bitDepth(values, "png_bits") { model.quickExportPNGBitDepth = bits }
        if let path = values.optionalString("folder") { model.quickExportFolderPath = try folder(path) }
    }

    private func bitDepth(_ values: AgentArguments, _ key: String) throws -> ExportBitDepth? {
        guard let bits = try values.int(key) else { return nil }
        guard let depth = ExportBitDepth(rawValue: bits) else { throw AgentToolError("\(key) must be 8 or 16") }
        return depth
    }

    private func folder(_ path: String) throws -> String {
        let url = AgentLibraryEditTool.fileURL(path)
        guard url.hasDirectoryPath else { throw AgentToolError("\(url.path) is not an existing folder") }
        return url.path
    }

    private func setPrinterProfile(_ path: String?) throws {
        guard let path, path != "none" else { model.clearPrinterOutputICCProfile(); return }
        let url = AgentLibraryEditTool.fileURL(path)
        guard let data = try? Data(contentsOf: url),
              model.setPrinterOutputICCProfile(data: data, name: url.deletingPathExtension().lastPathComponent) else {
            throw AgentToolError("\(url.path) is not a usable RGB ICC profile")
        }
    }

    private func setSoftProof(_ values: AgentArguments) throws {
        if let path = values.optionalString("profile") {
            if path == "none" { model.clearSoftProofICCProfile() } else {
                let url = AgentLibraryEditTool.fileURL(path)
                guard let data = try? Data(contentsOf: url),
                      model.setSoftProofICCProfile(data: data, name: url.deletingPathExtension().lastPathComponent) else {
                    throw AgentToolError("\(url.path) is not a usable RGB ICC profile")
                }
            }
        }
        if let value = try values.value("simulation", as: SoftProofSimulation.self) { model.softProofSimulation = value }
        if let value = values.bool("gamut_warning") { model.destinationGamutWarningEnabled = value }
        if let value = values.bool("enabled") { model.softProofEnabled = value }
    }

    private var settings: AgentJSON {
        [
            "settings": .compact([
                "format": .string(model.exportFormat.rawValue),
                "color_space": .string(model.exportColorSpace.rawValue),
                "dpi": AgentJSON(model.exportDPI),
                "long_edge": AgentJSON(model.exportLongEdge),
                "jpeg_quality": .number(model.exportJPEGQuality),
                "tiff_compression": .string(model.exportTIFFCompression.rawValue),
                "tiff_bits": AgentJSON(model.exportTIFFBitDepth.rawValue),
                "png_bits": AgentJSON(model.exportPNGBitDepth.rawValue),
                "preserve_alpha": .bool(model.exportPreserveAlpha),
                "metadata": .string(model.exportMetadataPolicy.rawValue),
                "sharpening": .number(model.exportOutputSharpening),
                "sharpening_medium": .string(model.exportOutputSharpeningMedium.rawValue),
                "sidecar": .bool(model.exportWriteSidecar),
                "flat_master": .bool(model.exportWriteMainFlatMaster),
                "original_raw": .bool(model.exportWriteOriginalRaw),
                "name_pattern": .string(model.exportNamingTemplate),
                "sequence_start": AgentJSON(model.exportSequenceStart),
                "verification": .string(model.exportVerificationLevel.rawValue),
                "folder": .string(model.exportFolderURL.path),
                "printer_profile": AgentJSON(model.printerOutputICCProfileName),
                "soft_proof": .compact([
                    "enabled": .bool(model.softProofEnabled),
                    "simulation": .string(model.softProofSimulation.rawValue),
                    "gamut_warning": .bool(model.destinationGamutWarningEnabled),
                    "profile": AgentJSON(model.softProofICCProfileName),
                ]),
            ]),
            "quick_settings": [
                "format": .string(model.quickExportFormat.rawValue),
                "dpi": AgentJSON(model.quickExportDPI),
                "long_edge": AgentJSON(model.quickExportLongEdge),
                "jpeg_quality": .number(model.quickExportJPEGQuality),
                "png_bits": AgentJSON(model.quickExportPNGBitDepth.rawValue),
                "folder": .string(model.quickExportFolderURL.path),
            ],
            "recipes": .array(model.exportRecipes.map { .string($0.name) }),
        ]
    }
}

/// 내보내기·인화는 앱의 선택을 대상으로 돈다.
@MainActor
struct AgentPhotoSelection {
    let model: AppModel

    func select(_ frames: [ScanFrame]) throws {
        guard !frames.contains(where: \.isPreviewScan) else { throw AgentToolError("preview scans cannot be used here") }
        // 화면이 보고 있는 범위 밖의 사진은 선택해도 내보내기 대상에서 빠진다. 순서도 이 목록을 따른다.
        let ids = frames.map(\.id)
        let rest = model.frames.map(\.id).filter { !Set(ids).contains($0) }
        if model.interactionScopeFrameIDs != nil || ids.count > 1 { model.updateInteractionScope(ids + rest) }
        model.activateFrame(ids.first)
        model.selectedFrameIDs = Set(ids)
        guard model.exportSelection.count == frames.count else {
            throw AgentToolError("the photos could not be selected; try again in a moment")
        }
    }
}
