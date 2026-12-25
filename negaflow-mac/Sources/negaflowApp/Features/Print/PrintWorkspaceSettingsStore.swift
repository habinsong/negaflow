import Chromabase
import Combine
import Foundation

enum PrintWorkspaceLayoutMode: String, CaseIterable, Codable, Sendable {
    case singleImage
    case contactSheet
    case picturePackage
    case customPackage
    case cyanotype
    case glassPlate
    case gelatin
    case watermark

    var packageMode: PrintPackageLayoutMode? {
        switch self {
        case .singleImage, .cyanotype, .glassPlate, .gelatin, .watermark: nil
        case .contactSheet: .contactSheet
        case .picturePackage: .picturePackage
        case .customPackage: .customPackage
        }
    }

    var usesIndividualPages: Bool {
        packageMode == nil
    }

    func usesVerticalPageStack(sourceCount: Int) -> Bool {
        usesIndividualPages && sourceCount > 1
    }

    var presentationStyle: PrintPresentationStyle {
        switch self {
        case .singleImage, .contactSheet, .picturePackage, .customPackage, .watermark:
            .standard
        case .cyanotype:
            .cyanotype
        case .glassPlate:
            .glassPlate
        case .gelatin:
            .gelatinSilver
        }
    }
}

enum PrintOutputProcess: String, CaseIterable, Codable, Sendable {
    case standard
    case cPrint
}

enum PrintPaperSurface: String, CaseIterable, Codable, Sendable {
    case glossy
    case matte
    case lustre
    case silk
}

enum PrintRulerUnit: String, CaseIterable, Codable, Sendable {
    case inches
    case centimeters
}

@MainActor
final class PrintWorkspaceSettingsStore: ObservableObject {
    private enum Keys {
        static let paperSize = "print.paperSize"
        static let orientation = "print.orientation"
        static let marginMM = "print.marginMM"
        static let perforationStyle = "print.perforationStyle"
        static let layoutMode = "print.layoutMode"
        static let packageSettings = "print.packageSettings"
        static let paperSurface = "print.paperSurface"
        static let showsRulers = "print.showsRulers"
        static let rulerUnit = "print.rulerUnit"
        static let outputProcess = "print.outputProcess"
        static let cPrintLabName = "print.cPrint.labName"
        static let cPrintPaperName = "print.cPrint.paperName"
        static let legacyCPrintPaperSurface = "print.cPrint.paperSurface"
        static let cPrintProofICCProfileData = "print.cPrint.proofICCProfileData"
        static let cPrintProofICCProfileName = "print.cPrint.proofICCProfileName"
        static let cPrintPreviewEnabled = "print.cPrint.previewEnabled"
        static let cPrintPaperSimulationEnabled = "print.cPrint.paperSimulationEnabled"
        static let watermark = "print.watermark"

        static func sheetColor(_ layoutMode: PrintWorkspaceLayoutMode) -> String {
            "print.sheetColor.\(layoutMode.rawValue)"
        }
    }

    private let defaults: UserDefaults
    private var isNormalizingContactSheetGeometry = false

    @Published var paperSize: PrintPaperSize {
        didSet {
            defaults.set(paperSize.rawValue, forKey: Keys.paperSize)
            normalizeContactSheetGeometry()
        }
    }

    @Published var orientation: PrintPaperOrientation {
        didSet {
            defaults.set(orientation.rawValue, forKey: Keys.orientation)
            normalizeContactSheetGeometry()
        }
    }

    @Published var marginMM: Double {
        didSet {
            let normalized = Self.normalizedMargin(marginMM)
            if normalized != marginMM {
                marginMM = normalized
            } else {
                defaults.set(normalized, forKey: Keys.marginMM)
                normalizeContactSheetGeometry()
            }
        }
    }

    @Published var perforationStyle: PrintPerforationStyle {
        didSet { defaults.set(perforationStyle.rawValue, forKey: Keys.perforationStyle) }
    }

    @Published var layoutMode: PrintWorkspaceLayoutMode {
        didSet {
            defaults.set(layoutMode.rawValue, forKey: Keys.layoutMode)
            sheetColor = Self.restoredSheetColor(for: layoutMode, defaults: defaults)
            normalizeContactSheetGeometry()
        }
    }

    @Published var sheetColor: PrintContactSheetBackground {
        didSet {
            defaults.set(sheetColor.rawValue, forKey: Keys.sheetColor(layoutMode))
        }
    }

    @Published var paperSurface: PrintPaperSurface {
        didSet { defaults.set(paperSurface.rawValue, forKey: Keys.paperSurface) }
    }

    @Published var showsRulers: Bool {
        didSet { defaults.set(showsRulers, forKey: Keys.showsRulers) }
    }

    @Published var rulerUnit: PrintRulerUnit {
        didSet { defaults.set(rulerUnit.rawValue, forKey: Keys.rulerUnit) }
    }

    @Published var packageSettings: PrintPackageSettings {
        didSet {
            normalizeContactSheetGeometry()
            guard packageSettings.isValid,
                  let data = try? JSONEncoder().encode(packageSettings) else { return }
            defaults.set(data, forKey: Keys.packageSettings)
        }
    }

    @Published var outputProcess: PrintOutputProcess {
        didSet { defaults.set(outputProcess.rawValue, forKey: Keys.outputProcess) }
    }

    @Published var cPrintLabName: String {
        didSet { defaults.set(cPrintLabName, forKey: Keys.cPrintLabName) }
    }

    @Published var cPrintPaperName: String {
        didSet { defaults.set(cPrintPaperName, forKey: Keys.cPrintPaperName) }
    }

    @Published var cPrintProofICCProfileData: Data? {
        didSet {
            if let cPrintProofICCProfileData {
                defaults.set(cPrintProofICCProfileData, forKey: Keys.cPrintProofICCProfileData)
            } else {
                defaults.removeObject(forKey: Keys.cPrintProofICCProfileData)
            }
        }
    }

    @Published var cPrintProofICCProfileName: String? {
        didSet {
            if let cPrintProofICCProfileName {
                defaults.set(cPrintProofICCProfileName, forKey: Keys.cPrintProofICCProfileName)
            } else {
                defaults.removeObject(forKey: Keys.cPrintProofICCProfileName)
            }
        }
    }

    @Published var cPrintPreviewEnabled: Bool {
        didSet { defaults.set(cPrintPreviewEnabled, forKey: Keys.cPrintPreviewEnabled) }
    }

    @Published var cPrintPaperSimulationEnabled: Bool {
        didSet {
            defaults.set(
                cPrintPaperSimulationEnabled,
                forKey: Keys.cPrintPaperSimulationEnabled
            )
        }
    }

    /// 사진 한 장씩 놓는 레이아웃의 촬영 정보 띠. 패키지(여러 장 한 판)에는 쓰지 않는다.
    @Published var watermark: PrintWatermarkSettings {
        didSet {
            guard watermark.isValid, let data = try? JSONEncoder().encode(watermark) else { return }
            defaults.set(data, forKey: Keys.watermark)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paperSize = defaults.string(forKey: Keys.paperSize)
            .flatMap(PrintPaperSize.init(rawValue:)) ?? .a4
        orientation = defaults.string(forKey: Keys.orientation)
            .flatMap(PrintPaperOrientation.init(rawValue:)) ?? .automatic
        let storedMargin = defaults.object(forKey: Keys.marginMM) as? Double
        marginMM = Self.normalizedMargin(storedMargin ?? 10)
        perforationStyle = defaults.string(forKey: Keys.perforationStyle)
            .flatMap(PrintPerforationStyle.init(rawValue:)) ?? .none
        let restoredLayoutMode = defaults.string(forKey: Keys.layoutMode)
            .flatMap(PrintWorkspaceLayoutMode.init(rawValue:)) ?? .singleImage
        layoutMode = restoredLayoutMode
        let restoredPackageSettings: PrintPackageSettings
        if let data = defaults.data(forKey: Keys.packageSettings),
           var decoded = try? JSONDecoder().decode(PrintPackageSettings.self, from: data),
           decoded.isValid {
            // "사진 한 장씩 반복"은 기억하지 않는다. 켜져 있으면 콘택트 시트가 선택한 나머지를
            // 버리고 첫 장만 채우는데, 다음 실행에서 그대로 살아나면 다중 선택이 사라진 것처럼
            // 보인다. 시작은 언제나 꺼진 상태이고, 필요하면 그 자리에서 켠다.
            decoded.repeatOnePhotoPerPage = false
            restoredPackageSettings = decoded
        } else {
            restoredPackageSettings = PrintPackageSettings()
        }
        packageSettings = restoredPackageSettings
        sheetColor = defaults.string(forKey: Keys.sheetColor(restoredLayoutMode))
            .flatMap(PrintContactSheetBackground.init(rawValue:))
            ?? (restoredLayoutMode == .contactSheet
                ? restoredPackageSettings.contactSheetBackground
                : Self.defaultSheetColor(for: restoredLayoutMode))
        paperSurface = (
            defaults.string(forKey: Keys.paperSurface)
                ?? defaults.string(forKey: Keys.legacyCPrintPaperSurface)
        )
        .flatMap(PrintPaperSurface.init(rawValue:)) ?? .matte
        showsRulers = defaults.object(forKey: Keys.showsRulers) as? Bool ?? false
        rulerUnit = defaults.string(forKey: Keys.rulerUnit)
            .flatMap(PrintRulerUnit.init(rawValue:)) ?? .inches
        // 출력 방식은 기억하지 않는다. C-Print 는 랩에 넘길 때만 켜는 특수 경로인데, 한 번 켠
        // 뒤 다음 실행에서도 켜져 있으면 일반 출력인 줄 알고 프루프가 걸린 결과를 받게 된다.
        outputProcess = .standard
        cPrintLabName = defaults.string(forKey: Keys.cPrintLabName) ?? ""
        cPrintPaperName = defaults.string(forKey: Keys.cPrintPaperName) ?? ""
        let storedCPrintProofData = defaults.data(forKey: Keys.cPrintProofICCProfileData)
        let storedCPrintProofName = defaults.string(forKey: Keys.cPrintProofICCProfileName)
        let validCPrintProofData: Data?
        if let data = storedCPrintProofData,
           SoftProof.rgbOutputColorSpace(fromICCData: data) != nil {
            validCPrintProofData = data
            cPrintProofICCProfileData = data
            cPrintProofICCProfileName = storedCPrintProofName
        } else {
            validCPrintProofData = nil
            cPrintProofICCProfileData = nil
            cPrintProofICCProfileName = nil
        }
        cPrintPreviewEnabled = validCPrintProofData != nil
            && defaults.bool(forKey: Keys.cPrintPreviewEnabled)
        cPrintPaperSimulationEnabled = defaults.bool(
            forKey: Keys.cPrintPaperSimulationEnabled
        )
        watermark = defaults.data(forKey: Keys.watermark)
            .flatMap { try? JSONDecoder().decode(PrintWatermarkSettings.self, from: $0) }
            .flatMap { $0.isValid ? $0 : nil }
            ?? PrintWatermarkSettings()
        normalizeContactSheetGeometry()
    }

    /// `photoAspectRatio` 는 "사진 비율" 용지가 따라갈 가로세로비다. 다른 용지에서는 무시된다.
    func compositionSettings(
        dpi: Int,
        photoAspectRatio: Double? = nil
    ) -> PrintCompositionSettings {
        PrintCompositionSettings(
            paperSize: paperSize,
            orientation: orientation,
            marginMM: marginMM,
            // 판은 72~600dpi 로만 만든다.
            dpi: dpi > 0 ? min(max(dpi, 72), 600) : 300,
            perforationStyle: perforationStyle,
            photoAspectRatio: photoAspectRatio,
            presentationStyle: layoutMode.presentationStyle,
            sheetBackground: sheetColor,
            watermark: layoutMode == .watermark ? enabledWatermark : nil
        )
    }

    private var enabledWatermark: PrintWatermarkSettings {
        var settings = watermark
        settings.isEnabled = true
        return settings
    }

    func effectivePackageSettings(sourceCount: Int? = nil) -> PrintPackageSettings? {
        guard let mode = layoutMode.packageMode else { return nil }
        var result = packageSettings
        result.mode = mode
        result.contactSheetBackground = sheetColor
        if mode == .customPackage, let sourceCount, sourceCount > 0 {
            let maximumSourceIndex = sourceCount - 1
            for index in result.customItems.indices {
                result.customItems[index].sourceIndex = min(
                    result.customItems[index].sourceIndex,
                    maximumSourceIndex
                )
            }
        }
        return result.isValid ? result : nil
    }

    func prepareDefaultCustomPackage(sourceCount: Int) {
        guard layoutMode == .customPackage,
              sourceCount > 1,
              sourceCount <= PrintPackageSettings.maximumCustomItemCount,
              packageSettings.customItems.count == 1,
              let defaultItem = packageSettings.customItems.first,
              defaultItem.sourceIndex == 0,
              defaultItem.pageIndex == 0,
              defaultItem.normalizedRect == CGRect(x: 0, y: 0, width: 1, height: 1),
              defaultItem.contentMode == .fit,
              !defaultItem.rotateToFit,
              defaultItem.zIndex == 0 else { return }

        let columns = Int(ceil(sqrt(Double(sourceCount))))
        let rows = (sourceCount + columns - 1) / columns
        let cellWidth = 1 / CGFloat(columns)
        let cellHeight = 1 / CGFloat(rows)
        var package = packageSettings
        package.customItems = (0..<sourceCount).map { sourceIndex in
            let row = sourceIndex / columns
            let column = sourceIndex % columns
            return PrintCustomPackageItem(
                sourceIndex: sourceIndex,
                normalizedRect: CGRect(
                    x: CGFloat(column) * cellWidth,
                    y: 1 - CGFloat(row + 1) * cellHeight,
                    width: cellWidth,
                    height: cellHeight
                ),
                zIndex: sourceIndex
            )
        }
        packageSettings = package
    }

    func apply(_ settings: PrintLayoutTemplateSettings) {
        guard settings.isValid else { return }
        paperSize = settings.paperSize
        orientation = settings.orientation
        marginMM = settings.marginMM
        perforationStyle = settings.perforationStyle
        layoutMode = settings.layoutMode
        packageSettings = settings.packageSettings
        // 예전 템플릿에는 종이 색·워터마크가 없다. 그때는 지금 값을 그대로 둔다.
        if let sheetColor = settings.sheetColor { self.sheetColor = sheetColor }
        if let watermark = settings.watermark { self.watermark = watermark }
    }

    func templateSettings() -> PrintLayoutTemplateSettings {
        PrintLayoutTemplateSettings(
            paperSize: paperSize,
            orientation: orientation,
            marginMM: marginMM,
            perforationStyle: perforationStyle,
            layoutMode: layoutMode,
            packageSettings: packageSettings,
            sheetColor: sheetColor,
            watermark: watermark
        )
    }

    private static func normalizedMargin(_ value: Double) -> Double {
        guard value.isFinite else { return 10 }
        return min(max(value, 0), 50)
    }

    private static func defaultSheetColor(
        for layoutMode: PrintWorkspaceLayoutMode
    ) -> PrintContactSheetBackground {
        layoutMode == .contactSheet ? .black : .white
    }

    private static func restoredSheetColor(
        for layoutMode: PrintWorkspaceLayoutMode,
        defaults: UserDefaults
    ) -> PrintContactSheetBackground {
        defaults.string(forKey: Keys.sheetColor(layoutMode))
            .flatMap(PrintContactSheetBackground.init(rawValue:))
            ?? defaultSheetColor(for: layoutMode)
    }

    private func normalizeContactSheetGeometry() {
        guard !isNormalizingContactSheetGeometry,
              layoutMode == .contactSheet,
              packageSettings.isValid else { return }
        isNormalizingContactSheetGeometry = true
        defer { isNormalizingContactSheetGeometry = false }

        var package = packageSettings
        let page = contactSheetPageDimensionsMM(package: package)
        let minimumCellWidthMM = 0.5
        let usesPerImageCaption = package.captionMode != .none
            && package.captionMode != .customText
        if usesPerImageCaption {
            let maximumCaptionHeight = max(
                0,
                page.height / Double(package.contactRows) - 0.5
            )
            package.captionHeightMM = min(package.captionHeightMM, maximumCaptionHeight)
        }
        let minimumCellHeightMM = usesPerImageCaption
            ? package.captionHeightMM + 0.5
            : 0.5
        let maximumMargin = max(
            0,
            min(
                50,
                (page.width - Double(package.contactColumns) * minimumCellWidthMM) / 2,
                (page.height - Double(package.contactRows) * minimumCellHeightMM) / 2
            )
        )
        let normalizedMargin = min(Self.normalizedMargin(marginMM), maximumMargin)
        let availableGapWidth = max(
            0,
            page.width
                - 2 * normalizedMargin
                - Double(package.contactColumns) * minimumCellWidthMM
        )
        let availableGapHeight = max(
            0,
            page.height
                - 2 * normalizedMargin
                - Double(package.contactRows) * minimumCellHeightMM
        )
        let maximumHorizontalSpacing = package.contactColumns > 1
            ? availableGapWidth / Double(package.contactColumns - 1)
            : 25
        let maximumVerticalSpacing = package.contactRows > 1
            ? availableGapHeight / Double(package.contactRows - 1)
            : 25
        package.horizontalSpacingMM = min(
            package.horizontalSpacingMM,
            maximumHorizontalSpacing,
            25
        )
        package.verticalSpacingMM = min(
            package.verticalSpacingMM,
            maximumVerticalSpacing,
            25
        )

        if marginMM != normalizedMargin {
            marginMM = normalizedMargin
        }
        if packageSettings != package {
            packageSettings = package
        }
    }

    private func contactSheetPageDimensionsMM(package: PrintPackageSettings) -> CGSize {
        let base = paperSize.dimensionsMM
        let isLandscape: Bool
        switch orientation {
        case .automatic:
            isLandscape = package.contactColumns >= package.contactRows
        case .portrait:
            isLandscape = false
        case .landscape:
            isLandscape = true
        }
        return isLandscape
            ? CGSize(width: max(base.width, base.height), height: min(base.width, base.height))
            : CGSize(width: min(base.width, base.height), height: max(base.width, base.height))
    }
}
