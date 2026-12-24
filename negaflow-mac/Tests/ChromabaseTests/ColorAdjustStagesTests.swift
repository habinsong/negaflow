import XCTest
import CoreImage
import CoreGraphics
@testable import Chromabase

final class ColorAdjustStagesTests: XCTestCase {
    // MARK: Point curves

    func testEmptyPointCurvesAreIdentity() {
        XCTAssertTrue(PointCurves().isIdentity)
        let lut = CurveLUT.build([], size: 32)
        for i in 0..<lut.count {
            XCTAssertEqual(Double(lut[i]), Double(i) / 31, accuracy: 1e-3)
        }
    }

    func testRGBCurveLiftBrightensMidtone() {
        let gray = solid(0.5)
        var curves = PointCurves()
        curves.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.72), CurvePoint(x: 1, y: 1)]
        let baseline = meanLuma(render(gray))
        let lifted = meanLuma(render(PointCurveStage.apply(to: gray, curves: curves)))
        XCTAssertGreaterThan(lifted, baseline + 0.05, "중간톤을 올린 RGB 커브는 회색을 밝게 만들어야 합니다.")
    }

    func testRedChannelCurveShiftsTowardRed() {
        let gray = solid(0.5)
        var curves = PointCurves()
        curves.red = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.72), CurvePoint(x: 1, y: 1)]
        let out = render(PointCurveStage.apply(to: gray, curves: curves))
        XCTAssertGreaterThan(out.r, out.g + 0.04, "Red 커브 상승은 R 채널만 올려야 합니다.")
    }

    /// 마스터 커브만 건드리면 채널 합성은 항등이어야 한다. 가장 가까운 칸으로 반올림하던 앞
    /// 판은 값을 1/63 단위로 계단지게 만들었다(±2 레벨 띠).
    func testChannelCompositionInterpolatesInsteadOfSnappingToCells() {
        let rgb = CurveLUT.build(
            [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.18), CurvePoint(x: 0.5, y: 0.72),
             CurvePoint(x: 0.75, y: 0.86), CurvePoint(x: 1, y: 1)],
            size: 64
        )
        let composed = PointCurveStage.compose(rgb, CurveLUT.build([], size: 64))
        for index in rgb.indices {
            XCTAssertEqual(composed[index], rgb[index], accuracy: 1e-6)
        }
    }

    /// 가파른 커브의 렌더가 제어점을 지나고, 되돌아오는 커브가 제어점을 넘지 않는다.
    func testSteepAndTurningCurvesFollowTheirPoints() {
        var curves = PointCurves()
        curves.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.48, y: 0.40), CurvePoint(x: 0.52, y: 0.60),
                      CurvePoint(x: 1, y: 1)]
        for (input, output) in [(0.48, 0.40), (0.52, 0.60)] {
            let gray = solid(Float(AutoAdjust.srgbDecode(input)))
            let rendered = renderExtended(PointCurveStage.apply(to: gray, curves: curves))
            XCTAssertEqual(AutoAdjust.srgbEncode(rendered.g), output, accuracy: 0.25 / 255)
        }
        let turning = CurveLUT.build([CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.45),
                                      CurvePoint(x: 0.5, y: 0.35), CurvePoint(x: 1, y: 1)], size: 1024)
        XCTAssertLessThanOrEqual(turning[..<512].max() ?? 1, 0.45 + 1e-6)
    }

    // MARK: Color mixer (HSL)

    func testColorMixerRedSaturationIncreasesRedChroma() {
        let red = solidRGB(0.62, 0.30, 0.30)
        var mixer = ColorMixer()
        mixer.saturation[MixerBand.red.rawValue] = 1.0
        let baseChroma = meanChroma(render(red))
        let boosted = meanChroma(render(ColorMixerStage.apply(to: red, mixer: mixer)))
        XCTAssertGreaterThan(boosted, baseChroma + 0.01, "빨강 채도 +1은 빨강 패치의 채도를 올려야 합니다.")
    }

    func testColorMixerIdentityIsNoOp() {
        let red = solidRGB(0.62, 0.30, 0.30)
        let base = render(red)
        let out = render(ColorMixerStage.apply(to: red, mixer: ColorMixer()))
        XCTAssertEqual(out.r, base.r, accuracy: 1e-3)
        XCTAssertEqual(out.g, base.g, accuracy: 1e-3)
    }

    func testColorMixerDecodeNormalizesMalformedBandCounts() throws {
        let data = #"{"hue":[0.25],"saturation":[],"luminance":[0.1,0.2,0.3,0.4,0.5,0.6,0.7,0.8,0.9]}"#
            .data(using: .utf8)!

        let mixer = try JSONDecoder().decode(ColorMixer.self, from: data)

        XCTAssertEqual(mixer.hue, [0.25, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(mixer.saturation, Array(repeating: 0, count: 8))
        XCTAssertEqual(mixer.luminance, [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8])
    }

    // MARK: Color grading

    func testColorGradingShadowTintAddsChroma() {
        let darkGray = solid(0.18)
        var grading = ColorGrading()
        grading.shadows.hue = 30      // 주황
        grading.shadows.saturation = 0.8
        let baseChroma = meanChroma(render(darkGray))
        let graded = meanChroma(render(ColorGradingStage.apply(to: darkGray, grading: grading)))
        XCTAssertGreaterThan(graded, baseChroma + 0.01, "어두운 영역에 색을 넣으면 채도가 생겨야 합니다.")
    }

    /// 사용자 슬라이더는 영역을 sRGB 인코딩 휘도로 가른다. 중간 회색(선형 0.18, sRGB 118)은
    /// Midtones 에 걸려야 한다. 선형으로 가르던 앞 판은 Shadows 100%·Midtones 0% 였다.
    /// 프리셋 경로(perceptual false, 이미 감마로 바꾼 값)는 그대로다. 윈도우
    /// `test_perceptual_midtone_range` 와 같은 수치다.
    func testColorGradingMidtonesReachMiddleGrayOnTheSliderPath() {
        let gray = solid(0.18)
        var grading = ColorGrading()
        grading.midtones.hue = 30
        grading.midtones.saturation = 0.6
        let graded = render(ColorGradingStage.apply(to: gray, grading: grading))
        XCTAssertGreaterThan(graded.r - graded.b, 0.05)

        let preset = render(ColorGradingStage.apply(to: gray, grading: grading, perceptual: false))
        XCTAssertEqual(preset.r, 0.18, accuracy: 1e-3)
        XCTAssertEqual(preset.b, 0.18, accuracy: 1e-3)
    }

    /// sRGB 주황(1, 0.5, 0)은 표시 색상환 30° 다. Orange 색조 +1 은 그 색을 30° 끝까지(노랑 60°) 민다.
    /// 이웃 밴드와 가중 평균하던 앞 판은 자기 중심 색에서도 55%(16.6°)만 움직였다.
    func testColorMixerReachesTheFullHueShiftAtTheBandCenter() {
        let orange = solidRGB(1.0, 0.21404114, 0.0)
        var mixer = ColorMixer()
        mixer.hue[MixerBand.orange.rawValue] = 1.0
        let hue = encodedHueDegrees(render(ColorMixerStage.apply(to: orange, mixer: mixer)))
        XCTAssertEqual(hue, 60, accuracy: 1.0)

        let preset = encodedHueDegrees(render(ColorMixerStage.apply(to: orange, mixer: mixer, perceptual: false)))
        XCTAssertGreaterThan(abs(preset - hue), 2)
    }

    /// 색조와 채도는 밝기를 바꾸지 않는다. HSL 에서 돌리던 앞 판은 sRGB 큐브의 색에서 L* 를 최대 37
    /// 바꿨다. 색역 밖 색조는 채도를 줄여 담으므로 색조 쪽에는 작은 차이가 남는다.
    func testColorMixerHueAndSaturationKeepLightness() {
        // 순노랑의 밝기를 가진 주황은 sRGB 에 없다. 채도와 밝기를 나눠 줄이므로 이 색만 허용값이 크다.
        let colors: [(Float, Float, Float, Double)] = [
            (1, 1, 0, 15), (1, 0.21404114, 0, 2.5), (0.1022, 0.2232, 0.0319, 2.5),
            (0.1559, 0.3515, 0.6795, 2.5), (0.7454, 0.4125, 0.2623, 2.5), (0.5, 0.02, 0.03, 2.5),
        ]
        for color in colors {
            let patch = solidRGB(color.0, color.1, color.2)
            let before = lightness(meanLuma(render(patch)))
            for amount in [-1.0, 1.0] {
                var hue = ColorMixer()
                hue.hue = Array(repeating: amount, count: 8)
                XCTAssertEqual(lightness(meanLuma(render(ColorMixerStage.apply(to: patch, mixer: hue)))), before,
                               accuracy: color.3, "hue \(amount) of \(color)")
                var saturation = ColorMixer()
                saturation.saturation = Array(repeating: amount, count: 8)
                XCTAssertEqual(lightness(meanLuma(render(ColorMixerStage.apply(to: patch, mixer: saturation)))), before,
                               accuracy: 0.05, "saturation \(amount) of \(color)")
            }
        }
    }

    /// 채도 −1 은 그 색 중심에서 회색이 된다. 앞 판은 빨강·주황·노랑·파랑에서 56~72% 만 뺐다.
    func testColorMixerSaturationMinimumRemovesTheBandColor() {
        for (band, color) in [(MixerBand.red, (0.5, 0.05, 0.05)), (.yellow, (0.6, 0.6, 0.1)), (.blue, (0.05, 0.05, 0.6))] {
            var mixer = ColorMixer()
            mixer.saturation[band.rawValue] = -1
            let patch = solidRGB(Float(color.0), Float(color.1), Float(color.2))
            XCTAssertLessThan(meanChroma(render(ColorMixerStage.apply(to: patch, mixer: mixer))), 2e-3, "\(band)")
        }
    }

    /// 순백 옆의 코드값 4 짜리 색 차이는 색으로 보지 않는다. HSL 채도로 가르던 앞 판은 이 화소의 L* 를
    /// 15 낮췄다.
    func testColorMixerLeavesNearlyWhitePixelsAlone() {
        let white = solidRGB(0.9667, 0.9396, 0.9330)   // sRGB 251, 248, 247
        var mixer = ColorMixer()
        mixer.luminance = Array(repeating: -1, count: 8)
        let before = render(white), after = render(ColorMixerStage.apply(to: white, mixer: mixer))
        XCTAssertEqual(after.r, before.r, accuracy: 1e-4)
        XCTAssertEqual(after.b, before.b, accuracy: 1e-4)
    }

    // MARK: Color grading — 톤 순서와 검정·흰색

    /// 색만 입히면 휘도는 그대로다. 앞 판은 L* 를 최대 37 바꿨다.
    func testColorGradingTintKeepsLuminance() {
        var grading = ColorGrading()
        grading.shadows = gradeRegion(hue: 240, saturation: 1, luminance: 0)
        grading.midtones = gradeRegion(hue: 0, saturation: 1, luminance: 0)
        grading.highlights = gradeRegion(hue: 60, saturation: 1, luminance: 0)
        for color in [(0.02, 0.02, 0.02), (0.18, 0.18, 0.18), (0.6, 0.6, 0.6), (0.7454, 0.4125, 0.2623), (0.1, 0.2, 0.6)] {
            let patch = solidRGB(Float(color.0), Float(color.1), Float(color.2))
            let after = render(ColorGradingStage.apply(to: patch, grading: grading))
            XCTAssertEqual(lightness(meanLuma(after)), lightness(meanLuma(render(patch))), accuracy: 0.1, "\(color)")
            XCTAssertGreaterThan(meanChroma(after), 1e-3)
        }
    }

    /// 순검정과 순백에는 색이 들지 않는다. 어두운 영역의 광도를 올리면 검정이 떠서 색이 든다
    /// (Adobe "Introducing Color Grading", A note on applying tints to black and white pixels).
    func testColorGradingTintsBlackOnlyAfterItIsLifted() {
        var grading = ColorGrading()
        grading.shadows = gradeRegion(hue: 240, saturation: 0.6, luminance: 0)
        grading.highlights = gradeRegion(hue: 40, saturation: 0.6, luminance: 0)
        let black = render(ColorGradingStage.apply(to: solid(0), grading: grading))
        XCTAssertEqual(max(black.r, black.g, black.b), 0, accuracy: 1e-5)
        let white = render(ColorGradingStage.apply(to: solid(1), grading: grading))
        XCTAssertEqual(min(white.r, white.g, white.b), 1, accuracy: 1e-4)

        grading.shadows.luminance = 1
        let lifted = render(ColorGradingStage.apply(to: solid(0), grading: grading))
        XCTAssertGreaterThan(lifted.b, lifted.r + 0.05)
    }

    /// 어떤 광도 조합에서도 밝은 화소가 어두운 화소보다 어두워지지 않는다. 앞 판은 세 영역의 몫을 원래
    /// 휘도에서 재서 더해 최대 45 코드값이 뒤집혔다.
    func testColorGradingLuminanceNeverInvertsTones() {
        let ramp = ramp256()
        for blending in [0.0, 0.5, 1.0] {
            for balance in [-1.0, 0.0, 1.0] {
                for shadows in [-1.0, 1.0] {
                    for midtones in [-1.0, 0.0, 1.0] {
                        for highlights in [-1.0, 1.0] {
                            var grading = ColorGrading()
                            grading.blending = blending
                            grading.balance = balance
                            grading.shadows.luminance = shadows
                            grading.midtones.luminance = midtones
                            grading.highlights.luminance = highlights
                            let row = renderRow(ColorGradingStage.apply(to: ramp, grading: grading))
                            for x in 1..<row.count {
                                XCTAssertGreaterThanOrEqual(
                                    row[x], row[x - 1] - 1e-4,
                                    "b\(blending) \(balance) s\(shadows) m\(midtones) h\(highlights) x\(x)")
                            }
                        }
                    }
                }
            }
        }
    }

    /// 윈도우 `color_slider_parity` 시험과 같은 입력·같은 기준값이다. 기준값은 두 앱과 별개의 배정밀도
    /// 구현으로 계산했다.
    func testSliderStagesMatchTheSharedReferenceValues() {
        typealias RGB = (Double, Double, Double)
        var mixer = ColorMixer()
        mixer.hue = [0.6, -1, 0.8, -0.5, 0.4, -0.7, 0.3, -0.2]
        mixer.saturation = [-0.4, 0.7, -1, 0.5, -0.6, 0.9, 0.2, -0.8]
        mixer.luminance = [0.5, -0.3, 0.6, -0.8, 0.4, -0.6, 0.2, -0.5]
        var calibration = CalibrationAdjust()
        (calibration.redHue, calibration.greenHue, calibration.blueHue) = (0.8, -0.6, 0.5)
        (calibration.redSat, calibration.greenSat, calibration.blueSat) = (-0.5, 0.7, -0.9)
        var grading = ColorGrading()
        grading.shadows = gradeRegion(hue: 240, saturation: 0.7, luminance: 0.4)
        grading.midtones = gradeRegion(hue: 120, saturation: 0.3, luminance: -0.5)
        grading.highlights = gradeRegion(hue: 40, saturation: 0.6, luminance: -0.3)
        grading.blending = 0.35
        grading.balance = 0.2
        let rows: [(input: RGB, mixer: RGB, calibration: RGB, grading: RGB)] = [
            ((1.000000, 1.000000, 0.000000), (0.870386, 0.870386, 0.870386), (0.897751, 1.000000, 0.044562), (1.000000, 0.797636, 0.022312)),
            ((1.000000, 0.214041, 0.000000), (1.000000, 0.096111, 0.059414), (0.450388, 0.379463, 0.190447), (0.462786, 0.211024, 0.033097)),
            ((0.102200, 0.223200, 0.031900), (0.108226, 0.200996, 0.068636), (0.145967, 0.209703, 0.000000), (0.034027, 0.168815, 0.135755)),
            ((0.155900, 0.351500, 0.679500), (0.066286, 0.346730, 0.702004), (0.318059, 0.326959, 0.364517), (0.065926, 0.278108, 0.256501)),
            ((0.745400, 0.412500, 0.262300), (0.915859, 0.292936, 0.253782), (0.534530, 0.482136, 0.351720), (0.622774, 0.296253, 0.027724)),
            ((0.004000, 0.006000, 0.050000), (0.000000, 0.006217, 0.035024), (0.008430, 0.008182, 0.012528), (0.004747, 0.006111, 0.276235)),
            ((0.600000, 0.300000, -0.050000), (0.656724, 0.294009, -0.000242), (0.349811, 0.380151, 0.107120), (0.285147, 0.244956, -0.041893)),
            ((1.400000, 1.100000, 0.900000), (1.393375, 1.098678, 0.917979), (1.399211, 1.100000, 0.900107), (1.394297, 0.940795, 0.513096)),
        ]
        for row in rows {
            let patch = solidRGB(Float(row.input.0), Float(row.input.1), Float(row.input.2))
            for (name, image, expected) in [
                ("mixer", ColorMixerStage.apply(to: patch, mixer: mixer), row.mixer),
                ("calibration", CalibrationStage.apply(to: patch, calibration: calibration), row.calibration),
                ("grading", ColorGradingStage.apply(to: patch, grading: grading), row.grading),
            ] {
                let value = renderExtended(image)
                XCTAssertEqual(value.r, expected.0, accuracy: 5e-4, "\(name) red of \(row.input)")
                XCTAssertEqual(value.g, expected.1, accuracy: 5e-4, "\(name) green of \(row.input)")
                XCTAssertEqual(value.b, expected.2, accuracy: 5e-4, "\(name) blue of \(row.input)")
            }
        }
    }

    // MARK: Vibrance

    /// Windows `test_vibrance_reference_values` 와 같은 기준값이다. 휘도도 같이 본다.
    func testVibranceMatchesTheSharedReferenceValues() {
        typealias RGB = (Double, Double, Double)
        let rows: [(input: RGB, vibrance: Double, expected: RGB)] = [
            ((0.520, 0.500, 0.480), 0.6, (0.532765, 0.497915, 0.463065)),
            ((0.520, 0.500, 0.480), -0.7, (0.515500, 0.500735, 0.485970)),
            ((0.745, 0.412, 0.262), 0.6, (0.849810, 0.388981, 0.181400)),
            ((0.745, 0.412, 0.262), -0.7, (0.666671, 0.429203, 0.322236)),
            ((0.156, 0.352, 0.680), 0.6, (0.061870, 0.361512, 0.862952)),
            ((0.156, 0.352, 0.680), -0.7, (0.226306, 0.344896, 0.543353)),
            ((0.102, 0.223, 0.032), 0.6, (0.084818, 0.231332, 0.000058)),
            ((0.102, 0.223, 0.032), -0.7, (0.134947, 0.207023, 0.093250)),
            ((1.000, 0.800, 0.000), 0.6, (1.000000, 0.800000, 0.000000)),
            ((1.000, 0.800, 0.000), -0.7, (0.916108, 0.794060, 0.305868)),
            ((0.600, 0.300, -0.050), 0.6, (0.600000, 0.300000, -0.050000)),
            ((0.600, 0.300, -0.050), -0.7, (0.508422, 0.313487, 0.086062)),
        ]
        func luma(_ c: RGB) -> Double { 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }
        for row in rows {
            let patch = solidRGB(Float(row.input.0), Float(row.input.1), Float(row.input.2))
            let value = renderExtended(BoundedChromaScale.applyVibrance(to: patch, amount: row.vibrance * 0.8))
            XCTAssertEqual(value.r, row.expected.0, accuracy: 5e-4, "red of \(row)")
            XCTAssertEqual(value.g, row.expected.1, accuracy: 5e-4, "green of \(row)")
            XCTAssertEqual(value.b, row.expected.2, accuracy: 5e-4, "blue of \(row)")
            XCTAssertEqual(luma((value.r, value.g, value.b)), luma(row.input), accuracy: 5e-4, "luma of \(row)")
        }
    }

    // MARK: Calibration

    func testCalibrationRedSaturationBoostsRedChroma() {
        let red = solidRGB(0.62, 0.30, 0.30)
        var calib = CalibrationAdjust()
        calib.redSat = 1.0
        let baseChroma = meanChroma(render(red))
        let out = meanChroma(render(CalibrationStage.apply(to: red, calibration: calib)))
        XCTAssertGreaterThan(out, baseChroma + 0.01)
    }

    /// 사용자 Calibration 은 Color Mixer 와 같이 sRGB 인코딩 값에서 색상환을 계산한다. 프리셋 경로(이미
    /// 감마로 바꾼 값을 넘김)는 그대로다.
    func testCalibrationUsesTheDisplayHueWheelOnTheSliderPath() {
        let orange = solidRGB(1.0, 0.21404114, 0.0)   // sRGB (255, 128, 0), 표시 색상 30°
        var calib = CalibrationAdjust()
        calib.redHue = 1.0
        let slider = encodedHueDegrees(render(CalibrationStage.apply(to: orange, calibration: calib)))
        let preset = encodedHueDegrees(render(CalibrationStage.apply(to: orange, calibration: calib, perceptual: false)))
        XCTAssertGreaterThan(slider, 30.5, "the slider path rotates the display hue")
        XCTAssertGreaterThan(abs(preset - slider), 1, "the preset path keeps its own (encoded-input) wheel")
    }

    /// 사용자 슬라이더 단계와 포인트 커브는 [0,1] 밖 값을 잘라 버리지 않는다. 범위 안 화소는 앞 판과 같고,
    /// 1.0 넘는 하이라이트와 광색역 음수 채널은 보정 뒤에도 남는다(2026-11-22).
    func testSliderStagesKeepValuesOutsideTheUnitCube() {
        let highlight = solidRGB(1.4, 1.4, 1.4)
        let wide = solidRGB(0.6, 0.3, -0.05)
        var mixer = ColorMixer()
        mixer.saturation[MixerBand.blue.rawValue] = 0.5
        var grading = ColorGrading()
        grading.shadows.hue = 30
        grading.shadows.saturation = 0.8
        var calib = CalibrationAdjust()
        calib.blueSat = 0.5
        var curves = PointCurves()
        curves.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.52), CurvePoint(x: 1, y: 1)]
        let stages: [(String, (CIImage) -> CIImage)] = [
            ("mixer", { ColorMixerStage.apply(to: $0, mixer: mixer) }),
            ("grading", { ColorGradingStage.apply(to: $0, grading: grading) }),
            ("calibration", { CalibrationStage.apply(to: $0, calibration: calib) }),
            ("curve", { PointCurveStage.apply(to: $0, curves: curves) }),
        ]
        for (name, stage) in stages {
            let bright = renderExtended(stage(highlight))
            XCTAssertGreaterThan(bright.r, 1.3, "\(name) keeps a highlight above 1.0")
            XCTAssertEqual(bright.r, bright.b, accuracy: 0.02, "\(name) keeps the highlight neutral")
            XCTAssertLessThan(renderExtended(stage(wide)).b, -0.02, "\(name) keeps a wide-gamut negative channel")
        }
    }

    // MARK: helpers

    private func renderExtended(_ image: CIImage) -> (r: Double, g: Double, b: Double) {
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let ctx = CIContext(options: [.workingColorSpace: linear, .outputColorSpace: linear,
                                      .workingFormat: CIFormat.RGBAf])
        var out = [Float](repeating: 0, count: 4)
        ctx.render(image, toBitmap: &out, rowBytes: 16, bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                   format: .RGBAf, colorSpace: linear)
        return (Double(out[0]), Double(out[1]), Double(out[2]))
    }

    private func solid(_ v: Float) -> CIImage { solidRGB(v, v, v) }

    private func solidRGB(_ r: Float, _ g: Float, _ b: Float, w: Int = 16, h: Int = 16) -> CIImage {
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        var px = [Float](repeating: 1, count: w * h * 4)
        for i in 0..<(w * h) {
            px[i * 4] = r; px[i * 4 + 1] = g; px[i * 4 + 2] = b; px[i * 4 + 3] = 1
        }
        return CIImage(
            bitmapData: Data(bytes: px, count: px.count * MemoryLayout<Float>.size),
            bytesPerRow: w * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: w, height: h),
            format: .RGBAf,
            colorSpace: linear
        )
    }

    private func render(_ image: CIImage, w: Int = 16, h: Int = 16) -> (r: Double, g: Double, b: Double) {
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let ctx = CIContext(options: [.workingColorSpace: linear, .outputColorSpace: linear])
        var out = [Float](repeating: 0, count: w * h * 4)
        ctx.render(image, toBitmap: &out, rowBytes: w * 4 * MemoryLayout<Float>.size,
                   bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: linear)
        var r = 0.0, g = 0.0, b = 0.0
        let n = w * h
        for i in 0..<n { r += Double(out[i * 4]); g += Double(out[i * 4 + 1]); b += Double(out[i * 4 + 2]) }
        return (r / Double(n), g / Double(n), b / Double(n))
    }

    private func gradeRegion(hue: Double, saturation: Double, luminance: Double) -> ColorGradeRegion {
        var region = ColorGradeRegion()
        (region.hue, region.saturation, region.luminance) = (hue, saturation, luminance)
        return region
    }

    private func lightness(_ y: Double) -> Double {
        y > 0.008856 ? 116 * cbrt(y) - 16 : 903.3 * y
    }

    /// 인코딩 회색 0~255 가 한 줄에 놓인 화상.
    private func ramp256() -> CIImage {
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        var px = [Float](repeating: 1, count: 256 * 4)
        for x in 0..<256 {
            let e = Float(x) / 255
            let v = e <= 0.04045 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4)
            for c in 0..<3 { px[x * 4 + c] = v }
        }
        return CIImage(bitmapData: Data(bytes: px, count: px.count * 4), bytesPerRow: 256 * 16,
                       size: CGSize(width: 256, height: 1), format: .RGBAf, colorSpace: linear)
    }

    private static let rowContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .workingFormat: CIFormat.RGBAf,
    ])

    private func renderRow(_ image: CIImage) -> [Double] {
        var out = [Float](repeating: 0, count: 256 * 4)
        Self.rowContext.render(image, toBitmap: &out, rowBytes: 256 * 16, bounds: CGRect(x: 0, y: 0, width: 256, height: 1),
                               format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        return (0..<256).map { Double(out[$0 * 4 + 1]) }
    }

    private func meanLuma(_ c: (r: Double, g: Double, b: Double)) -> Double {
        c.r * 0.2126 + c.g * 0.7152 + c.b * 0.0722
    }

    private func encodedHueDegrees(_ c: (r: Double, g: Double, b: Double)) -> Double {
        func encode(_ v: Double) -> Double {
            let x = min(max(v, 0), 1)
            return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
        }
        let r = encode(c.r), g = encode(c.g), b = encode(c.b)
        let maximum = max(r, g, b), minimum = min(r, g, b), d = maximum - minimum
        guard d > 1e-5 else { return 0 }
        var h: Double
        if maximum == r { h = (g - b) / d; if g < b { h += 6 } }
        else if maximum == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        return h * 60
    }

    private func meanChroma(_ c: (r: Double, g: Double, b: Double)) -> Double {
        let y = meanLuma(c)
        return sqrt(pow(c.r - y, 2) + pow(c.g - y, 2) + pow(c.b - y, 2))
    }
}
