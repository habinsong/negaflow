import CoreImage

public enum ScannerProfileGrade {
    struct Parameters: Equatable, Sendable {
        let gamma: Double
        let contrastAmount: Double
        let saturation: Double
        let vibrance: Double
        let redGain: Double
        let greenGain: Double
        let blueGain: Double
        let shadowPoint: Double
        let midPoint: Double
        let highlightPoint: Double
        let unsharp: Double
        let parameterClampTriggered: Bool
    }

    static func parameters(for profile: ScannerProfile) -> Parameters {
        var clampTriggered = false
        func bounded(_ value: Double, _ low: Double, _ high: Double) -> Double {
            let result = clamp(value, low, high)
            if result != value { clampTriggered = true }
            return result
        }

        let p10 = bounded(profile.tone["p10"]?.median ?? 0.10, 0.0, 1.0)
        let p50 = bounded(profile.tone["p50"]?.median ?? 0.55, 0.0, 1.0)
        let p90 = bounded(profile.tone["p90"]?.median ?? 0.90, 0.0, 1.0)
        let contrast = bounded(
            profile.tone["contrast_p90_p10"]?.median ?? (p90 - p10),
            0.0,
            1.0
        )
        let midRG = profile.color["mid_rg"]?.median ?? 0
        let midGB = profile.color["mid_gb"]?.median ?? 0
        let midChroma = profile.color["mid_chroma"]?.median ?? 20
        let sharpness = profile.texture["texture_sharpness_p95"]?.median ?? 0.5
        let isSlide = profile.kind == "color slide"
        let satBase = isSlide ? 1.07 : 1.03
        let k = 0.55

        return Parameters(
            gamma: bounded(0.98 + (0.56 - p50) * 0.14, 0.88, 1.08),
            contrastAmount: bounded(1.06 + (contrast - 0.72) * 0.55, 1.00, 1.22),
            saturation: bounded(
                satBase + (midChroma - 24.0) / 450.0,
                isSlide ? 1.02 : 0.99,
                isSlide ? 1.16 : 1.10
            ),
            vibrance: bounded(0.04 + (midChroma - 24.0) / 800.0, 0.0, 0.14),
            redGain: bounded(1.0 + midRG / 255.0 * k, 0.94, 1.06),
            greenGain: bounded(
                1.0 - midRG / 255.0 * (k * 0.34) + midGB / 255.0 * (k * 0.32),
                0.94,
                1.06
            ),
            blueGain: bounded(1.0 - midGB / 255.0 * k, 0.94, 1.06),
            shadowPoint: bounded(0.215 + (p10 - 0.11) * 0.22, 0.175, 0.255),
            midPoint: bounded(0.505 + (p50 - 0.55) * 0.12, 0.455, 0.560),
            highlightPoint: bounded(0.830 + (p90 - 0.88) * 0.12, 0.795, 0.875),
            unsharp: bounded((sharpness - 0.38) * 0.62, 0.0, 0.38),
            parameterClampTriggered: clampTriggered
        )
    }

    /// 그레이드의 모든 연산(감마·대비 피벗 0.5·톤 커브 점·틴트 마스크 0.50~0.72)은 프로파일 통계가
    /// 잰 sRGB 감마(표시) 도메인 값을 전제로 한다. 예전엔 이를 linear 작업공간에 그대로 걸어, 대비
    /// 피벗 0.5(= 감마 0.73)가 대부분의 화소를 아래로 눌러 암부가 무너졌다(2026-10-15 실측: 하위 10%
    /// 지점 29 → 6). 스캐너 타깃 시그니처와 같은 원칙으로 감마 도메인에서 적용하고 linear 로 돌린다.
    public static func apply(to image: CIImage, profile: ScannerProfile) -> CIImage {
        let extent = image.extent
        let encoded = image.applyingFilter("CILinearToSRGBToneCurve").cropped(to: extent)
        return applyEncoded(to: encoded, profile: profile)
            .applyingFilter("CISRGBToneCurveToLinear")
            .cropped(to: extent)
    }

    private static func applyEncoded(to image: CIImage, profile: ScannerProfile) -> CIImage {
        let extent = image.extent
        let parameters = parameters(for: profile)

        // Saturation — `mid_chroma` is a roll-wide median, so it reflects how vivid the
        // SCENES in that roll happened to be, not a property of the film. Driving saturation
        // directly off it cranked vivid rolls (e.g. SP-3000 Ektar, mid_chroma≈62) to ×1.46
        // and blew neutral frames into magenta/purple. Use a gentle film-class base with only
        // a whisper of chroma modulation, tightly clamped, so no frame is over-saturated.
        // Film hue character — per-channel balance toward the film's mid R−G / G−B, so distinct
        // films (e.g. yellow-leaning Ektar vs blue-leaning UltraMax) separate visibly. A global
        // gain would also tint the white point (the green/cyan-sky artifact), so this is applied
        // with highlight preservation (see applyFilmTint) and bounded to ±6%.
        var out = image
            .applyingFilter("CIGammaAdjust", parameters: ["inputPower": parameters.gamma])
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: parameters.saturation,
                kCIInputContrastKey: parameters.contrastAmount,
            ])
        if parameters.vibrance > 1e-3 {
            out = BoundedChromaScale.applyVibrance(to: out, amount: parameters.vibrance)
        }
        out = applyFilmTint(
            to: out,
            red: parameters.redGain,
            green: parameters.greenGain,
            blue: parameters.blueGain
        )
        out = applyToneSpline(to: out, parameters: parameters)
        if parameters.unsharp > 0 {
            out = out.applyingFilter("CIUnsharpMask", parameters: [
                "inputRadius": DetailEnhancement.acutanceRadius(1.8, extent: image.extent),
                "inputIntensity": parameters.unsharp,
            ])
        }
        return out
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
            .cropped(to: extent)
    }

    /// Apply a gentle per-channel film hue balance, but keep neutral highlights neutral.
    /// A flat per-channel gain tints the white point (the green/cyan-sky artifact); here the
    /// tint is blended back out as luma approaches white, so bright skies stay neutral while
    /// mid/shadow tones still carry the film's character.
    private static func applyFilmTint(to image: CIImage,
                                      red: Double, green: Double, blue: Double) -> CIImage {
        let extent = image.extent
        let tinted = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: green, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: blue, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).cropped(to: extent)
        // Highlight mask: 0 below `lo` (full tint), ramping to 1 by `hi` (revert to neutral).
        // `hi` is kept well below white so bright skies see no tint at all.
        let lo = 0.50, hi = 0.72
        let scale = 1.0 / (hi - lo)
        let highlightMask = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -lo * scale, y: -lo * scale, z: -lo * scale, w: 0),
        ]).applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ]).cropped(to: extent)
        // mask=1 → original (neutral highlight); mask=0 → tinted (mid/shadow film character).
        return CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: image,
            kCIInputBackgroundImageKey: tinted,
            "inputMaskImage": highlightMask,
        ])?.outputImage?.cropped(to: extent) ?? tinted
    }

    /// 매듭 (0.23 → shadowPoint), (0.50 → midPoint), (0.82 → highlightPoint) 는 sRGB 표시값이다.
    /// 예전에 쓰던 `CIToneCurve` 는 받은 값의 제곱근 위에서 스플라인을 계산해, sRGB 입력에 걸면
    /// 감마가 두 번 걸렸다(매듭이 sRGB 13·64·172 에 놓여 sRGB 64~118 을 들어 올림).
    /// `NaturalToneSpline` 으로 sRGB 값에 직접 건다. 윈도우 `tone_curve` 와 같은 식이다.
    static let toneKnots: [Double] = [0.0, 0.23, 0.50, 0.82, 1.0]

    static func toneSecondDerivatives(_ y: [Double]) -> [Double] {
        NaturalToneSpline.secondDerivatives(x: toneKnots, y: y)
    }

    private static func applyToneSpline(to image: CIImage, parameters: Parameters) -> CIImage {
        NaturalToneSpline.apply(
            to: image,
            x: toneKnots,
            y: [0.0, parameters.shadowPoint, parameters.midPoint, parameters.highlightPoint, 1.0]
        )
    }

    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }
}
