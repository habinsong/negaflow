import CoreGraphics
import CoreImage

/// 그림을 줄이는 한 곳이다.
///
/// `CILanczosScaleTransform` 을 그대로 쓰면 필터가 그림 밖을 투명으로 읽어 네 변의 첫 화소가 6% 어두워지고,
/// 크기가 정수로 떨어지지 않으면(3000×2000 → 1000×666.67) 올림한 마지막 줄에 그 소수만큼의 알파만 남는다.
/// 알파를 버리는 내보내기에서는 사진 가장자리에 어두운 선이 됐다(2026-12-24 실측 0.500 → 0.333).
/// 가장자리를 늘린 뒤 출력 화소 수에 정확히 맞춰 줄인다. Windows `resample_working_image_lanczos3` 과 같은 규칙이다.
///
/// 늘리기 전에 통과 커널을 거친다. 알파 칸이 없는 3채널 CGImage 를 곧바로 `clampedToExtent` 로 늘리면
/// 뒤따르는 Lanczos·흐림 필터가 안쪽 화소까지 틀리게 읽는다(macOS 27.0 실측 최대 0.2, 테두리 0.56).
/// 커널을 한 번 거친 그림과 4채널 CGImage 는 정확하다.
public enum ImageDownscale {
    /// 긴 변을 `longEdge` 로 줄여 원점에 둔다. 이미 그보다 작으면 그대로 돌려준다.
    public static func lanczos(_ image: CIImage, longEdge: CGFloat) -> CIImage {
        let extent = image.extent
        let current = max(extent.width, extent.height)
        guard longEdge.isFinite, longEdge >= 1, current.isFinite, current > longEdge,
              min(extent.width, extent.height) > 0 else { return image }
        let width = max(1, (extent.width * longEdge / current).rounded())
        let height = max(1, (extent.height * longEdge / current).rounded())
        let scale = height / extent.height
        let source = ChromabaseMetalKernels.colorKernel(named: "passThrough")?
            .apply(extent: extent, arguments: [image]) ?? image
        return source
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: width / extent.width / scale,
            ])
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// 그림의 `source` 영역(없으면 전체)이 `rect` 를 정확히 채우도록 놓는다. 인화 용지의 칸과 채우기 자르기는 화소
    /// 경계에 떨어지지 않으므로 반올림하지 않는다. 먼저 자르고 그 `extent` 로 배율을 구하면 안 된다 — Core Image 는
    /// 소수로 자른 그림의 크기를 정수로 넓혀 알려 주어 사진이 칸을 다 채우지 못한다.
    ///
    /// 줄이는 자리에 `transformed(by:)` 를 쓰면 원본 화소를 건너뛰며 읽어, 원본 크기로 현상한 사진을 작은 칸에
    /// 넣을 때 잔무늬가 굵은 줄로 바뀐다. 소수 자리 이동은 줄이기 전에 넣어 출력 화소에서 한 번 더 흐려지지 않게 한다.
    static func placed(_ image: CIImage, from source: CGRect? = nil, in rect: CGRect) -> CIImage {
        let area = source ?? image.extent
        let scaleX = rect.width / area.width, scaleY = rect.height / area.height
        guard min(scaleX, scaleY) < 1, scaleX > 0, scaleY > 0 else {
            return image.clampedToExtent().transformed(by: CGAffineTransform(
                a: scaleX, b: 0, c: 0, d: scaleY,
                tx: rect.minX - area.minX * scaleX, ty: rect.minY - area.minY * scaleY
            )).cropped(to: rect)
        }
        let passed = ChromabaseMetalKernels.colorKernel(named: "passThrough")?
            .apply(extent: image.extent, arguments: [image]) ?? image
        return passed
            .clampedToExtent()
            .transformed(by: CGAffineTransform(
                translationX: rect.minX / scaleX - area.minX, y: rect.minY / scaleY - area.minY
            ))
            .applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scaleY,
                kCIInputAspectRatioKey: scaleX / scaleY,
            ])
            .cropped(to: rect)
    }
}
