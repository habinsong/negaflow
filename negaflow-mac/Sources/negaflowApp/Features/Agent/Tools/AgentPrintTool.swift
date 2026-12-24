import Chromabase
import Foundation

/// 인화 탭의 용지·배치·워터마크·시안 설정과 인화 내보내기.
@MainActor
struct AgentPrintTool: AgentTool {
    let name = "print"
    let model: AppModel
    let photos: AgentPhotoIndex
    let run: AgentExportRun

    private enum Action: String, CaseIterable {
        case settings, options, export, quickExport = "quick_export"
        case saveTemplate = "save_template", applyTemplate = "apply_template", deleteTemplate = "delete_template"
    }

    func effect(of arguments: AgentArguments) -> AgentToolEffect {
        switch arguments.optionalString("action").flatMap(Action.init) {
        case .options: .read
        case .settings where arguments["set"] == nil: .read
        default: .change
        }
    }

    private var store: PrintWorkspaceSettingsStore { model.printWorkspaceSettingsStore }

    func run(_ arguments: AgentArguments) async throws -> AgentReply {
        guard let action = try arguments.value("action", as: Action.self) else {
            throw AgentToolError("action is required")
        }
        if action == .applyTemplate {
            store.apply(try template(arguments).settings)
        }
        if let change = arguments["set"] { try apply(change) }
        switch action {
        case .settings, .applyTemplate: return AgentReply(try current())
        case .options: return AgentReply(options)
        case .export, .quickExport:
            return try run.start(try photos.resolve(arguments), module: .print, quick: action == .quickExport)
        case .saveTemplate:
            guard model.printLayoutTemplateStore.add(
                name: try arguments.string("template"), settings: store.templateSettings()
            ) != nil else { throw AgentToolError("the template could not be saved; the name may already be used") }
        case .deleteTemplate: model.printLayoutTemplateStore.delete(id: try template(arguments).id)
        }
        return AgentReply()
    }

    private func template(_ arguments: AgentArguments) throws -> PrintLayoutTemplate {
        try photos.match(
            try arguments.string("template"), in: model.printLayoutTemplateStore.templates,
            id: \.id, title: \.name, kind: "template"
        )
    }

    /// 화면에 보이는 인화 설정 전부를 담는 한 묶음. 겹쳐 쓴 뒤 다시 읽어 형식을 검증한다.
    private struct Settings: Codable {
        var paper_size: PrintPaperSize
        var orientation: PrintPaperOrientation
        var margin_mm: Double
        var perforation: PrintPerforationStyle
        var layout: PrintWorkspaceLayoutMode
        var sheet_color: PrintContactSheetBackground
        var paper_surface: String
        var rulers: Bool
        var ruler_unit: String
        var output_process: String
        var c_print_lab: String
        var c_print_paper: String
        var c_print_preview: Bool
        var c_print_paper_simulation: Bool
        var package: PrintPackageSettings
        var watermark: PrintWatermarkSettings
    }

    private func current() throws -> AgentJSON {
        var watermark = store.watermark
        watermark.logoPNGData = nil
        return try AgentJSON.encoding(Settings(
            paper_size: store.paperSize, orientation: store.orientation, margin_mm: store.marginMM,
            perforation: store.perforationStyle, layout: store.layoutMode, sheet_color: store.sheetColor,
            paper_surface: store.paperSurface.rawValue, rulers: store.showsRulers,
            ruler_unit: store.rulerUnit.rawValue, output_process: store.outputProcess.rawValue,
            c_print_lab: store.cPrintLabName, c_print_paper: store.cPrintPaperName,
            c_print_preview: store.cPrintPreviewEnabled,
            c_print_paper_simulation: store.cPrintPaperSimulationEnabled,
            package: store.packageSettings, watermark: watermark
        )).rounded
    }

    private func apply(_ change: AgentJSON) throws {
        let before = try current()
        let unknown = (change.objectValue ?? [:]).keys.filter { before[$0] == nil }
        guard unknown.isEmpty else {
            throw AgentToolError("unknown print setting \(unknown.sorted().joined(separator: ", ")); see print settings")
        }
        let settings: Settings
        do { settings = try before.merging(change).decoded(as: Settings.self) } catch {
            throw AgentToolError("a print setting has the wrong value; see print options")
        }
        guard let surface = PrintPaperSurface(rawValue: settings.paper_surface),
              let unit = PrintRulerUnit(rawValue: settings.ruler_unit),
              let process = PrintOutputProcess(rawValue: settings.output_process),
              settings.package.isValid, settings.watermark.isValid else {
            throw AgentToolError("a print setting is outside its allowed range; see print options")
        }
        var next = store.snapshot
        next.paperSize = settings.paper_size
        next.orientation = settings.orientation
        next.marginMM = settings.margin_mm
        next.perforationStyle = settings.perforation
        next.layoutMode = settings.layout
        next.sheetColor = settings.sheet_color
        next.paperSurface = surface
        next.showsRulers = settings.rulers
        next.rulerUnit = unit
        next.outputProcess = process
        next.cPrintLabName = settings.c_print_lab
        next.cPrintPaperName = settings.c_print_paper
        next.cPrintPreviewEnabled = settings.c_print_preview
        next.cPrintPaperSimulationEnabled = settings.c_print_paper_simulation
        next.packageSettings = settings.package
        next.watermark = settings.watermark
        next.watermark.isEnabled = settings.layout == .watermark || settings.watermark.isEnabled
        store.restore(next)
    }

    private var options: AgentJSON {
        func names<Value: CaseIterable & RawRepresentable>(_ type: Value.Type) -> AgentJSON where Value.RawValue == String {
            .array(type.allCases.map { .string($0.rawValue) })
        }
        return [
            "paper_size": names(PrintPaperSize.self),
            "orientation": names(PrintPaperOrientation.self),
            "perforation": names(PrintPerforationStyle.self),
            "layout": names(PrintWorkspaceLayoutMode.self),
            "sheet_color": names(PrintContactSheetBackground.self),
            "paper_surface": names(PrintPaperSurface.self),
            "ruler_unit": names(PrintRulerUnit.self),
            "output_process": names(PrintOutputProcess.self),
            "package.contentMode": names(PrintPackageContentMode.self),
            "package.pictureTemplate": names(PrintPicturePackageTemplate.self),
            "package.captionMode": names(PrintPackageCaptionMode.self),
            "package.captionAlignment": names(PrintPackageCaptionAlignment.self),
            "watermark.background": names(PrintWatermarkBackground.self),
            "watermark.bandHeightRatio": [
                .number(PrintWatermarkSettings.bandHeightRange.lowerBound),
                .number(PrintWatermarkSettings.bandHeightRange.upperBound),
            ],
            "watermark.placement": names(PrintWatermarkPlacement.self),
            "templates": .array(model.printLayoutTemplateStore.templates.map { .string($0.name) }),
        ]
    }
}
