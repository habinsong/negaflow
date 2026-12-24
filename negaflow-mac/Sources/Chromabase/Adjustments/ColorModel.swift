import Foundation
import CoreImage

// MARK: - ColorModel (plan §8.8)
//
// warmth / tint / colorDepth(채도) / 채널 균형.
// 네거티브 반전 직후와 톤 매핑 전에 적용된다.
public enum ColorModel {
    public static func apply(to image: CIImage, params: DevelopParameters) -> CIImage {
        var img = image

        // Warmth(온도, + = 따뜻하게 R↑ B↓) · Tint(녹/마젠타, + = 녹색). 휘도 중립 게인 하나로 적용한다
        // (WhiteBalanceGains — ±1 까지 예전 채널비, 그 너머는 로그 연장).
        if let wb = WhiteBalanceGains.gains(warmth: params.warmth, tint: params.tint) {
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(wb.x), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(wb.y), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(wb.z), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }

        // Color depth / saturation. 둘 다 휘도 앵커 크로마 배율이고, 키우는 쪽은 채널이 0 또는
        // 1 에 닿기 전에 접는다(BoundedChromaScale). 줄이는 쪽과 [0,1] 안에 머무는 결과는 이전과
        // 사실상 같다(차이 ≤ 1.2e-4, 근거는 BoundedChromaScale 주석).
        if abs(params.colorDepth) > 1e-3 {
            img = BoundedChromaScale.apply(to: img, factor: 1.0 + params.colorDepth * 0.35)
        }

        if abs(params.vibrance) > 1e-3 {
            img = BoundedChromaScale.applyVibrance(to: img, amount: params.vibrance * 0.8)
        }

        if abs(params.saturation) > 1e-3 {
            img = BoundedChromaScale.apply(to: img, factor: 1.0 + params.saturation * 0.6)
        }

        if abs(params.redPrimary) > 1e-3 || abs(params.greenPrimary) > 1e-3 || abs(params.bluePrimary) > 1e-3 {
            let r = 1.0 + params.redPrimary * 0.32
            let g = 1.0 + params.greenPrimary * 0.32
            let b = 1.0 + params.bluePrimary * 0.32
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(r), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(g), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(b), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ])
        }

        return img
    }

}

// MARK: - TextureStage (plan §8.10 texture)
//
// Clarity / Sharpness / Grain / Halation / Vignette.
//
// 반경과 입자 크기는 모두 긴 변 6000 화소에서 잰 값을 그림 크기에 맞춰 줄인다. 화면용 축소본과 내보낸
// 파일을 같은 크기로 보면 같은 그림이다.
public enum TextureStage {
    /// `region` 은 크롭이 남긴 원본의 영역이다. 비네트는 잘려 나간 곳이 아니라 보이는 그림의 중심에서 잰다.
    public static func apply(
        to image: CIImage,
        params: DevelopParameters,
        region: AnalysisRegion? = nil
    ) -> CIImage {
        let extent = image.extent
        // 부분 대비 → 선명도 → 그레인 순서다. 그레인은 합성 질감이라 앞의 두 단계가 키우지 않게
        // 마지막에 얹는다.
        var img = DetailEnhancement.localContrast(image, clarity: params.clarity)
        img = DetailEnhancement.sharpen(img, sharpness: params.sharpness)
        if params.grain > 1e-3 {
            img = grain(img, strength: params.grain, extent: extent)
        }
        if params.halation > 1e-3 {
            img = halation(img, strength: params.halation, extent: extent)
        }
        if abs(params.vignette) > 1e-3 {
            img = vignette(img, amount: params.vignette, extent: extent, region: region)
        }
        return img.cropped(to: extent)
    }

    private static func grain(_ image: CIImage, strength: Double, extent: CGRect) -> CIImage {
        ChromabaseMetalKernels.colorKernel(named: "filmGrain")?.apply(extent: extent, arguments: [
            image,
            CIVector(x: extent.minX, y: extent.maxY),
            DigitalFilmGrain.cellPixels(size: 1, extent: extent),
            strength * 0.055,
        ]) ?? image
    }

    /// 필름 안티할레이션 층을 지난 빛이 명부 둘레에 남기는 붉은 번짐. 명부가 없는 프레임은 들뜨지 않는다.
    private static func halation(_ image: CIImage, strength: Double, extent: CGRect) -> CIImage {
        guard let source = ChromabaseMetalKernels.colorKernel(named: "halationSource"),
              let screen = ChromabaseMetalKernels.colorKernel(named: "halationScreen"),
              let highlights = source.apply(extent: extent, arguments: [image]) else { return image }
        let sigma = (5 + strength * 12) * max(extent.width, extent.height) / DetailEnhancement.referenceLongSide
        // 가장자리 밖을 검정으로 두면 테두리의 번짐이 절반으로 준다.
        let glow = highlights.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": sigma])
            .cropped(to: extent)
        return screen.apply(extent: extent, arguments: [image, glow, strength]) ?? image
    }

    private static func vignette(
        _ image: CIImage,
        amount: Double,
        extent: CGRect,
        region: AnalysisRegion?
    ) -> CIImage {
        let unit = region?.unitRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let width = unit.width * extent.width, height = unit.height * extent.height
        return ChromabaseMetalKernels.colorKernel(named: "vignetteExposure")?.apply(extent: extent, arguments: [
            image,
            CIVector(x: extent.minX + unit.midX * extent.width,
                     y: extent.minY + unit.midY * extent.height,
                     z: min(width, height),
                     w: amount),
        ]) ?? image
    }
}
