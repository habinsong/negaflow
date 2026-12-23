import CoreGraphics
import CoreImage
import XCTest
@testable import Chromabase

/// 약 100MB 를 넘는 3채널 원본을 줄여 그리면, 중간 결과 캐시를 끈 Core Image 컨텍스트가 타일 하나를
/// 쓰레기 값으로 채웠다(macOS 27.0). 내보내기와 장면 측정이 함께 쓰는 컨텍스트에서 확인한다.
final class LargeSourceReductionTests: XCTestCase {
    func testReducedLargeScanIsIntact() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        let image = CIImage(cgImage: try scan(width: 6032, height: 4032, space: space))
        for scale in [0.34, 0.6] {
            for context in [ChromabaseEngine.sharedLinearRenderContext, DefectContext.detect] {
                for _ in 0..<3 {
                    let reduced = image.applyingFilter("CILanczosScaleTransform", parameters: [
                        kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1,
                    ])
                    let error = worstError(reduced, columns: 6032 * scale, context: context, space: space)
                    XCTAssertLessThan(error, 0.01, "배율 \(scale)")
                }
            }
        }
    }

    /// 왼쪽 0.25 에서 오른쪽 0.75 로 고르게 밝아지는 화상.
    private func scan(width: Int, height: Int, space: CGColorSpace) throws -> CGImage {
        let row = (0..<width).flatMap { x -> [UInt16] in
            let value = UInt16((0.25 + 0.5 * Double(x) / Double(width)) * 65535)
            return [value, value, value]
        }
        let line = row.withUnsafeBytes { Data($0) }
        var data = Data(capacity: line.count * height)
        for _ in 0..<height { data.append(line) }
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: width * 6,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue),
            provider: try XCTUnwrap(CGDataProvider(data: data as CFData)), decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
    }

    private func worstError(_ image: CIImage, columns: Double, context: CIContext, space: CGColorSpace) -> Float {
        let width = Int(columns) - 32, height = Int(image.extent.height) - 32
        var pixels = [Float](repeating: 0, count: width * height)
        context.render(image, toBitmap: &pixels, rowBytes: width * 4,
                       bounds: CGRect(x: 16, y: 16, width: width, height: height), format: .Rf, colorSpace: space)
        let expected = (0..<width).map { Float(0.25 + 0.5 * (Double($0) + 16.5) / columns) }
        var worst: Float = 0
        pixels.withUnsafeBufferPointer { values in
            expected.withUnsafeBufferPointer { expected in
                // 타일 단위로 깨지므로 몇 줄만 건너뛰며 봐도 놓치지 않는다.
                for y in stride(from: 0, to: height, by: 8) {
                    for x in 0..<width { worst = max(worst, abs(values[y * width + x] - expected[x])) }
                }
            }
        }
        return worst
    }
}
