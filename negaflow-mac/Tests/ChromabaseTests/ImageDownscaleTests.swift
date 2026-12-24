import CoreImage
import XCTest
@testable import Chromabase

/// 줄인 그림의 가장자리가 어두워지거나 투명해지지 않는지, 화소 자리가 밀리지 않는지 본다.
final class ImageDownscaleTests: XCTestCase {
    private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

    func testEveryPixelOfAFlatFieldKeepsItsValueAndAlpha() {
        // 마지막 셋은 줄인 크기가 정수로 떨어지지 않는다(666.67 · 851.64 · 1331.2).
        for (width, height, longEdge) in [(4_000, 3_000, 1_600), (3_000, 2_000, 1_000), (6_048, 4_024, 1_280), (3_337, 5_011, 1_999)] {
            let flat = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: linear)!)
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            let scaled = ImageDownscale.lanczos(flat, longEdge: CGFloat(longEdge))
            let ratio = Double(longEdge) / Double(max(width, height))
            XCTAssertEqual(scaled.extent, CGRect(
                x: 0, y: 0, width: (Double(width) * ratio).rounded(), height: (Double(height) * ratio).rounded()
            ))
            let pixels = render(scaled)
            for (channel, value) in [(0, Float(0.5)), (1, 0.5), (2, 0.5), (3, 1)] {
                let worst = stride(from: channel, to: pixels.count, by: 4).map { abs(pixels[$0] - value) }.max() ?? 1
                XCTAssertLessThan(worst, 0.002, "\(width)x\(height) 채널 \(channel)")
            }
        }
    }

    func testARampKeepsItsPositionOnBothAxes() {
        let width = 1_500, height = 1_000
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                pixels[(y * width + x) * 4] = (Float(x) + 0.5) / Float(width)
                pixels[(y * width + x) * 4 + 1] = (Float(y) + 0.5) / Float(height)
            }
        }
        let ramp = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
            size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: linear
        )
        let scaled = ImageDownscale.lanczos(ramp, longEdge: 500)
        let output = render(scaled), outWidth = Int(scaled.extent.width), outHeight = Int(scaled.extent.height)
        XCTAssertEqual(outHeight, 333)
        var worst: Float = 0
        for y in 4..<(outHeight - 4) {
            for x in 4..<(outWidth - 4) {
                let index = (y * outWidth + x) * 4
                worst = max(worst, abs(output[index] * Float(outWidth) - Float(x) - 0.5),
                            abs(output[index + 1] * Float(outHeight) - Float(y) - 0.5))
            }
        }
        XCTAssertLessThan(worst, 0.05, "화소 단위 위치 오차")
    }

    /// 알파 칸이 없는 24·48비트 CGImage 를 바로 늘리면 Core Image 가 안쪽 화소까지 틀리게 읽는다.
    /// 스캔 TIFF 가 이 형식이다. 같은 값의 4채널 그림과 결과가 같아야 한다.
    func testThreeChannelBitmapsMatchTheSamePixelsWithAnAlphaSlot() throws {
        let width = 300, height = 200
        var values = [UInt16](), padded = [UInt16]()
        for index in 0..<(width * height) {
            let pixel = (0..<3).map { UInt16(truncatingIfNeeded: (index * 3 + $0) &* 40_503) }
            values += pixel
            padded += pixel + [65_535]
        }
        func image(_ data: [UInt16], channels: Int, alpha: CGImageAlphaInfo) throws -> CIImage {
            let provider = try XCTUnwrap(CGDataProvider(data: data.withUnsafeBytes { Data($0) } as CFData))
            return CIImage(cgImage: try XCTUnwrap(CGImage(
                width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16 * channels,
                bytesPerRow: width * 2 * channels, space: linear,
                bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )))
        }
        let three = try image(values, channels: 3, alpha: .none)
        let four = try image(padded, channels: 4, alpha: .noneSkipLast)
        for orientation: Int32 in [1, 6] {
            let a = render(ImageDownscale.lanczos(three.oriented(forExifOrientation: orientation), longEdge: 97))
            let b = render(ImageDownscale.lanczos(four.oriented(forExifOrientation: orientation), longEdge: 97))
            XCTAssertLessThan(zip(a, b).map { abs($0 - $1) }.max() ?? 1, 0.001, "방향 \(orientation)")
            let cell = CGRect(x: 0, y: 0, width: 97, height: 61)
            let c = render(ImageDownscale.placed(PrintCompositionRenderer.isolated(three.oriented(forExifOrientation: orientation)), in: cell))
            let d = render(ImageDownscale.placed(PrintCompositionRenderer.isolated(four.oriented(forExifOrientation: orientation)), in: cell))
            XCTAssertLessThan(zip(c, d).map { abs($0 - $1) }.max() ?? 1, 0.001, "인화 배치 방향 \(orientation)")
        }
    }

    /// 인화 용지의 칸에 놓을 때. 출력이 담을 수 없는 잔무늬는 평평한 면이 되어야 하고, 담을 수 있는 무늬는 남아야 한다.
    func testPlacingIntoASmallCellDoesNotTurnFinePatternIntoBands() {
        for (scale, period, survives) in [(0.0983, 9.0, false), (0.2, 3.2, false), (0.58, 2.2, false), (0.58, 9.0, true)] {
            let source = stripes(width: 1_500, height: 300, period: period)
            let rect = CGRect(x: 10.3, y: 7.6, width: 1_500 * scale, height: 300 * scale)
            let placed = ImageDownscale.placed(source, in: rect)
            XCTAssertEqual(placed.extent.width, rect.integral.width, accuracy: 1)
            let inner = rect.insetBy(dx: rect.width / 4, dy: rect.height / 4).integral
            let values = stride(from: 0, to: Int(inner.width * inner.height) * 4, by: 4)
            let pixels = render(placed.cropped(to: inner))
            let mean = values.map { Double(pixels[$0]) }.reduce(0, +) / Double(values.underestimatedCount)
            let deviation = (values.map { pow(Double(pixels[$0]) - mean, 2) }.reduce(0, +) / Double(values.underestimatedCount)).squareRoot()
            XCTAssertEqual(mean, 0.5, accuracy: 0.01, "배율 \(scale) 주기 \(period)")
            if survives { XCTAssertGreaterThan(deviation, 0.25) } else { XCTAssertLessThan(deviation, 0.01, "배율 \(scale) 주기 \(period)") }
        }
    }

    /// 칸은 화소 경계에 떨어지지 않는다. 소수 자리까지 맞게 놓이고, 늘리는 자리는 지금까지와 같은 보간이다.
    func testPlacingKeepsFractionalPositionOnBothAxes() {
        let width = 900, height = 600
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                pixels[(y * width + x) * 4] = (Float(x) + 0.5) / Float(width)
                pixels[(y * width + x) * 4 + 1] = (Float(height - 1 - y) + 0.5) / Float(height)
            }
        }
        let ramp = CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
            size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: linear
        ).transformed(by: CGAffineTransform(translationX: 40, y: -25))
        for rect in [CGRect(x: 21.37, y: 13.81, width: 311.4, height: 207.9), CGRect(x: 5.25, y: 9.5, width: 1_350.5, height: 900.25)] {
            let inner = rect.insetBy(dx: 8, dy: 8).integral
            let output = render(ImageDownscale.placed(ramp, in: rect).cropped(to: inner))
            var worst: CGFloat = 0
            for y in 0..<Int(inner.height) {
                for x in 0..<Int(inner.width) {
                    let index = (y * Int(inner.width) + x) * 4
                    let centerX = inner.minX + CGFloat(x) + 0.5, centerY = inner.maxY - CGFloat(y) - 0.5
                    worst = max(worst, abs(rect.minX + CGFloat(output[index]) * rect.width - centerX),
                                abs(rect.minY + CGFloat(output[index + 1]) * rect.height - centerY))
                }
            }
            XCTAssertLessThan(worst, 0.1, "화소 단위 위치 오차 \(rect)")
        }
    }

    /// 화소 경계에 떨어지지 않게 자른 영역도 칸의 양끝까지 닿는다.
    func testAFractionalSourceAreaFillsTheWholeCell() {
        let photo = CIImage(color: CIColor(red: 0, green: 1, blue: 0, colorSpace: linear)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 300, height: 100))
        for (area, rect) in [
            (CGRect(x: 117.837, y: 0, width: 64.326, height: 100), CGRect(x: 14.17, y: 14.17, width: 259.65, height: 403.65)),
            (CGRect(x: 40.6, y: 10.2, width: 200.3, height: 80.7), CGRect(x: 5.5, y: 3.25, width: 60.09, height: 24.21)),
        ] {
            let inner = CGRect(x: rect.minX.rounded(.up), y: rect.minY.rounded(.up),
                               width: rect.maxX.rounded(.down) - rect.minX.rounded(.up),
                               height: rect.maxY.rounded(.down) - rect.minY.rounded(.up))
            let pixels = render(ImageDownscale.placed(photo, from: area, in: rect).cropped(to: inner))
            XCTAssertEqual(pixels.count, Int(inner.width * inner.height) * 4)
            for channel in [1, 3] {
                let lowest = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }.min() ?? 0
                XCTAssertGreaterThan(lowest, 0.99, "칸 \(rect) 채널 \(channel)")
            }
        }
    }

    private func stripes(width: Int, height: Int, period: Double) -> CIImage {
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for x in 0..<width {
            let value = Float(0.5 + 0.4 * sin(2 * .pi * (Double(x) + 0.5) / period))
            for y in 0..<height { for channel in 0..<3 { pixels[(y * width + x) * 4 + channel] = value } }
        }
        return CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
            size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: linear
        )
    }

    func testAnImageAlreadySmallEnoughIsReturnedAsIs() {
        let image = CIImage(color: .gray).cropped(to: CGRect(x: 3, y: 5, width: 100, height: 60))
        XCTAssertEqual(ImageDownscale.lanczos(image, longEdge: 100).extent, image.extent)
        XCTAssertEqual(ImageDownscale.lanczos(image, longEdge: 0).extent, image.extent)
        XCTAssertEqual(ImageDownscale.lanczos(image, longEdge: 50).extent, CGRect(x: 0, y: 0, width: 50, height: 30))
    }

    private func render(_ image: CIImage) -> [Float] {
        let context = CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAf])
        let width = Int(image.extent.width), height = Int(image.extent.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(image, toBitmap: &pixels, rowBytes: width * 16, bounds: image.extent, format: .RGBAf, colorSpace: linear)
        return pixels
    }
}
