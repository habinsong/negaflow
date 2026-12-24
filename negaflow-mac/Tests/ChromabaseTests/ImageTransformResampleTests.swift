import CoreImage
import XCTest
import simd
@testable import Chromabase

final class ImageTransformResampleTests: XCTestCase {
    private let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private lazy var context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAf])

    private func image(width: Int, height: Int, _ value: (Int, Int) -> Float) -> CIImage {
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = value(x, y)
                for channel in 0..<3 { pixels[(y * width + x) * 4 + channel] = v }
            }
        }
        return CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: space)
    }

    private func pixels(_ image: CIImage) -> (values: [Float], width: Int, height: Int) {
        let width = Int(image.extent.width), height = Int(image.extent.height)
        var values = [Float](repeating: 0, count: width * height * 4)
        context.render(image, toBitmap: &values, rowBytes: width * 16, bounds: image.extent,
                       format: .RGBAf, colorSpace: space)
        return (values, width, height)
    }

    /// 화소 중간에서 자르면 테두리가 반투명해지고, 알파를 버리는 내보내기에서 어두운 선이 된다.
    func testCropAndStraightenLeaveNoFadedBorder() {
        let source = image(width: 301, height: 203) { _, _ in 0.5 }
        let transforms = [
            ImageTransform(cropRect: SIMD4(0.1234, 0.2345, 0.6111, 0.5777)),
            ImageTransform(straightenAngle: 1.3),
            ImageTransform(rotation: .deg90, flipHorizontal: true, cropRect: SIMD4(0.013, 0.027, 0.9, 0.91),
                           straightenAngle: -7.7),
            ImageTransform(straightenAngle: 2, perspective: PerspectiveCorrection(vertical: 30, constrainCrop: true)),
        ]
        for transform in transforms {
            for fill in [ImageTransformFill.white, .transparent] {
                let result = pixels(ImageTransformStage.apply(to: source, transform: transform, fill: fill))
                var worst: Float = 0
                for i in 0..<(result.width * result.height) {
                    worst = max(worst, abs(result.values[i * 4] - 0.5), abs(result.values[i * 4 + 3] - 1))
                }
                XCTAssertLessThan(worst, 1e-4, "\(transform)")
            }
        }
    }

    func testStraightenKeepsFineDetailWithoutRinging() {
        let frequency = 0.3, angle = 1.64
        let source = image(width: 600, height: 400) { x, _ in Float(0.5 + 0.4 * cos(2 * .pi * frequency * Double(x))) }
        let result = pixels(ImageTransformStage.apply(
            to: source, transform: ImageTransform(straightenAngle: angle), fill: .white
        ))
        let theta = angle * .pi / 180
        var signal = 0.0, power = 0.0, low: Float = 1, high: Float = 0
        for y in 0..<result.height {
            for x in 0..<result.width {
                let value = result.values[(y * result.width + x) * 4]
                low = min(low, value); high = max(high, value)
                let dx = Double(x) + 0.5 - Double(result.width) / 2, dy = Double(y) + 0.5 - Double(result.height) / 2
                let wave = cos(2 * .pi * frequency * (300 + dx * cos(theta) + dy * sin(theta) - 0.5))
                signal += (Double(value) - 0.5) / 0.4 * wave
                power += wave * wave
            }
        }
        // 이중선형은 0.74 다.
        XCTAssertGreaterThan(signal / power, 0.85)
        XCTAssertGreaterThan(low, 0.0999)
        XCTAssertLessThan(high, 0.9001)
    }

    /// 원근과 수평 보정을 합친 매핑이 좌표 변환(결함·도우미 선이 쓰는 식)과 같은 자리를 가리킨다.
    func testCombinedMappingMatchesTheCoordinateTransform() throws {
        let transform = ImageTransform(
            straightenAngle: 4, perspective: PerspectiveCorrection(vertical: 22, horizontal: -9, rotate: 1.5)
        )
        let size = CGSize(width: 900, height: 600)
        let resample = try XCTUnwrap(ImageTransformResample(transform: transform, orientedSize: size))
        for unit in [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.21, y: 0.3), CGPoint(x: 0.83, y: 0.77)] {
            let expected = transform.displayUnitToBase(unit, baseSize: size)
            let x = Double(unit.x - 0.5) * Double(resample.outputSize.width)
            let y = Double(unit.y - 0.5) * Double(resample.outputSize.height)
            let v: SIMD3<Double> = resample.matrix * SIMD3<Double>(x, y, 1)
            XCTAssertEqual(v.x / v.z + 450, Double(expected.x) * 900, accuracy: 1e-6)
            XCTAssertEqual(v.y / v.z + 300, Double(expected.y) * 600, accuracy: 1e-6)
        }
    }

    func testReducedPictureIsAveragedInsteadOfSkipped() throws {
        // 한 화소짜리 격자를 절반으로 줄이면 평균 회색이어야 한다. 건너뛰어 읽으면 검정이나 흰색이 남는다.
        let source = image(width: 400, height: 400) { x, _ in x % 2 == 0 ? 0.1 : 0.9 }
        let transform = ImageTransform(perspective: PerspectiveCorrection(scale: 50))
        XCTAssertEqual(ImageTransformResample(transform: transform, orientedSize: source.extent.size)?.subsamples, 2)
        let result = pixels(ImageTransformStage.apply(to: source, transform: transform, fill: .white))
        for y in 150..<250 {
            for x in 150..<250 {
                XCTAssertEqual(result.values[(y * 400 + x) * 4], 0.5, accuracy: 0.08)
            }
        }
    }
}
