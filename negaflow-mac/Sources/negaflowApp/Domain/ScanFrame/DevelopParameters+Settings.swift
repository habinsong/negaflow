import Chromabase

extension DevelopParameters {
    /// 끌어서 연속으로 바꾸는 값을 기본값으로 되돌린 사본. 두 사본이 다르면 켜고 끄는 값이나 목록에서
    /// 고르는 값이 바뀐 것이다. 여기 적지 않은 값은 고르는 값으로 본다.
    var settingsWithoutAdjustments: DevelopParameters {
        let neutral = DevelopParameters()
        var settings = self
        settings.baseScale = neutral.baseScale
        settings.exposure = neutral.exposure
        settings.contrast = neutral.contrast
        settings.density = neutral.density
        settings.highlight = neutral.highlight
        settings.shadow = neutral.shadow
        settings.whites = neutral.whites
        settings.blacks = neutral.blacks
        settings.curveHighlights = neutral.curveHighlights
        settings.curveLights = neutral.curveLights
        settings.curveDarks = neutral.curveDarks
        settings.curveShadows = neutral.curveShadows
        settings.warmth = neutral.warmth
        settings.tint = neutral.tint
        settings.colorDepth = neutral.colorDepth
        settings.vibrance = neutral.vibrance
        settings.saturation = neutral.saturation
        settings.redPrimary = neutral.redPrimary
        settings.greenPrimary = neutral.greenPrimary
        settings.bluePrimary = neutral.bluePrimary
        settings.pointCurves = neutral.pointCurves
        settings.colorMixer = neutral.colorMixer
        settings.colorGrading = neutral.colorGrading
        settings.calibration = neutral.calibration
        settings.bwToning = neutral.bwToning
        settings.filmEmulationIntensity = neutral.filmEmulationIntensity
        settings.grain = neutral.grain
        settings.sharpness = neutral.sharpness
        settings.halation = neutral.halation
        settings.clarity = neutral.clarity
        settings.vignette = neutral.vignette
        settings.imageTransform = neutral.imageTransform
        settings.defectRemoval = neutral.defectRemoval
        settings.noiseReduction = neutral.noiseReduction
        settings.noiseReductionLuma = neutral.noiseReductionLuma
        settings.noiseReductionChroma = neutral.noiseReductionChroma
        settings.noiseReductionDarkTone = neutral.noiseReductionDarkTone
        settings.noiseReductionDetail = neutral.noiseReductionDetail
        settings.noiseReductionGrainProtect = neutral.noiseReductionGrainProtect
        settings.localDodgeBurn = neutral.localDodgeBurn
        return settings
    }
}
