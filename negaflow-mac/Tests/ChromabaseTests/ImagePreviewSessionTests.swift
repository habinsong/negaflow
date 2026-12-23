import CoreImage
import ImageIO
import XCTest
@testable import Chromabase

final class ImagePreviewSessionTests: XCTestCase {
    private final class WeakSession {
        weak var value: ImagePreviewSession?
        init(_ value: ImagePreviewSession?) { self.value = value }
    }
    func testTIFFSessionPreservesColorAlphaAndOrientationAndReleasesOwner() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for gray in [false, true] {
            for alpha in gray ? [false] : [false, true] {
                for spaceName in gray ? [CGColorSpace.linearGray] : [CGColorSpace.linearSRGB, CGColorSpace.adobeRGB1998] {
                    let space = try XCTUnwrap(CGColorSpace(name: spaceName))
                    let width = 128, height = 96, channels = gray ? 1 : alpha ? 4 : 3
                    var values = [UInt16](repeating: 0, count: width * height * channels)
                    for i in values.indices { values[i] = UInt16((i * 199) % (alpha ? 30000 : 65536)) }
                    if alpha { for i in stride(from: 3, to: values.count, by: 4) { values[i] = 32768 } }
                    let data = values.withUnsafeBytes { Data($0) }
                    let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
                    let cg = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 16,
                        bitsPerPixel: channels * 16, bytesPerRow: width * channels * 2, space: space,
                        bitmapInfo: CGBitmapInfo(rawValue: (alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : 0)
                            | CGBitmapInfo.byteOrder16Little.rawValue), provider: provider,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent))
                    let url = root.appendingPathComponent(UUID().uuidString + ".tiff")
                    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,
                        "public.tiff" as CFString, 1, nil))
                    CGImageDestinationAddImage(destination, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
                    XCTAssertTrue(CGImageDestinationFinalize(destination))
                    let original = try Data(contentsOf: url)
                    var session: ImagePreviewSession? = ImagePreviewSession(url: url, inputGamma: .automatic,
                        rawRendering: .sceneLinear, applyOrientation: true)
                    let owner = WeakSession(session)
                    let first = try XCTUnwrap(session?.preview(maxDimension: 64))
                    let settled = try XCTUnwrap(session?.preview(maxDimension: 256))
                    let expected = try ImageLoader.loadImportedDecoded(url, inputGamma: .automatic).image
                    XCTAssertEqual(first.image.extent.size, CGSize(width: 48, height: 64))
                    XCTAssertEqual(settled.image.extent.size, expected.extent.size)
                    session = nil
                    XCTAssertNil(owner.value, "A completed selection must release its decoder")
                    let error = zip(pixels(settled.image), pixels(expected)).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
                    XCTAssertLessThan(error, 0.0005, "\(spaceName), alpha=\(alpha)")
                    XCTAssertEqual(try Data(contentsOf: url), original)
                }
            }
        }
    }

    /// JPEG 도 원본을 한 번만 풀어 첫 화면과 정착에 나눠 쓴다. 방향·색은 내보내기가 읽는 원본과 같아야
    /// 하고, 정착 상한보다 작은 원본은 원래 경로로 넘어가야 한다.
    func testStandardImageSessionMatchesFullDecodeAndLeavesSmallSourcesAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ width: Int, _ height: Int, space name: CFString) throws -> URL {
            var values = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    values[i] = UInt8(x * 255 / width); values[i + 1] = UInt8(y * 255 / height); values[i + 2] = 96
                }
            }
            let provider = try XCTUnwrap(CGDataProvider(data: Data(values) as CFData))
            let cg = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: try XCTUnwrap(CGColorSpace(name: name)),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let url = root.appendingPathComponent(UUID().uuidString + ".jpg")
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, cg, [kCGImagePropertyOrientation: 6,
                kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return url
        }
        func session(_ url: URL) -> ImagePreviewSession {
            ImagePreviewSession(url: url, inputGamma: .automatic, rawRendering: .cameraNativeNegative, applyOrientation: true)
        }
        for space in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            let url = try write(4000, 800, space: space)
            XCTAssertTrue(ImagePreviewSession.canShareDecode(url, rawRendering: .cameraNativeNegative))
            let shared = session(url)
            let first = try XCTUnwrap(shared.preview(maxDimension: 1000))
            let settled = try XCTUnwrap(shared.preview(maxDimension: 3600))
            XCTAssertEqual(first.image.extent.size, CGSize(width: 200, height: 1000))
            XCTAssertEqual(settled.image.extent.size, CGSize(width: 720, height: 3600))
            XCTAssertFalse(settled.usesLinearSRGB)
            let full = try ImageLoader.loadImportedDecoded(url, inputGamma: .automatic).image
            let expected = full.applyingFilter("CILanczosScaleTransform",
                parameters: [kCIInputScaleKey: 0.9, kCIInputAspectRatioKey: 1])
                .cropped(to: CGRect(x: 0, y: 0, width: 720, height: 3600))
            let error = zip(pixels(settled.image), pixels(expected)).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
            XCTAssertLessThan(error, 0.0005, "\(space)")
        }
        XCTAssertNil(try session(write(1200, 800, space: CGColorSpace.sRGB)).preview(maxDimension: 1000))
        XCTAssertFalse(ImagePreviewSession.canShareDecode(root.appendingPathComponent("a.nef"),
            rawRendering: .cameraNativeNegative))
    }

    func testAppleRAWSessionMatchesIndependentDecoderAtBothScales() throws {
        guard let path = ProcessInfo.processInfo.environment["NEGAFLOW_APPLE_RAW_SAMPLE"] else {
            throw XCTSkip("Set NEGAFLOW_APPLE_RAW_SAMPLE to a supported DNG")
        }
        let url = URL(fileURLWithPath: path)
        let unsupported = ImagePreviewSession(url: url, inputGamma: try .power(1.8),
            rawRendering: .cameraRendered, applyOrientation: true)
        XCTAssertThrowsError(try unsupported.preview(maxDimension: 1280))
        for rendering: ImageLoader.RAWRendering in [.sceneLinear, .cameraRendered] {
            let session = ImagePreviewSession(url: url, inputGamma: .automatic,
                rawRendering: rendering, applyOrientation: true)
            for dimension: CGFloat in [1280, 3600] {
                let actual = try XCTUnwrap(session.preview(maxDimension: dimension))
                let expected = try XCTUnwrap(ImageLoader.loadImportedPreview(url, maxDimension: dimension,
                    highResolutionThreshold: 0, rawRendering: rendering))
                XCTAssertEqual(actual.image.extent, expected.image.extent)
                let error = zip(pixels(actual.image), pixels(expected.image)).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
                XCTAssertLessThan(error, 0.0005)
            }
        }
    }

    private func pixels(_ image: CIImage) -> [Float] {
        var result = [Float](repeating: 0, count: Int(image.extent.width * image.extent.height) * 4)
        ChromabaseEngine.sharedLinearRenderContext.render(image, toBitmap: &result,
            rowBytes: Int(image.extent.width) * 16, bounds: image.extent, format: .RGBAf,
            colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB))
        return result
    }
}
