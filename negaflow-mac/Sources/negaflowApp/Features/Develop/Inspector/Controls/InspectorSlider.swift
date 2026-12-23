import SwiftUI
import AppKit
import Chromabase

struct InspectorSlider: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let focusID: InspectorSliderFocus?
    let focusedSlider: FocusState<InspectorSliderFocus?>.Binding?
    let doubleClickResetValue: Double?
    /// 0...1 값을 퍼센트로 보여주고 퍼센트로 입력받는다.
    let showsPercent: Bool
    /// 손잡이 위치를 거듭제곱 눈금으로 쓴다(대칭 범위 전용). nil 이면 선형.
    let positionScale: SliderPositionScale?

    init(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        focusID: InspectorSliderFocus? = nil,
        focusedSlider: FocusState<InspectorSliderFocus?>.Binding? = nil,
        doubleClickResetValue: Double? = 0,
        showsPercent: Bool = false,
        positionScale: SliderPositionScale? = nil
    ) {
        self.title = title
        self._value = value
        self.range = range
        self.focusID = focusID
        self.focusedSlider = focusedSlider
        self.doubleClickResetValue = doubleClickResetValue
        self.showsPercent = showsPercent
        self.positionScale = positionScale
    }

    @State private var access = InspectorSliderAccess()

    var body: some View {
        let _ = access.adopt(value: $value, focusedSlider: focusedSlider)
        InspectorSliderContent(
            title: title,
            value: value,
            range: range,
            focusID: focusedSlider == nil ? nil : focusID,
            hasFocusPadding: focusID != nil,
            doubleClickResetValue: doubleClickResetValue,
            showsPercent: showsPercent,
            positionScale: positionScale,
            keyboardHelp: model.text(AppLocalizedPhrase.sliderKeyboardHelp),
            access: access
        )
        .equatable()
    }
}

/// 슬라이더가 값을 쓰는 통로.
///
/// `Binding` 은 만들 때마다 다른 값으로 취급돼, 화면에 그대로 두면 숫자가 같은 슬라이더도 매번 다시
/// 그려진다. 통로만 최신 것으로 갈아 끼우고, 다시 그릴지는 보이는 값으로 정한다. 사진이 바뀌면 값이
/// 같아도 통로는 새 사진을 가리킨다.
@MainActor
private final class InspectorSliderAccess {
    private(set) var value: Binding<Double>?
    private(set) var focusedSlider: FocusState<InspectorSliderFocus?>.Binding?

    nonisolated init() {}

    func adopt(value: Binding<Double>, focusedSlider: FocusState<InspectorSliderFocus?>.Binding?) {
        self.value = value
        self.focusedSlider = focusedSlider
    }
}

private struct InspectorSliderContent: View, Equatable {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let focusID: InspectorSliderFocus?
    let hasFocusPadding: Bool
    let doubleClickResetValue: Double?
    let showsPercent: Bool
    let positionScale: SliderPositionScale?
    let keyboardHelp: String
    let access: InspectorSliderAccess

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.access === rhs.access
            && lhs.value == rhs.value
            && lhs.title == rhs.title
            && lhs.range == rhs.range
            && lhs.focusID == rhs.focusID
            && lhs.hasFocusPadding == rhs.hasFocusPadding
            && lhs.doubleClickResetValue == rhs.doubleClickResetValue
            && lhs.showsPercent == rhs.showsPercent
            && lhs.positionScale == rhs.positionScale
            && lhs.keyboardHelp == rhs.keyboardHelp
    }

    @ViewBuilder
    var body: some View {
        if let focusID, let focusedSlider = access.focusedSlider {
            sliderContent
                .focusable(true)
                .focusEffectDisabled()
                .focused(focusedSlider, equals: focusID)
                .onTapGesture { focusedSlider.wrappedValue = focusID }
                .help(keyboardHelp)
        } else {
            sliderContent
        }
    }

    private var binding: Binding<Double> {
        Binding(
            get: { access.value?.wrappedValue ?? value },
            set: { access.value?.wrappedValue = $0 }
        )
    }

    private var sliderContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                Spacer()
                if showsPercent {
                    EditableSliderValueText(
                        value: value,
                        displayText: percentControlText(value),
                        inputRange: (range.lowerBound * 100)...(range.upperBound * 100),
                        inputText: { percentInputText($0) },
                        onCommit: { binding.wrappedValue = $0 / 100 }
                    )
                } else {
                    EditableSliderValueText(
                        value: value,
                        displayText: signedControlText(value),
                        inputRange: range,
                        onCommit: { binding.wrappedValue = $0 }
                    )
                }
            }
            if let positionScale {
                ResettableSlider(
                    value: Binding(
                        get: { positionScale.position(for: binding.wrappedValue) },
                        set: { binding.wrappedValue = positionScale.value(for: $0) }
                    ),
                    in: -1...1,
                    resetValue: doubleClickResetValue.map { positionScale.position(for: $0) }
                )
                .accessibilityLabel(title)
            } else {
                ResettableSlider(value: binding, in: range, resetValue: doubleClickResetValue)
                    .accessibilityLabel(title)
            }
        }
        .padding(.vertical, hasFocusPadding ? 2 : 0)
        .padding(.horizontal, hasFocusPadding ? 4 : 0)
    }
}
