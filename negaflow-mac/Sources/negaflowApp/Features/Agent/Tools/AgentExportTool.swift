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
        let recipe = action == .export || action == .applyRecipe
            ? try arguments.optionalString("recipe").map(self.recipe) : nil
        let isExport = action == .export || action == .quickExport
        if isExport { try checkOneTimeSettings(arguments, quick: action == .quickExport) }
        let changes = try self.changes(AgentArguments(arguments["settings"]), keeps: !isExport)
            + quickChanges(AgentArguments(arguments["quick_settings"]), keeps: !isExport)
        if isExport {
            return try run.start(
                try photos.resolve(arguments), module: arguments.bool("print_layout") == true ? .print : .develop,
                quick: action == .quickExport, changes: (recipe.map(self.changes(of:)) ?? []) + changes
            )
        }
        if let recipe { model.applyExportRecipe(recipe) }
        changes.forEach { _ = $0() }
        switch action {
        case .settings, .applyRecipe, .export, .quickExport: return AgentReply(settings)
        case .saveRecipe:
            guard model.saveCurrentExportRecipe(name: try arguments.string("recipe")) != nil else {
                throw AgentToolError("the recipe could not be saved; the name may already be used")
            }
        case .deleteRecipe: model.deleteExportRecipe(try self.recipe(try arguments.string("recipe")))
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

    /// 함께 보낸 설정이 이번 내보내기에 쓰이는 것인지 본다.
    private func checkOneTimeSettings(_ arguments: AgentArguments, quick: Bool) throws {
        if quick, arguments["settings"] != nil || arguments["recipe"] != nil {
            throw AgentToolError("quick_export takes quick_settings; settings and recipe belong to export")
        }
        if !quick, arguments["quick_settings"] != nil {
            throw AgentToolError("export takes settings; quick_settings belongs to quick_export")
        }
        let settings = AgentArguments(arguments["settings"])
        if settings["soft_proof"] != nil || settings["verification"] != nil {
            throw AgentToolError("soft_proof and verification are app settings; change them with action settings")
        }
    }

    private func set<Value>(_ path: ReferenceWritableKeyPath<AppModel, Value>, _ value: Value) -> AgentExportChange {
        {
            let before = model[keyPath: path]
            model[keyPath: path] = value
            return { model[keyPath: path] = before }
        }
    }

    private func changes(of recipe: ExportRecipe) -> [AgentExportChange] {
        let settings = recipe.settings, options = settings.options
        return [
            set(\.exportFormat, settings.format),
            set(\.exportColorSpace, options.colorSpace),
            set(\.exportDPI, options.dpi),
            set(\.exportLongEdge, options.longEdge ?? 0),
            set(\.exportJPEGQuality, options.jpegQuality),
            set(\.exportTIFFCompression, options.tiffCompression),
            set(\.exportTIFFBitDepth, options.tiffBitDepth),
            set(\.exportPNGBitDepth, options.pngBitDepth),
            set(\.exportPreserveAlpha, options.preserveAlpha),
            set(\.exportMetadataPolicy, options.metadataPolicy),
            set(\.exportOutputSharpening, options.outputSharpening),
            set(\.exportOutputSharpeningMedium, options.outputSharpeningMedium),
            set(\.exportWriteSidecar, settings.writeSidecar),
            set(\.exportWriteMainFlatMaster, settings.writeMainFlatMaster),
            set(\.exportWriteOriginalRaw, settings.writeOriginalRaw),
            set(\.exportNamingTemplate, settings.filenameTemplate),
            set(\.selectedExportRecipeID, recipe.id),
        ]
    }

    /// 앱의 저장 위치를 바꾸거나, 이번 내보내기에만 쓸 폴더를 정한다.
    private func folder(
        _ values: AgentArguments, _ path: ReferenceWritableKeyPath<AppModel, String?>, keeps: Bool
    ) throws -> AgentExportChange? {
        guard let folder = try values.optionalString("folder").map(folder) else { return nil }
        return keeps ? set(path, folder) : set(\.diskStorage.temporaryExportURL, URL(fileURLWithPath: folder, isDirectory: true))
    }

    private func changes(_ values: AgentArguments, keeps: Bool) throws -> [AgentExportChange] {
        var changes: [AgentExportChange] = []
        if let format = try values.value("format", among: Self.formats) { changes.append(set(\.exportFormat, format)) }
        if let space = try values.value("color_space", as: ExportColorSpace.self) { changes.append(set(\.exportColorSpace, space)) }
        if let dpi = try values.int("dpi", in: 1...9_600) { changes.append(set(\.exportDPI, dpi)) }
        if let edge = try values.int("long_edge", in: 0...60_000) { changes.append(set(\.exportLongEdge, edge)) }
        if let quality = try values.double("jpeg_quality", in: 0...1) { changes.append(set(\.exportJPEGQuality, quality)) }
        if let value = try values.value("tiff_compression", as: ExportTIFFCompression.self) { changes.append(set(\.exportTIFFCompression, value)) }
        if let bits = try bitDepth(values, "tiff_bits") { changes.append(set(\.exportTIFFBitDepth, bits)) }
        if let bits = try bitDepth(values, "png_bits") { changes.append(set(\.exportPNGBitDepth, bits)) }
        if let value = values.bool("preserve_alpha") { changes.append(set(\.exportPreserveAlpha, value)) }
        if let value = try values.value("metadata", as: ExportMetadataPolicy.self) { changes.append(set(\.exportMetadataPolicy, value)) }
        if let amount = try values.double("sharpening", in: 0...1) { changes.append(set(\.exportOutputSharpening, amount)) }
        if let value = try values.value("sharpening_medium", as: OutputSharpeningMedium.self) {
            changes.append(set(\.exportOutputSharpeningMedium, value))
        }
        if let value = values.bool("sidecar") { changes.append(set(\.exportWriteSidecar, value)) }
        if let value = values.bool("flat_master") { changes.append(set(\.exportWriteMainFlatMaster, value)) }
        if let value = values.bool("original_raw") { changes.append(set(\.exportWriteOriginalRaw, value)) }
        if let pattern = values.optionalString("name_pattern") {
            guard ExportNamingTemplate.isValid(pattern) else {
                throw AgentToolError("name_pattern can use {\(ExportNamingTemplate.tokens.joined(separator: "}, {"))}")
            }
            changes.append(set(\.exportNamingTemplate, pattern))
        }
        if let start = try values.int("sequence_start", in: 1...999_999) { changes.append(set(\.exportSequenceStart, start)) }
        if let value = try values.value("verification", as: ExportVerificationLevel.self) { changes.append(set(\.exportVerificationLevel, value)) }
        if let change = try folder(values, \.exportFolderPath, keeps: keeps) { changes.append(change) }
        if values["printer_profile"] != nil { changes.append(try printerProfile(values.optionalString("printer_profile"))) }
        if values["soft_proof"] != nil { try setSoftProof(AgentArguments(values["soft_proof"])) }
        return changes
    }

    private func quickChanges(_ values: AgentArguments, keeps: Bool) throws -> [AgentExportChange] {
        var changes: [AgentExportChange] = []
        if let format = try values.value("format", among: [ExportFormat.jpeg, .png]) { changes.append(set(\.quickExportFormat, format)) }
        if let dpi = try values.int("dpi", in: 1...9_600) { changes.append(set(\.quickExportDPI, dpi)) }
        if let edge = try values.int("long_edge", in: 0...60_000) { changes.append(set(\.quickExportLongEdge, edge)) }
        if let quality = try values.double("jpeg_quality", in: 0...1) { changes.append(set(\.quickExportJPEGQuality, quality)) }
        if let bits = try bitDepth(values, "png_bits") { changes.append(set(\.quickExportPNGBitDepth, bits)) }
        if let change = try folder(values, \.quickExportFolderPath, keeps: keeps) { changes.append(change) }
        return changes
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

    private func printerProfile(_ path: String?) throws -> AgentExportChange {
        var profile: ICCOutputProfileSnapshot?
        if let path, path != "none" {
            let url = AgentLibraryEditTool.fileURL(path)
            profile = (try? Data(contentsOf: url)).flatMap {
                ICCOutputProfileSnapshot(profileName: url.deletingPathExtension().lastPathComponent, iccProfileData: $0)
            }
            guard profile != nil else { throw AgentToolError("\(url.path) is not a usable RGB ICC profile") }
        }
        return { [profile] in
            let before = model.selectedPrinterOutputProfile
            setPrinterProfile(profile)
            return { setPrinterProfile(before) }
        }
    }

    private func setPrinterProfile(_ profile: ICCOutputProfileSnapshot?) {
        guard let profile else { return model.clearPrinterOutputICCProfile() }
        model.setPrinterOutputICCProfile(data: profile.iccProfileData, name: profile.profileName)
    }

    private func setSoftProof(_ values: AgentArguments) throws {
        let simulation = try values.value("simulation", as: SoftProofSimulation.self)
        if let path = values.optionalString("profile") {
            if path == "none" { model.clearSoftProofICCProfile() } else {
                let url = AgentLibraryEditTool.fileURL(path)
                guard let data = try? Data(contentsOf: url),
                      model.setSoftProofICCProfile(data: data, name: url.deletingPathExtension().lastPathComponent) else {
                    throw AgentToolError("\(url.path) is not a usable RGB ICC profile")
                }
            }
        }
        if let simulation { model.softProofSimulation = simulation }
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
