import XCTest
import CoreImage
import CoreGraphics
@testable import Chromabase

final class TextureStageControlsTests: XCTestCase {
    // 입자 크기는 긴 변 6000 화소가 기준이라 시험 그림도 가로 6000 화소로 만들고 가운데만 그린다.
    func testGrainIncreasesLocalNoiseWithoutLargeMeanShift() {
        let input = solid(SIMD3(repeating: 0.4), width: 6_000, height: 64)
        var params = DevelopParameters()
        params.grain = 1
        let window = CGRect(x: 2_000, y: 0, width: 256, height: 64)
        let adjusted = render(TextureStage.apply(to: input, params: params), rect: window)

        XCTAssertGreaterThan(localNoise(adjusted, width: 256, height: 64), 0.004)
        XCTAssertLessThan(abs(meanLuma(adjusted) - 0.4), 0.001)
    }

    /// 화면용 축소본의 그레인과, 파일의 그레인을 같은 크기로 줄인 것의 세기가 같아야 한다. 화소에
    /// 고정된 그레인은 2000 화소 화면에서 파일보다 세 배 거칠었다.
    func testGrainLooksTheSameInPreviewAndExport() {
        var params = DevelopParameters()
        params.grain = 1
        let gray = SIMD3<Float>(repeating: 0.4)
        let file = render(
            TextureStage.apply(to: solid(gray, width: 6_000, height: 384), params: params),
            rect: CGRect(x: 600, y: 0, width: 1_536, height: 384)
        )
        let preview = render(
            TextureStage.apply(to: solid(gray, width: 2_000, height: 128), params: params),
            rect: CGRect(x: 200, y: 0, width: 512, height: 128)
        )
        // 둘 다 원판의 12 화소(축소본의 4 화소)를 평균한다 — 화면에서 알아보는 크기다.
        let fileSpread = blockSpread(file, width: 1_536, height: 384, block: 12)
        let previewSpread = blockSpread(preview, width: 512, height: 128, block: 4)
        XCTAssertGreaterThan(fileSpread, 1e-4)
        XCTAssertEqual(previewSpread / fileSpread, 1, accuracy: 0.12)
    }

    /// 큰 입자도 칸 경계 무늬 없이 고르게 거칠어야 한다. 쌍선형은 칸 가운데의 분산이 4분의 1이었다.
    func testGrainRoughnessDoesNotFollowTheGrid() {
        var params = DevelopParameters()
        params.grain = 1
        let width = 24_000
        let pixels = render(
            TextureStage.apply(to: solid(SIMD3(repeating: 0.4), width: width, height: 1_024), params: params),
            rect: CGRect(x: 4_000, y: 0, width: 1_024, height: 1_024)
        )
        var sums = [Double](repeating: 0, count: 16)
        var counts = [Double](repeating: 0, count: 16)
        for y in 0..<1_024 {
            for x in 0..<1_024 {
                let phase = (y % 4) * 4 + x % 4
                sums[phase] += pow(luma(pixels, x: x, y: y, width: 1_024) - 0.4, 2)
                counts[phase] += 1
            }
        }
        let variances = zip(sums, counts).map { $0 / $1 }
        XCTAssertLessThan((variances.max() ?? 0) / max(variances.min() ?? 1, 1e-12), 1.6)
    }

    /// 윈도우 엔진과 같은 값이다(`texture_stage_control_tests.cpp` 의 `test_grain_shared_values`).
    func testGrainMatchesTheSharedReferenceValues() {
        var params = DevelopParameters()
        params.grain = 1
        let output = render(
            TextureStage.apply(to: solid(SIMD3(repeating: 0.4), width: 9_000, height: 8), params: params),
            rect: CGRect(x: 0, y: 0, width: 9_000, height: 8)
        )
        for reference in Self.grainReferences {
            // 렌더 결과의 첫 행이 그림의 맨 위다.
            XCTAssertEqual(luma(output, x: reference.x, y: reference.y, width: 9_000), reference.value,
                           accuracy: 2e-5, "(\(reference.x), \(reference.y))")
        }
    }

    /// sRGB 밖의 색과 1 을 넘는 명부를 질감 단계가 잘라 내지 않는다.
    func testTextureEffectsKeepValuesOutsideTheUnitRange() {
        let wide = SIMD3<Float>(1.30, 0.55, -0.08)
        let input = solid(wide, width: 600, height: 400)
        let center = CGRect(x: 300, y: 200, width: 1, height: 1)
        for (name, change) in [
            ("그레인", { $0.grain = 1 }),
            ("비네트 +", { $0.vignette = 1 }),
            ("비네트 −", { $0.vignette = -1 }),
        ] as [(String, (inout DevelopParameters) -> Void)] {
            var params = DevelopParameters()
            change(&params)
            let pixel = render(TextureStage.apply(to: input, params: params), rect: center)
            XCTAssertEqual(pixel[0], wide.x, accuracy: 0.004, name)
            XCTAssertEqual(pixel[2], wide.z, accuracy: 0.004, name)
        }
        var halation = DevelopParameters()
        halation.halation = 1
        let pixel = render(TextureStage.apply(to: input, params: halation), rect: center)
        XCTAssertGreaterThanOrEqual(pixel[0], wide.x - 1e-4, "1 을 넘는 명부가 헐레이션에서 어두워졌습니다.")
    }

    /// 비네트를 밝게 해도 검정은 검정, 흰색은 흰색이다. 더하는 식은 모서리 검정을 0.16 까지 띄웠다.
    func testVignetteKeepsBlackAndWhite() {
        for amount in [-1.0, 1.0] {
            var params = DevelopParameters()
            params.vignette = amount
            let corner = CGRect(x: 0, y: 0, width: 1, height: 1)
            let black = render(TextureStage.apply(to: solid(.zero, width: 300, height: 200), params: params), rect: corner)
            XCTAssertEqual(black[0], 0, accuracy: 1e-6)
            if amount < 0 {
                let white = render(TextureStage.apply(to: solid(.one, width: 300, height: 200), params: params), rect: corner)
                XCTAssertEqual(white[0], 1, accuracy: 1e-5)
            }
        }
    }

    /// 크롭한 사진은 보이는 그림의 중심에서 어두워진다.
    func testVignetteFollowsTheCrop() throws {
        var params = DevelopParameters()
        params.vignette = 1
        let input = solid(SIMD3(repeating: 0.5), width: 600, height: 400)
        let region = try XCTUnwrap(AnalysisRegion(unitRect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)))
        let output = TextureStage.apply(to: input, params: params, region: region)
        let middle = render(output, rect: CGRect(x: 450, y: 300, width: 1, height: 1))[0]
        let left = render(output, rect: CGRect(x: 302, y: 202, width: 1, height: 1))[0]
        let right = render(output, rect: CGRect(x: 597, y: 397, width: 1, height: 1))[0]
        XCTAssertEqual(middle, 0.5, accuracy: 1e-5)
        XCTAssertEqual(left, right, accuracy: 1e-5)
        XCTAssertLessThan(left, 0.31)
    }

    /// 헐레이션의 번짐은 그림 크기를 따르고, 화면 끝에서 줄지 않는다.
    func testHalationScalesWithTheImageAndReachesTheEdge() {
        var params = DevelopParameters()
        params.halation = 1
        // 명부가 끝까지 차 있으면 안쪽과 가장자리의 번짐이 같다.
        let flat = TextureStage.apply(to: solid(SIMD3(repeating: 0.8), width: 1_500, height: 1_000), params: params)
        XCTAssertEqual(
            render(flat, rect: CGRect(x: 0, y: 500, width: 1, height: 1))[0],
            render(flat, rect: CGRect(x: 750, y: 500, width: 1, height: 1))[0],
            accuracy: 1e-4
        )
        // 명부의 경계에서 폭의 0.4% 떨어진 곳은 그림 크기와 상관없이 같은 만큼 붉어진다.
        let spill = [1_500, 3_000].map { width -> Double in
            let edge = CGFloat(width) / 2
            let bright = solid(SIMD3(repeating: 0.8), width: width, height: 200)
                .cropped(to: CGRect(x: 0, y: 0, width: edge, height: 200))
            let input = bright.composited(over: solid(SIMD3(repeating: 0.2), width: width, height: 200))
            let x = edge + CGFloat(width) * 0.004
            // 화소 중심이 반 칸 어긋나므로 좌우 두 화소의 평균을 본다.
            let pixels = render(TextureStage.apply(to: input, params: params), rect: CGRect(x: x - 1, y: 100, width: 2, height: 1))
            return Double(pixels[0] + pixels[4]) / 2 - 0.2
        }
        XCTAssertGreaterThan(spill[0], 0.01)
        XCTAssertEqual(spill[0], spill[1], accuracy: spill[0] * 0.06)
    }

    func testSharpnessAndPositiveClarityIncreaseEdgeContrast() {
        let input = makeTexturePatch()
        let baseline = renderLinearRGBAf(TextureStage.apply(to: input, params: DevelopParameters()))

        var sharp = DevelopParameters()
        sharp.sharpness = 1
        XCTAssertGreaterThan(
            meanEdge(renderLinearRGBAf(TextureStage.apply(to: input, params: sharp))),
            meanEdge(baseline) + 0.020
        )

        var clarity = DevelopParameters()
        clarity.clarity = 1
        XCTAssertGreaterThan(
            meanEdge(renderLinearRGBAf(TextureStage.apply(to: input, params: clarity))),
            meanEdge(baseline) + 0.010
        )
    }

    func testNegativeClaritySoftensContrast() {
        let input = makeTexturePatch()
        let baseline = renderLinearRGBAf(TextureStage.apply(to: input, params: DevelopParameters()))

        var params = DevelopParameters()
        params.clarity = -1
        let adjusted = renderLinearRGBAf(TextureStage.apply(to: input, params: params))

        XCTAssertLessThan(meanEdge(adjusted), meanEdge(baseline) - 0.010)
        XCTAssertLessThan(meanChroma(adjusted), meanChroma(baseline) + 0.001)
    }

    func testHalationWarmsBrightDetailWithoutLiftingDarkFrame() {
        let brightInput = makeHalationPatch()
        var params = DevelopParameters()
        params.halation = 1

        let baseline = renderLinearRGBAf(TextureStage.apply(to: brightInput, params: DevelopParameters()))
        let adjusted = renderLinearRGBAf(TextureStage.apply(to: brightInput, params: params))
        XCTAssertGreaterThan(meanChroma(adjusted), meanChroma(baseline) + 0.002)
        XCTAssertGreaterThan(meanLuma(adjusted), meanLuma(baseline) + 0.001)

        let dark = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.02))
            .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        let darkRendered = renderLinearRGBAf(TextureStage.apply(to: dark, params: params), width: 16, height: 16)
        XCTAssertLessThan(meanLuma(darkRendered), 0.04)
    }

    func testVignetteDarkensOrLiftsEdgesWithoutChangingCenterMuch() {
        let input = makeTexturePatch()
        let baseline = renderLinearRGBAf(TextureStage.apply(to: input, params: DevelopParameters()))

        var darken = DevelopParameters()
        darken.vignette = 1
        let darkened = renderLinearRGBAf(TextureStage.apply(to: input, params: darken))
        XCTAssertLessThan(cornerMean(darkened), cornerMean(baseline) - 0.015)
        XCTAssertLessThan(abs(centerMean(darkened) - centerMean(baseline)), 0.010)

        var lift = DevelopParameters()
        lift.vignette = -1
        let lifted = renderLinearRGBAf(TextureStage.apply(to: input, params: lift))
        XCTAssertGreaterThan(cornerMean(lifted), cornerMean(baseline) + 0.015)
        XCTAssertLessThan(abs(centerMean(lifted) - centerMean(baseline)), 0.010)
    }

    private static let grainReferences: [(x: Int, y: Int, value: Double)] = [
        (x: 0, y: 0, value: 0.396663),
        (x: 1, y: 0, value: 0.392977),
        (x: 7, y: 3, value: 0.412429),
        (x: 4096, y: 5, value: 0.379772),
        (x: 8999, y: 7, value: 0.395308),
        (x: 2500, y: 1, value: 0.412015),
        (x: 6000, y: 6, value: 0.410697),
        (x: 333, y: 2, value: 0.385050),
    ]

    private func solid(_ color: SIMD3<Float>, width: Int, height: Int) -> CIImage {
        var pixel: [Float] = [color.x, color.y, color.z, 1]
        return CIImage(
            bitmapData: Data(bytes: &pixel, count: 16), bytesPerRow: 16,
            size: CGSize(width: 1, height: 1), format: .RGBAf,
            colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!
        )
        .clampedToExtent()
        .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private func render(_ image: CIImage, rect: CGRect) -> [Float] {
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let width = Int(rect.width), height = Int(rect.height)
        var rendered = [Float](repeating: 0, count: width * height * 4)
        CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAf.rawValue]).render(
            image, toBitmap: &rendered, rowBytes: width * 16, bounds: rect, format: .RGBAf, colorSpace: linear
        )
        return rendered
    }

    /// `block`×`block` 평균들의 표준편차.
    private func blockSpread(_ rgba: [Float], width: Int, height: Int, block: Int) -> Double {
        var means: [Double] = []
        for y in stride(from: 0, to: height - block + 1, by: block) {
            for x in stride(from: 0, to: width - block + 1, by: block) {
                means.append(sampleMean(rgba, width: width, xRange: x..<(x + block), yRange: y..<(y + block)))
            }
        }
        let mean = means.reduce(0, +) / Double(means.count)
        return sqrt(means.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(means.count))
    }

    private func makeTexturePatch(width: Int = 64, height: Int = 48) -> CIImage {
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let stripe: Float = (x / 4).isMultiple(of: 2) ? 0.10 : -0.08
                let gradient = Float(x) / Float(width - 1) * 0.22 + Float(y) / Float(height - 1) * 0.18
                let value = max(0.05, min(0.92, 0.32 + gradient + stripe))
                let offset = (y * width + x) * 4
                pixels[offset] = value + 0.04
                pixels[offset + 1] = value
                pixels[offset + 2] = value - 0.03
                pixels[offset + 3] = 1
            }
        }
        return CIImage(
            bitmapData: Data(bytes: pixels, count: pixels.count * MemoryLayout<Float>.size),
            bytesPerRow: width * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: linear
        )
    }

    private func makeHalationPatch(width: Int = 64, height: Int = 48) -> CIImage {
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let dx = Float(x - width / 2)
                let dy = Float(y - height / 2)
                let distance = sqrt(dx * dx + dy * dy)
                let value: Float = distance < 10 ? 0.82 : 0.30
                let offset = (y * width + x) * 4
                pixels[offset] = value
                pixels[offset + 1] = value
                pixels[offset + 2] = value
                pixels[offset + 3] = 1
            }
        }
        return CIImage(
            bitmapData: Data(bytes: pixels, count: pixels.count * MemoryLayout<Float>.size),
            bytesPerRow: width * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: linear
        )
    }

    private func renderLinearRGBAf(_ image: CIImage, width: Int = 64, height: Int = 48) -> [Float] {
        let ctx = CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) as Any,
            .outputColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB) as Any,
        ])
        var rendered = [Float](repeating: 0, count: width * height * 4)
        ctx.render(
            image,
            toBitmap: &rendered,
            rowBytes: width * 4 * MemoryLayout<Float>.size,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBAf,
            colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!
        )
        return rendered
    }

    private func meanLuma(_ rgba: [Float]) -> Double {
        var sum = 0.0
        var count = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            sum += luma(rgba, offset: i)
            count += 1
        }
        return sum / Double(count)
    }

    private func localNoise(_ rgba: [Float], width: Int = 64, height: Int = 48) -> Double {
        var sum = 0.0
        var count = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let center = luma(rgba, x: x, y: y, width: width)
                let around = (
                    luma(rgba, x: x - 1, y: y, width: width) +
                    luma(rgba, x: x + 1, y: y, width: width) +
                    luma(rgba, x: x, y: y - 1, width: width) +
                    luma(rgba, x: x, y: y + 1, width: width)
                ) * 0.25
                sum += abs(center - around)
                count += 1
            }
        }
        return sum / Double(count)
    }

    private func meanEdge(_ rgba: [Float], width: Int = 64, height: Int = 48) -> Double {
        var sum = 0.0
        var count = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let dx = luma(rgba, x: x + 1, y: y, width: width) - luma(rgba, x: x - 1, y: y, width: width)
                let dy = luma(rgba, x: x, y: y + 1, width: width) - luma(rgba, x: x, y: y - 1, width: width)
                sum += sqrt(dx * dx + dy * dy)
                count += 1
            }
        }
        return sum / Double(count)
    }

    private func meanChroma(_ rgba: [Float]) -> Double {
        var sum = 0.0
        var count = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let y = luma(rgba, offset: i)
            sum += sqrt(pow(Double(rgba[i]) - y, 2) + pow(Double(rgba[i + 1]) - y, 2) + pow(Double(rgba[i + 2]) - y, 2))
            count += 1
        }
        return sum / Double(count)
    }

    private func cornerMean(_ rgba: [Float], width: Int = 64) -> Double {
        sampleMean(rgba, width: width, xRange: 0..<12, yRange: 0..<12)
    }

    private func centerMean(_ rgba: [Float], width: Int = 64) -> Double {
        sampleMean(rgba, width: width, xRange: 26..<38, yRange: 18..<30)
    }

    private func sampleMean(_ rgba: [Float], width: Int, xRange: Range<Int>, yRange: Range<Int>) -> Double {
        var sum = 0.0
        var count = 0
        for y in yRange {
            for x in xRange {
                sum += luma(rgba, x: x, y: y, width: width)
                count += 1
            }
        }
        return sum / Double(count)
    }

    private func luma(_ rgba: [Float], x: Int, y: Int, width: Int) -> Double {
        luma(rgba, offset: (y * width + x) * 4)
    }

    private func luma(_ rgba: [Float], offset: Int) -> Double {
        Double(rgba[offset]) * 0.2126 + Double(rgba[offset + 1]) * 0.7152 + Double(rgba[offset + 2]) * 0.0722
    }
}
