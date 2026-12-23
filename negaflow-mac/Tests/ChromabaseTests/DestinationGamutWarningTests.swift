import CoreGraphics
import CoreImage
import XCTest
@testable import Chromabase

final class DestinationGamutWarningTests: XCTestCase {
    private let linearSRGB = CGColorSpace(name: CGColorSpace.linearSRGB)!

    func testSRGBInteriorAndBoundaryColorsDoNotProduceFalseWarnings() throws {
        let image = makeImage([
            [128, 128, 128, 255],
            [0, 0, 0, 255],
            [255, 255, 255, 255],
            [255, 0, 0, 255],
            [0, 255, 0, 255],
            [0, 0, 255, 255],
        ])
        let settings = SoftProofSettings(isEnabled: true, colorSpace: .sRGB)

        let result = try XCTUnwrap(DestinationGamutWarning.makeOverlay(
            for: image,
            context: makeContext(),
            settings: settings
        ))

        XCTAssertEqual(result.overlay.width, 6)
        XCTAssertEqual(result.overlay.height, 1)
        XCTAssertEqual(result.totalPixelCount, 6)
        XCTAssertEqual(result.warningPixelCount, 0)
        XCTAssertFalse(result.containsWarnings)
    }

    func testNarrowOutputProfileProducesRealColorSyncGamutMask() throws {
        let profile = try XCTUnwrap(narrowRGBColorSpace().copyICCData() as Data?)
        XCTAssertNotNil(SoftProof.rgbOutputColorSpace(fromICCData: profile))
        let image = makeImage([
            [128, 128, 128, 255],
            [254, 1, 1, 255],
            [1, 254, 1, 255],
            [1, 1, 254, 255],
        ])
        let settings = SoftProofSettings(
            isEnabled: true,
            colorSpace: .sRGB,
            iccProfileData: profile
        )

        let result = try XCTUnwrap(DestinationGamutWarning.makeOverlay(
            for: image,
            context: makeContext(),
            settings: settings
        ))

        XCTAssertTrue(DestinationGamutWarning.isSupported(for: settings))
        XCTAssertGreaterThan(result.warningPixelCount, 0)
        XCTAssertLessThanOrEqual(result.warningPixelCount, result.totalPixelCount)
        XCTAssertTrue(result.containsWarnings)
        XCTAssertGreaterThan(maximumAlpha(in: result.overlay), 0)
    }

    /// LUT형 대상은 macOS 27에서 1-bit 요청에도 픽셀당 4바이트를 썼다. 보정으로 고른 방식이
    /// 요청 크기 안에서만 쓰고, 재현 불가 색을 실제로 가려내야 한다.
    func testLookupTableDestinationUsesCalibratedMaskWithinRequestedSize() throws {
        let cmyk = try XCTUnwrap(
            CGColorSpace(name: CGColorSpace.genericCMYK)?.copyICCData() as Data?
        )
        let check = try XCTUnwrap(DestinationGamutCheck.make(destinationICC: cmyk))
        XCTAssertNotEqual(check.mode, .deviceRange)

        let width = 37
        let height = 3
        var rgbx: [UInt8] = []
        for index in 0..<(width * height) {
            rgbx += index.isMultiple(of: 2) ? [128, 128, 128, 255] : [1, 1, 254, 255]
        }
        let mask = try XCTUnwrap(check.outOfGamutMask(rgbx: rgbx, width: width, height: height))

        XCTAssertEqual(mask.count, width * height)
        XCTAssertTrue(mask.allSatisfy { $0 == 0 || $0 == 1 })
        for index in 0..<(width * height) {
            XCTAssertEqual(mask[index], index.isMultiple(of: 2) ? 0 : 1, "pixel \(index)")
        }
    }

    /// 색별 판정표는 사진 화소를 ColorSync 에 직접 넣은 판정과 한 화소도 달라서는 안 된다.
    func testGamutTableMatchesDirectConversionForEveryPixel() throws {
        let destinations: [(String, CGColorSpace?)] = [
            ("sRGB", CGColorSpace(name: CGColorSpace.sRGB)),
            ("P3", CGColorSpace(name: CGColorSpace.displayP3)),
            ("narrow", narrowRGBColorSpace()),
            ("LUT", CGColorSpace(name: CGColorSpace.genericCMYK)),
        ]
        let (width, height) = (311, 257)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        var pixels = [UInt8]()
        for index in 0..<(width * height) {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let random = state >> 24
            let saturated = index.isMultiple(of: 3)
            pixels += [saturated ? (random & 1 == 0 ? 0 : 255) : UInt8(random & 255),
                       UInt8(random >> 8 & 255), UInt8(random >> 16 & 255), index.isMultiple(of: 11) ? 0 : 255]
        }
        let judged = pixels.enumerated().map { index, value in
            index % 4 == 3 ? UInt8(255) : min(max(value, 1), 254)
        }
        for (name, space) in destinations {
            let icc = try XCTUnwrap(space?.copyICCData() as Data?)
            let check = try XCTUnwrap(DestinationGamutCheck.make(destinationICC: icc))
            let direct = try XCTUnwrap(check.outOfGamutMask(rgbx: judged, width: width, height: height))
            let table = try XCTUnwrap(DestinationGamutTable(destinationICC: icc))
            var overlay = [UInt8](repeating: 0, count: pixels.count)
            var warnings = 0
            pixels.withUnsafeBufferPointer { source in
                overlay.withUnsafeMutableBufferPointer { overlay in
                    for y in 0..<height {
                        warnings += table.markRow(source.baseAddress! + y * width * 4, width: width,
                                                  into: overlay.baseAddress! + y * width * 4)
                    }
                }
            }
            let expected = (0..<(width * height)).map { direct[$0] != 0 && pixels[$0 * 4 + 3] != 0 }
            XCTAssertEqual((0..<(width * height)).map { overlay[$0 * 4 + 3] != 0 }, expected, name)
            XCTAssertEqual(warnings, expected.count { $0 }, name)
            XCTAssertEqual(table.hasOutOfGamutColors, name == "narrow" || name == "LUT", name)
        }
    }

    func testMalformedOrDisabledProfileFailsClosed() {
        let image = makeImage([[254, 1, 1, 255]])
        let malformed = SoftProofSettings(
            isEnabled: true,
            colorSpace: .sRGB,
            iccProfileData: Data([0, 1, 2])
        )
        let disabled = SoftProofSettings(isEnabled: false, colorSpace: .sRGB)

        XCTAssertNil(DestinationGamutWarning.makeOverlay(
            for: image,
            context: makeContext(),
            settings: malformed
        ))
        XCTAssertFalse(DestinationGamutWarning.isSupported(for: malformed))
        XCTAssertNil(DestinationGamutWarning.makeOverlay(
            for: image,
            context: makeContext(),
            settings: disabled
        ))
    }

    private func makeContext() -> CIContext {
        CIContext(options: [
            .workingColorSpace: linearSRGB,
            .outputColorSpace: linearSRGB,
            .useSoftwareRenderer: true,
        ])
    }

    private func makeImage(_ pixels: [[UInt8]]) -> CIImage {
        let bytes = pixels.flatMap { $0 }
        return CIImage(
            bitmapData: Data(bytes),
            bytesPerRow: pixels.count * 4,
            size: CGSize(width: pixels.count, height: 1),
            format: .RGBA8,
            colorSpace: linearSRGB
        )
    }

    private func narrowRGBColorSpace() -> CGColorSpace {
        CGColorSpace(
            calibratedRGBWhitePoint: [0.95047, 1.0, 1.08883],
            blackPoint: [0.0, 0.0, 0.0],
            gamma: [2.2, 2.2, 2.2],
            matrix: [
                0.36, 0.30, 0.20,
                0.30, 0.36, 0.20,
                0.20, 0.30, 0.36,
            ]
        )!
    }

    private func maximumAlpha(in image: CGImage) -> UInt8 {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ci = CIImage(cgImage: image)
        makeContext().render(
            ci,
            toBitmap: &pixels,
            rowBytes: image.width * 4,
            bounds: ci.extent,
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }.max() ?? 0
    }
}
