import SwiftUI

/// 사진을 둘 이상 골랐을 때만 나오는 구역. 값을 맞추는 붙여넣기 바로 아래에서, 보고 있는 사진과
/// 선택한 다른 사진을 같은 양만큼 함께 옮긴다.
struct RelativeAdjustmentSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var frame: ScanFrame

    var body: some View {
        let count = model.framesForContextAction(frame).count
        if count > 1 {
            Section {
                // 오른쪽 인스펙터 카드와 같은 배치다. 구분선 없이 쌓고 막대는 좌우 끝까지 쓴다.
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(RelativeAdjustment.allCases) { adjustment in
                        InspectorSlider(
                            model.text(adjustment.title),
                            value: Binding(
                                get: { frame.params[keyPath: adjustment.keyPath] },
                                set: { model.adjustSelection(of: frame, adjustment, to: $0) }
                            ),
                            range: adjustment.range,
                            positionScale: adjustment.positionScale
                        )
                        .padding(.vertical, 2)
                    }
                }
                .labelsHidden()
            } header: {
                sectionHeader(
                    model.text(AppLocalizedPhrase.relativeAdjustTitle),
                    systemImage: "plusminus",
                    trailing: "\(count)"
                )
            }
        }
    }
}
