import CoreGraphics
import ImageIO
import XCTest
@testable import Chromabase
@testable import negaflowApp

/// 베이스는 화상 크기에 따라 답이 달라진다. 화면·이웃 준비·내보내기가 모두 정착 입력에서 잰 값 하나를
/// 쓰는지 본다.
@MainActor
final class FilmBaseMeasurementInputTests: XCTestCase {
    private var directory: URL!
    private var frame: ScanFrame!
    private var model: AppModel!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("base-input-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("negative.tiff")
        try writeNoisyNegative(width: 4200, height: 1400, to: url)
        model = AppModel(libraryCatalogURL: directory.appendingPathComponent("catalog.sqlite"),
                         libraryDefectDirectoryURL: directory.appendingPathComponent("defects"),
                         libraryBackupDirectoryURL: directory.appendingPathComponent("backups"))
        frame = ScanFrame(scanIndex: 1, rawScanURL: url, filmType: .colorNegative, sourceKind: .importedFile)
        model.frames = [frame]
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        model = nil
        frame = nil
    }

    func testAReducedRenderKeepsItsBaseToItself() throws {
        let key = model.filmBaseCacheKey(for: frame)
        let interactive = try DevelopFrameRenderer.render(snapshot(1024))
        XCTAssertTrue(interactive.baseIsProvisional)
        XCTAssertFalse(interactive.rangeShapeAttempted, "롤 교정의 재료도 정착 입력에서만 잰다")
        model.applyBaseCache(interactive, to: frame, baseKey: key)
        XCTAssertNil(frame.cachedBase)
        XCTAssertEqual(snapshot(1024).cachedBase, interactive.base, "끌기끼리는 다시 재지 않는다")
        XCTAssertNil(snapshot(DevelopFrameRenderer.fullMaxDimension).cachedBase)

        let settled = try DevelopFrameRenderer.render(snapshot(DevelopFrameRenderer.fullMaxDimension))
        XCTAssertFalse(settled.baseIsProvisional)
        XCTAssertTrue(settled.rangeShapeAttempted)
        XCTAssertNotEqual(settled.base, interactive.base, "크기에 따라 값이 갈리는 화상이라야 의미가 있다")
        model.applyBaseCache(settled, to: frame, baseKey: key)
        XCTAssertEqual(frame.cachedBase, settled.base)
        XCTAssertNil(frame.provisionalBase)
        XCTAssertEqual(snapshot(1024).cachedBase, settled.base)
    }

    func testAPreparedNeighborMeasuresTheSettledInput() throws {
        let full = snapshot(DevelopFrameRenderer.fullMaxDimension)
        let settled = try DevelopFrameRenderer.render(full)
        var first = snapshot(1024)
        first.preloadedFullPreviewRaw = try XCTUnwrap(DevelopFrameRenderer.settledPreviewInput(full))
        let prepared = try DevelopFrameRenderer.render(first)
        XCTAssertFalse(prepared.baseIsProvisional)
        XCTAssertEqual(prepared.base, settled.base)
        XCTAssertEqual(prepared.rangeShape, settled.rangeShape)
    }

    func testAnUnopenedFrameExportsWithTheBaseTheScreenWouldUse() throws {
        let settled = try DevelopFrameRenderer.render(snapshot(DevelopFrameRenderer.fullMaxDimension))
        let export = ExportFrameSnapshotBuilder.build(
            frame: frame, sourceIdentity: try RenderManifest.sourceIdentity(for: frame.rawScanURL),
            outputURL: directory.appendingPathComponent("out.jpg"), format: .jpeg,
            writeSidecar: false, writeMainFlatMaster: false, writeOriginalRaw: false,
            options: ExportOptions(dpi: 72), scannerModel: nil, backendUsed: nil).snapshot
        XCTAssertNil(export.cachedBase)
        for edge in [300.0, 2048.0] {
            XCTAssertEqual(try ExportDevelopedFrameRenderer.prepareForPrintComposite(
                export, proxyLongEdge: edge).base, settled.base, "긴 변 \(edge)")
        }
    }

    private func snapshot(_ dimension: CGFloat) -> DevelopFrameSnapshot {
        model.makeSnapshot(for: frame, baseKey: model.filmBaseCacheKey(for: frame),
                           needsRawPreview: false, needsNeutralPreview: false, needsDebugPreviews: false,
                           needsThumbnail: false, proxyMaxDimension: dimension)
    }

    /// 가장자리에 미노광 띠가 있고 화소마다 흔들리는 네거티브.
    private func writeNoisyNegative(width: Int, height: Int, to url: URL) throws {
        var pixels = [UInt16](repeating: 0, count: width * height * 3)
        var state: UInt64 = 88172645463325252
        pixels.withUnsafeMutableBufferPointer { buffer in
            for y in 0..<height {
                for x in 0..<width {
                    state ^= state << 13; state ^= state >> 7; state ^= state << 17
                    let noise = Double(state & 1023) / 1023
                    let border = x < width / 12 || x >= width - width / 12
                    let density = border ? 0.06 * noise : 0.25 + 0.9 * Double(y) / Double(height) + 0.2 * noise
                    let value = exp2(-density * 3.32)
                    let index = (y * width + x) * 3
                    buffer[index] = UInt16(value * 0.60 * 65535)
                    buffer[index + 1] = UInt16(value * 0.34 * 65535)
                    buffer[index + 2] = UInt16(value * 0.19 * 65535)
                }
            }
        }
        let image = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: width * 6,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB)),
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue),
            provider: try XCTUnwrap(CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData)),
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }
}
