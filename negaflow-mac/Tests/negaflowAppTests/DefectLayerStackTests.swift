import Chromabase
import CoreGraphics
import XCTest
@testable import negaflowApp

/// 고르기 전에 계산해 둔 패치로 쌓은 결과는 그 자리에서 계산한 결과와 화소가 같아야 하고,
/// 취소는 묶음을 나눠 돌리는 스레드까지 전달돼야 한다.
final class DefectLayerStackTests: XCTestCase {
    func testPreparedPatchesGiveTheSamePixels() throws {
        let base = try plate(width: 240, height: 180)
        // 둘째 레이어는 첫째 레이어가 고친 자리를 다시 읽는다 — 순서가 틀리면 값이 달라진다.
        let items = [
            Self.item(.brush([DefectStroke(points: [CGPoint(x: 0.3, y: 0.5), CGPoint(x: 0.4, y: 0.5)], thickness: 0.05)])),
            Self.item(.brush([DefectStroke(points: [CGPoint(x: 0.38, y: 0.5), CGPoint(x: 0.6, y: 0.5)], thickness: 0.05)]), strength: 0.6),
            Self.item(.brush([DefectStroke(points: [CGPoint(x: 0.8, y: 0.8)], thickness: 0.05)]), enabled: false),
        ]
        let direct = try XCTUnwrap(DefectLayerStack(items, over: base))
        XCTAssertEqual(Set(direct.patches.keys), Set(items.prefix(2).map(\.id)))
        let prepared = try XCTUnwrap(DefectLayerStack(items, over: base, prepared: direct.patches))
        XCTAssertEqual(prepared.applied.count, direct.applied.count)
        for (left, right) in zip(prepared.applied, direct.applied) { XCTAssertTrue(left.patch.image === right.patch.image) }
        XCTAssertEqual(try bytes(prepared.image, base), try bytes(direct.image, base))
        XCTAssertNotEqual(try bytes(direct.image, base), try bytes(CIImage(cgImage: base, options: [.colorSpace: linearColorSpace]), base))
    }

    func testCancellationReachesTheWorkerThreads() async throws {
        let base = try plate(width: 64, height: 64)
        let calls = Counter()
        let plate = Plate(image: base)
        let finished = await Task.detached { DefectLayerStackTests.finishesAfterCancellation(plate) }.value
        XCTAssertFalse(finished)

        // 계산이 시작된 뒤 취소해도 나머지 묶음은 시작하지 않는다.
        let clusters = (0..<400).map { index in
            InfraredDefectRemoval.Cluster(roiYup: CGRect(x: index % 32, y: 8, width: 16, height: 16),
                                          maskRGBA8: Data(repeating: 255, count: 16 * 16 * 4), width: 16, height: 16)
        }
        let image = CIImage(cgImage: base, options: [.colorSpace: linearColorSpace])
        let patches = infraredClusterPatches(clusters, base: image) { calls.next() > 20 }
        XCTAssertNil(patches)
    }

    /// Swift 6.3 은 Sendable 이 아닌 CGImage 를 잡은 작업 클로저를 검사하지 못해 컴파일을 멈춘다.
    private struct Plate: @unchecked Sendable { let image: CGImage }

    private static func finishesAfterCancellation(_ plate: Plate) -> Bool {
        withUnsafeCurrentTask { $0?.cancel() }
        let stroke = DefectStroke(points: [CGPoint(x: 0.5, y: 0.5)], thickness: 0.05)
        return DefectLayerStack([item(.brush([stroke]))], over: plate.image) != nil
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    private static func item(_ edit: DefectEdit, strength: Double = 1, enabled: Bool = true) -> DefectEditItem {
        DefectEditItem(edit: edit, enabled: enabled, strength: strength, label: .brush(strokeCount: 1),
                       summaryKind: .brush, preview: [], baseSize: nil)
    }

    private func bytes(_ image: CIImage, _ base: CGImage) throws -> Data {
        let solid = try XCTUnwrap(solidLinearRaw(image.cropped(to: CGRect(x: 0, y: 0, width: base.width, height: base.height))))
        return try XCTUnwrap(solid.dataProvider?.data) as Data
    }

    /// 완만한 그러데이션에 어두운 긁힘 하나가 있는 16bit linear 판.
    private func plate(width: Int, height: Int) throws -> CGImage {
        var pixels = [UInt16](repeating: 65535, count: width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let scratch = abs(y - height / 2) < 2 && x > width / 4 && x < width * 2 / 3
            for c in 0..<3 { pixels[(y * width + x) * 4 + c] = scratch ? 3000 : UInt16(20000 + x * 60 + y * 40 + c * 900) }
        } }
        let data = pixels.withUnsafeBytes { Data($0) }
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: width * 8, space: linearColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: XCTUnwrap(CGDataProvider(data: data as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}
