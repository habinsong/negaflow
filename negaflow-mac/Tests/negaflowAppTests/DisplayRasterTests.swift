import CoreImage
import XCTest
@testable import negaflowApp

/// 화면용 화상은 `createCGImage` 와 같은 색을 내야 하고, 화소를 다시 읽는 쪽(히스토그램·자동 보정)도
/// 같은 값을 받아야 한다.
final class DisplayRasterTests: XCTestCase {
    private let context = CIContext()

    func testMatchesCreateCGImage() throws {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        for (width, height, origin, space) in [
            (640, 427, CGPoint.zero, sRGB),
            (333, 201, CGPoint(x: 17, y: -9), sRGB),
            (257, 129, CGPoint.zero, CGColorSpace(name: CGColorSpace.displayP3)!),
        ] {
            let rect = CGRect(x: origin.x, y: origin.y, width: CGFloat(width), height: CGFloat(height))
            let image = fixture(rect)
            let expected = try XCTUnwrap(context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: space))
            let actual = try XCTUnwrap(DisplayRaster.makeCGImage(image, from: rect, context: context, colorSpace: space))
            XCTAssertEqual(actual.width, width)
            XCTAssertEqual(actual.height, height)
            XCTAssertEqual(actual.colorSpace?.name, space.name)
            XCTAssertEqual(try drawn(actual, in: space), try drawn(expected, in: space))
            XCTAssertEqual(try rendered(actual, in: space), try rendered(expected, in: space))
        }
    }

    func testFractionalExtentKeepsCreateCGImageRounding() throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let rect = CGRect(x: 0.25, y: 0.5, width: 100.4, height: 80.2)
        let image = fixture(rect.insetBy(dx: -4, dy: -4))
        let expected = try XCTUnwrap(context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: space))
        let actual = try XCTUnwrap(DisplayRaster.makeCGImage(image, from: rect, context: context, colorSpace: space))
        XCTAssertEqual(actual.width, expected.width)
        XCTAssertEqual(actual.height, expected.height)
    }

    /// 그라데이션 위에 반투명·투명 영역을 둔다(원근 보정의 빈 곳).
    private func fixture(_ rect: CGRect) -> CIImage {
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: rect.minX, y: rect.minY), "inputPoint1": CIVector(x: rect.maxX, y: rect.maxY),
            "inputColor0": CIColor(red: 0.02, green: 0.5, blue: 0.9), "inputColor1": CIColor(red: 0.95, green: 0.3, blue: 0.1),
        ])!.outputImage!
        let half = CIImage(color: CIColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 0.5))
            .cropped(to: CGRect(x: rect.minX, y: rect.minY, width: rect.width / 3, height: rect.height))
        let clear = CGRect(x: rect.midX, y: rect.minY, width: rect.width / 4, height: rect.height / 2)
        return half.composited(over: gradient.cropped(to: rect))
            .applyingFilter("CISourceOutCompositing", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .white).cropped(to: clear),
            ]).cropped(to: rect)
    }

    private func drawn(_ image: CGImage, in space: CGColorSpace) throws -> [UInt8] {
        let target = try XCTUnwrap(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        target.interpolationQuality = .none
        target.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(target.data)
        return Array(UnsafeRawBufferPointer(start: data, count: image.width * image.height * 4))
    }

    private func rendered(_ image: CGImage, in space: CGColorSpace) throws -> [UInt8] {
        let source = CIImage(cgImage: image)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        context.render(source, toBitmap: &bytes, rowBytes: image.width * 4, bounds: source.extent,
                       format: .RGBA8, colorSpace: space)
        return bytes
    }
}
