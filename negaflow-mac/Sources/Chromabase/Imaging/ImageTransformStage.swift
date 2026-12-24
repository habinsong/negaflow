import CoreGraphics
import CoreImage
import Foundation

/// 원근 보정 뒤 원본이 닿지 않는 자리를 무엇으로 둘지.
///
/// 이 자리는 "데이터 없음"이다. 흰색으로 구워 버리면 뒤의 모든 소비자가 진짜 흰 화소와 구분하지
/// 못한다 — 투명해야 할 색역·클리핑 오버레이가 사진을 덮는 흰 판이 되고, 히스토그램·클리핑 경고·
/// 자동 톤/화이트 밸런스가 빈 곳을 하이라이트로 셌다. 그래서 기본값을 두지 않고 부르는 쪽이 고른다.
public enum ImageTransformFill: Sendable {
    /// 알파 0. 화면 표시·분석·오버레이. 표시하는 쪽이 필요하면 뒤에 흰 바탕을 깐다.
    case transparent
    /// 불투명한 흰색. 알파를 담지 않는 결과물(내보내기 인코딩, 썸네일 파일)만 쓴다.
    case white
}

/// 뒤집기 → 90° 회전 → 원근·수평 보정 → 자르기. 결과의 원점은 (0,0), 크기는 정수이고 원본이 있는
/// 자리의 화소는 모두 불투명하다.
public enum ImageTransformStage {
    public static func apply(to image: CIImage, transform: ImageTransform, fill: ImageTransformFill) -> CIImage {
        var img = oriented(normalize(image), transform: transform)
        if let resample = ImageTransformResample(transform: transform, orientedSize: img.extent.size),
           let corrected = resample.apply(to: img, fill: fill) {
            img = corrected
        }
        if let crop = transform.cropRect {
            img = normalize(img.cropped(to: cropPixels(crop, in: img.extent.size)))
        }
        return img
    }

    private static func oriented(_ image: CIImage, transform: ImageTransform) -> CIImage {
        var img = image
        if transform.flipHorizontal {
            img = applyAffine(img, CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: img.extent.width, ty: 0))
        }
        if transform.flipVertical {
            img = applyAffine(img, CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: img.extent.height))
        }
        let size = img.extent.size
        switch transform.rotation {
        case .deg0:
            return img
        case .deg90:
            return applyAffine(img, CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.width))
        case .deg180:
            return applyAffine(img, CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: size.width, ty: size.height))
        case .deg270:
            return applyAffine(img, CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0))
        }
    }

    /// 정규화 자르기(y 위)를 화소 경계로 넓힌 사각형. 화소 중간에서 자르면 Core Image 가 테두리 화소에
    /// 덮인 비율만큼의 알파를 주어, 알파를 버리는 내보내기에서 1화소짜리 어두운 선이 된다(값 0.5 인
    /// 면의 테두리가 0.07~0.38 로 저장됐다). 뒤집기·회전으로 다시 쓴 자르기는 화소 경계에서 부동소수점 오차만큼
    /// 벗어나므로, 경계에 아주 가까운 값은 경계로 본다(1−1/6−1/2 의 6 배가 1.9999… 라 한 줄이 더 붙는다).
    /// Windows `plan_image_transform_gather` 와 같은 식이다.
    static func cropPixels(_ crop: SIMD4<Double>, in size: CGSize) -> CGRect {
        let w = Double(size.width), h = Double(size.height)
        let slack = 1e-6
        let left = min(max((crop.x * w + slack).rounded(.down), 0), w - 1)
        let top = min(max(((1 - crop.y - crop.w) * h + slack).rounded(.down), 0), h - 1)
        let right = min(max(((crop.x + crop.z) * w - slack).rounded(.up), left + 1), w)
        let bottom = min(max(((1 - crop.y) * h - slack).rounded(.up), top + 1), h)
        return CGRect(x: left, y: h - bottom, width: right - left, height: bottom - top)
    }

    private static func applyAffine(_ image: CIImage, _ transform: CGAffineTransform) -> CIImage {
        normalize(image.transformed(by: transform))
    }

    private static func normalize(_ image: CIImage) -> CIImage {
        let extent = image.extent.integral
        let origin = CGRect(origin: .zero, size: extent.size)
        guard extent.origin != .zero else { return image.cropped(to: origin) }
        return image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .cropped(to: origin)
    }
}
