import Chromabase
import Foundation

/// 선택한 사진들을 같은 양만큼 함께 움직일 수 있는 값.
///
/// 붙여넣기는 값을 똑같이 맞추므로 한 장씩 잡아 둔 차이가 사라진다. 여기서는 보고 있는 사진이
/// 움직인 만큼만 다른 사진에 더해 차이를 남긴다. 입력 감마와 베이스는 사진의 해석을 바꾸는 값이라
/// 넣지 않는다.
enum RelativeAdjustment: String, CaseIterable, Identifiable {
    case exposure
    case density
    case warmth
    case tint

    var id: Self { self }

    var keyPath: WritableKeyPath<DevelopParameters, Double> {
        switch self {
        case .exposure: \.exposure
        case .density: \.density
        case .warmth: \.warmth
        case .tint: \.tint
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .exposure: DevelopToneRange.exposure
        case .density: -1...1
        case .warmth, .tint: -WhiteBalanceGains.maximum...WhiteBalanceGains.maximum
        }
    }

    /// 기본 톤·색상 구역의 같은 슬라이더와 같은 눈금.
    var positionScale: SliderPositionScale? {
        switch self {
        case .exposure, .density: nil
        case .warmth, .tint: .whiteBalance
        }
    }

    var title: AppLocalizedPhrase {
        switch self {
        case .exposure: .exposure
        case .density: .density
        case .warmth: .warmth
        case .tint: .tint
        }
    }

    /// 범위 안으로 자른 새 값. 더하고 빼며 생긴 이진 소수의 끝자리 오차만 떼어 내고, 사진이 갖고
    /// 있던 소수 자리는 남긴다.
    func adjusted(_ value: Double, by delta: Double) -> Double {
        let sum = ((value + delta) * 1e9).rounded() / 1e9
        return min(max(sum, range.lowerBound), range.upperBound)
    }
}

/// 이어지는 끌기 한 번.
///
/// 사진마다 시작 값을 붙들고 있어서, 끄는 도중 범위 끝에 닿았다 돌아와도 사진 사이의 차이가 그대로
/// 돌아온다. 시작 값과 되돌리기 한 칸은 이 조작이 끝날 때까지 바뀌지 않는다.
struct RelativeAdjustmentGesture {
    let adjustment: RelativeAdjustment
    let frameIDs: [UUID]
    let startValues: [Double]
    /// 마지막으로 넣은 상태. 그사이 되돌리기나 다른 편집이 끼면 달라진다.
    var applied: [FrameEditSnapshot]
    var expires: Date

    func continues(
        _ adjustment: RelativeAdjustment,
        frameIDs: [UUID],
        current: [FrameEditSnapshot],
        now: Date
    ) -> Bool {
        self.adjustment == adjustment && now < expires
            && self.frameIDs == frameIDs && applied == current
    }
}
