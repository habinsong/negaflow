import CoreImage
import ScannerKit
import XCTest
@testable import negaflowApp

/// 마지막 편집 뒤 정착을 언제 시작하고 무엇을 이어 쓰는지.
@MainActor
final class DevelopSettlingTests: XCTestCase {

    func testSettlingWaitsOnlyWhileMoreEditsCanArrive() {
        var timing = DevelopSettleTiming()
        timing.noteEdit(at: 10, pointerIsPressed: false)
        XCTAssertTrue(timing.expectsNoMoreEdits(pointerIsPressed: false), "한 번짜리 조절은 바로 정착한다")

        timing.noteEdit(at: 10.04, pointerIsPressed: false)
        XCTAssertFalse(timing.expectsNoMoreEdits(pointerIsPressed: false), "키 반복은 멎을 때까지 기다린다")

        timing.noteEdit(at: 10.08, pointerIsPressed: true)
        XCTAssertFalse(timing.expectsNoMoreEdits(pointerIsPressed: true), "누르고 있으면 다음 값이 올 수 있다")
        XCTAssertTrue(timing.expectsNoMoreEdits(pointerIsPressed: false), "손을 떼면 바로 정착한다")
    }

    func testAnEditStopsTheWaitButKeepsTheDecode() async throws {
        let gate = DispatchSemaphore(value: 0)
        let input = DevelopFramePreviewRaw(image: try image(), usesLinearSRGB: true)
        var delivered = 0
        let preparation = SettledInputPreparation(key: key(), produce: {
            await withCheckedContinuation { done in
                DispatchQueue.global().async { gate.wait(); done.resume() }
            }
            return input
        }, onReady: { _ in delivered += 1 })

        let waiting = Task { await preparation.wait() }
        while !preparation.isAwaited { await Task.yield() }
        preparation.supersede()
        guard case .superseded = await waiting.value else { return XCTFail("편집이 들어오면 기다림을 끝낸다") }
        XCTAssertEqual(delivered, 0)

        gate.signal()
        guard case .ready(let raw) = await preparation.wait() else { return XCTFail("디코드는 끝까지 돈다") }
        XCTAssertTrue(raw.image === input.image)
        XCTAssertEqual(delivered, 1)
    }

    func testCancellingTheWaiterDoesNotLeaveItSuspended() async throws {
        let gate = DispatchSemaphore(value: 0)
        let preparation = SettledInputPreparation(key: key(), produce: {
            await withCheckedContinuation { done in
                DispatchQueue.global().async { gate.wait(); done.resume() }
            }
            return nil
        }, onReady: { _ in })
        let waiting = Task { await preparation.wait() }
        while !preparation.isAwaited { await Task.yield() }
        waiting.cancel()
        guard case .superseded = await waiting.value else { return XCTFail() }
        gate.signal()
        guard case .unavailable = await preparation.wait() else { return XCTFail() }
    }

    func testCameraRAWFirstInputKeepsItsOwnMeasurements() throws {
        let raw = DevelopFramePreviewRaw(image: try image(), usesLinearSRGB: true)
        let model = AppModel()
        let frame = ScanFrame(scanIndex: 1, rawScanURL: URL(fileURLWithPath: "/tmp/a.raf"),
                              filmType: .colorNegative, sourceKind: .importedFile)
        model.frames = [frame]
        let baseKey = model.filmBaseCacheKey(for: frame)
        var snapshot = model.interactiveSnapshot(for: frame, baseKey: baseKey)
        ProvisionalPreviewInput(raw: raw, cleanRawRevision: 0).apply(
            to: &snapshot, measurementKey: model.sceneMeasurementCacheKey(for: frame, baseKey: baseKey))
        XCTAssertTrue(snapshot.preloadedPreviewRaw?.image === raw.image)
        XCTAssertFalse(snapshot.needsRangeShape)
        XCTAssertNil(snapshot.cachedBase)
        XCTAssertNil(frame.cachedSettledPreviewRaw)
    }

    func testReusedGraphIsRenderedOnceWithoutChangingPixels() throws {
        let context = DevelopFrameRenderer.sharedRenderContext
        let source = CIImage(cgImage: try image())
            .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 1.5])
            .transformed(by: CGAffineTransform(translationX: 7, y: -3))
        XCTAssertTrue(DevelopFrameRenderer.workingRaster(source, context: context, isReused: false) === source)

        let raster = DevelopFrameRenderer.workingRaster(source, context: context, isReused: true)
        XCTAssertFalse(raster === source)
        XCTAssertEqual(raster.extent, source.extent)
        let (a, b) = (pixels(source, context), pixels(raster, context))
        let difference = zip(a, b).map { abs(Int($0) - Int($1)) }.max()
        XCTAssertLessThanOrEqual(try XCTUnwrap(difference), 1)
    }

    func testUnchangedValuesDoNotNotifyTheFrame() {
        let frame = ScanFrame(scanIndex: 1, rawScanURL: URL(fileURLWithPath: "/tmp/a.tiff"), filmType: .colorPositive)
        var notifications = 0
        let token = frame.objectWillChange.sink { notifications += 1 }
        frame.setIfChanged(\.hasDevelopedOnce, frame.hasDevelopedOnce)
        XCTAssertEqual(notifications, 0)
        frame.setIfChanged(\.hasDevelopedOnce, !frame.hasDevelopedOnce)
        XCTAssertEqual(notifications, 1)
        token.cancel()
    }

    private func key() -> SettledInputPreparation.Key {
        .init(sourceURL: URL(fileURLWithPath: "/tmp/a.raf"), cleanedURL: nil, sourceRevision: 0, cleanRawRevision: 0)
    }

    private func image() throws -> CGImage {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("settling-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try MockScannerBackend.writeSyntheticNegative(width: 96, height: 64, to: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary))
    }

    private func pixels(_ image: CIImage, _ context: CIContext) -> [UInt8] {
        let bounds = image.extent
        var data = [UInt8](repeating: 0, count: Int(bounds.width) * Int(bounds.height) * 4)
        data.withUnsafeMutableBytes {
            context.render(image, toBitmap: $0.baseAddress!, rowBytes: Int(bounds.width) * 4, bounds: bounds,
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        return data
    }
}
