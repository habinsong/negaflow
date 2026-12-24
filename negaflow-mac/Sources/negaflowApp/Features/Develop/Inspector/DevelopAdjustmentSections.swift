import SwiftUI
import Chromabase

/// 조정 구역이 화면에 보여 주는 값. 이것이 같으면 다시 계산하지 않는다.
///
/// 사진 객체는 현상 결과·썸네일·진행 상태가 바뀔 때도 알린다. 그때마다 슬라이더 수십 개를 다시
/// 만들면 사진 한 장을 넘기는 동안 같은 패널을 열 번 넘게 계산한다. 바인딩은 읽는 시점의 값을
/// 돌려주므로 비교에 쓸 수 없어, 만든 시점의 값을 따로 들고 있는다.
struct DevelopAdjustmentDisplayState: Equatable {
    let frameID: ObjectIdentifier
    let params: DevelopParameters
    let expandedPanel: InspectorPanel?
    let isBWToningAvailable: Bool
    let debugMetricsText: String?
    let debugOverlayEnabled: Bool
    let debugOverlayStage: DevelopDebugStage
    let neutralPickerActive: Bool
}

/// 조정 구역이 값을 읽고 쓰는 통로.
///
/// 화면의 저장 속성으로 `Binding` 을 두면 SwiftUI 는 `==` 와 상관없이 매번 바뀐 것으로 본다. 한 겹
/// 싸 두면 비교는 `DevelopAdjustmentDisplayState` 만으로 정해진다.
struct DevelopAdjustmentBindings {
    let debugOverlayEnabled: Binding<Bool>
    let debugOverlayStage: Binding<DevelopDebugStage>
    let pointCurves: Binding<PointCurves>
    let colorMixer: Binding<ColorMixer>
    let colorGrading: Binding<ColorGrading>
    let bwToning: Binding<BWToning>
    let noiseReductionEnabled: Binding<Bool>
}

struct DevelopAdjustmentSections: View, Equatable {
    @EnvironmentObject private var model: AppModel

    let displayState: DevelopAdjustmentDisplayState
    let frame: ScanFrame

    let focusedSlider: FocusState<InspectorSliderFocus?>.Binding
    let bindings: DevelopAdjustmentBindings

    let toneBinding: (WritableKeyPath<DevelopParameters, Double>) -> Binding<Double>
    let batchWBBinding: (WritableKeyPath<DevelopParameters, Double>) -> Binding<Double>
    let toggleNeutralPicker: () -> Void
    let resetWhiteBalance: () -> Void
    let calibrationBinding: (WritableKeyPath<CalibrationAdjust, Double>) -> Binding<Double>
    let toggle: (InspectorPanel) -> Void
    let reset: (InspectorPanel) -> Void
    let onAdjustmentChange: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.displayState == rhs.displayState
    }

    private static let defaults = DevelopParameters()

    private var expandedPanel: InspectorPanel? { displayState.expandedPanel }
    private var isBWToningAvailable: Bool { displayState.isBWToningAvailable }
    private var debugMetricsText: String? { displayState.debugMetricsText }
    private var neutralPickerActive: Bool { displayState.neutralPickerActive }
    private var showNoiseReductionStrength: Bool { displayState.params.noiseReduction > 1e-3 }

    var body: some View {
        basicToneSection
        toneCurveSection
        colorSection
        colorMixerSection
        colorGradingSection
        if isBWToningAvailable {
            bwToningSection
        }
        calibrationSection
        transformSection
        detailSection
            if model.developerMode {
                debugSection
            }
    }

    private var basicToneSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.basicTone),
            systemImage: "slider.horizontal.3",
            isExpanded: expandedPanel == .tone,
            toggle: { toggle(.tone) },
            reset: { reset(.tone) }
        ) {
            InspectorSlider(model.text(AppLocalizedPhrase.exposure), value: toneBinding(\.exposure), range: DevelopToneRange.exposure, focusID: .exposure, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.contrast), value: toneBinding(\.contrast), range: -1...1, focusID: .contrast, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.toneHighlights), value: toneBinding(\.highlight), range: -1...1, focusID: .highlight, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.shadows), value: toneBinding(\.shadow), range: -1...1, focusID: .shadow, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.whites), value: toneBinding(\.whites), range: DevelopToneRange.whites, focusID: .whites, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.blacks), value: toneBinding(\.blacks), range: DevelopToneRange.blacks, focusID: .blacks, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.density), value: toneBinding(\.density), range: -1...1, focusID: .density, focusedSlider: focusedSlider)
        }
    }

    private var toneCurveSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.toneCurve),
            systemImage: "point.topleft.down.curvedto.point.bottomright.up",
            isExpanded: expandedPanel == .curve,
            toggle: { toggle(.curve) },
            reset: { reset(.curve) }
        ) {
            InspectorSlider(model.text(AppLocalizedPhrase.toneHighlights), value: toneBinding(\.curveHighlights), range: -1...1, focusID: .curveHighlights, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.lights), value: toneBinding(\.curveLights), range: -1...1, focusID: .curveLights, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.darks), value: toneBinding(\.curveDarks), range: -1...1, focusID: .curveDarks, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.shadows), value: toneBinding(\.curveShadows), range: -1...1, focusID: .curveShadows, focusedSlider: focusedSlider)
            Divider().opacity(0.4).padding(.vertical, 2)
            ToneCurveEditor(curves: bindings.pointCurves, onChange: onAdjustmentChange)
        }
    }

    private var colorSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.color),
            systemImage: "eyedropper.halffull",
            isExpanded: expandedPanel == .color,
            toggle: { toggle(.color) },
            reset: { reset(.color) }
        ) {
            InspectorActionPill(
                title: model.text(AppLocalizedPhrase.pickNeutral),
                help: model.text(AppLocalizedPhrase.pickNeutralHelp),
                resetTitle: model.text(AppLocalizedPhrase.reset),
                isActive: neutralPickerActive,
                action: toggleNeutralPicker,
                reset: resetWhiteBalance
            )
            InspectorSlider(model.text(AppLocalizedPhrase.warmth), value: batchWBBinding(\.warmth), range: -WhiteBalanceGains.maximum...WhiteBalanceGains.maximum, focusID: .warmth, focusedSlider: focusedSlider, positionScale: .whiteBalance)
            InspectorSlider(model.text(AppLocalizedPhrase.tint), value: batchWBBinding(\.tint), range: -WhiteBalanceGains.maximum...WhiteBalanceGains.maximum, focusID: .tint, focusedSlider: focusedSlider, positionScale: .whiteBalance)
            InspectorSlider(model.text(AppLocalizedPhrase.vibrance), value: toneBinding(\.vibrance), range: -1...1, focusID: .vibrance, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.saturation), value: toneBinding(\.saturation), range: -1...1, focusID: .saturation, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.colorDepth), value: toneBinding(\.colorDepth), range: -1...1, focusID: .colorDepth, focusedSlider: focusedSlider)
        }
    }

    private var colorMixerSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.colorMixer),
            systemImage: "circle.hexagongrid.fill",
            isExpanded: expandedPanel == .colorMixer,
            toggle: { toggle(.colorMixer) },
            reset: { reset(.colorMixer) }
        ) {
            ColorMixerSection(mixer: bindings.colorMixer, onChange: onAdjustmentChange)
        }
    }

    private var colorGradingSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.colorGrading),
            systemImage: "paintpalette",
            isExpanded: expandedPanel == .colorGrading,
            toggle: { toggle(.colorGrading) },
            reset: { reset(.colorGrading) }
        ) {
            ColorGradingSection(grading: bindings.colorGrading, onChange: onAdjustmentChange)
        }
    }

    private var bwToningSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.bwToning),
            systemImage: "circle.righthalf.filled",
            isExpanded: expandedPanel == .bwToning,
            toggle: { toggle(.bwToning) },
            reset: { reset(.bwToning) }
        ) {
            BWToningSection(toning: bindings.bwToning, onChange: onAdjustmentChange)
        }
    }

    private var calibrationSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.calibration),
            systemImage: "camera.filters",
            isExpanded: expandedPanel == .calibration,
            toggle: { toggle(.calibration) },
            reset: { reset(.calibration) }
        ) {
            calibrationPrimary(model.text(AppLocalizedPhrase.redPrimary), hue: \.redHue, sat: \.redSat)
            Divider().opacity(0.35)
            calibrationPrimary(model.text(AppLocalizedPhrase.greenPrimary), hue: \.greenHue, sat: \.greenSat)
            Divider().opacity(0.35)
            calibrationPrimary(model.text(AppLocalizedPhrase.bluePrimary), hue: \.blueHue, sat: \.blueSat)
        }
    }

    private var transformSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.transform),
            systemImage: "perspective",
            isExpanded: expandedPanel == .transform,
            toggle: { toggle(.transform) },
            reset: { reset(.transform) }
        ) {
            TransformSection(frame: frame)
        }
    }

    private var detailSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.detailEffects),
            systemImage: "camera.macro",
            isExpanded: expandedPanel == .detail,
            toggle: { toggle(.detail) },
            reset: { reset(.detail) }
        ) {
            InspectorRow(model.text(AppLocalizedPhrase.noiseReduction)) {
                Toggle("", isOn: bindings.noiseReductionEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if showNoiseReductionStrength {
                InspectorSlider(model.text(AppLocalizedPhrase.noiseReductionStrength), value: toneBinding(\.noiseReduction), range: 0.05...1, focusID: .noiseReduction, focusedSlider: focusedSlider)
                InspectorSlider(model.text(AppLocalizedPhrase.noiseReductionLuminance), value: toneBinding(\.noiseReductionLuma), range: 0...1, focusID: .noiseReductionLuma, focusedSlider: focusedSlider, doubleClickResetValue: Self.defaults.noiseReductionLuma)
                InspectorSlider(model.text(AppLocalizedPhrase.noiseReductionColor), value: toneBinding(\.noiseReductionChroma), range: 0...1, focusID: .noiseReductionChroma, focusedSlider: focusedSlider, doubleClickResetValue: Self.defaults.noiseReductionChroma)
                InspectorSlider(model.text(AppLocalizedPhrase.noiseReductionDarkTones), value: toneBinding(\.noiseReductionDarkTone), range: 0...1, focusID: .noiseReductionDarkTone, focusedSlider: focusedSlider, doubleClickResetValue: Self.defaults.noiseReductionDarkTone)
                InspectorSlider(model.text(AppLocalizedPhrase.noiseReductionDetail), value: toneBinding(\.noiseReductionDetail), range: 0...1, focusID: .noiseReductionDetail, focusedSlider: focusedSlider, doubleClickResetValue: Self.defaults.noiseReductionDetail)
                InspectorSlider(model.text(AppLocalizedPhrase.noiseReductionGrainProtect), value: toneBinding(\.noiseReductionGrainProtect), range: 0...1, focusID: .noiseReductionGrainProtect, focusedSlider: focusedSlider, doubleClickResetValue: Self.defaults.noiseReductionGrainProtect)
            }
            InspectorSlider(model.text(AppLocalizedPhrase.grain), value: toneBinding(\.grain), range: 0...1, focusID: .grain, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.sharpness), value: toneBinding(\.sharpness), range: 0...1, focusID: .sharpness, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.clarity), value: toneBinding(\.clarity), range: -1...1, focusID: .clarity, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.halation), value: toneBinding(\.halation), range: 0...1, focusID: .halation, focusedSlider: focusedSlider)
            InspectorSlider(model.text(AppLocalizedPhrase.vignette), value: toneBinding(\.vignette), range: -1...1, focusID: .vignette, focusedSlider: focusedSlider)
        }
    }

    private var debugSection: some View {
        WorkflowSection(
            title: model.text(AppLocalizedPhrase.developerDebug),
            systemImage: "waveform.path.ecg.rectangle",
            isExpanded: expandedPanel == .debug,
            toggle: { toggle(.debug) },
            reset: nil
        ) {
            InspectorRow(model.text(AppLocalizedPhrase.debugOverlay)) {
                Toggle("", isOn: bindings.debugOverlayEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            InspectorRow(model.text(AppLocalizedPhrase.stage)) {
                Picker(model.text(AppLocalizedPhrase.stage), selection: bindings.debugOverlayStage) {
                    ForEach(DevelopDebugStage.allCases, id: \.self) { stage in
                        Text(stage.displayName).tag(stage)
                    }
                }
                .labelsHidden()
                .disabled(!displayState.debugOverlayEnabled)
            }
            if let debugMetricsText {
                Text(debugMetricsText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(AppTypography.minimumScaleFactor)
                    .allowsTightening(true)
            }
        }
    }

    private func calibrationPrimary(
        _ title: String,
        hue: WritableKeyPath<CalibrationAdjust, Double>,
        sat: WritableKeyPath<CalibrationAdjust, Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            InspectorSlider(model.text(AppLocalizedPhrase.hue), value: calibrationBinding(hue), range: -1...1)
            InspectorSlider(model.text(AppLocalizedPhrase.saturation), value: calibrationBinding(sat), range: -1...1)
        }
    }
}
