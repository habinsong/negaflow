import AppKit
import Chromabase
import Foundation

extension AppModel {
    /// 첫 화면만 먼저 발행하고, 나머지 디코드는 정착 입력 준비로 넘긴다. 이 입력의 측정값은 정착 렌더에
    /// 넘기지 않는다.
    func prepareColdCameraRAWPreview(
        _ frame: ScanFrame, snapshot: DevelopFrameSnapshot, revision: Int,
        cleanRawRevision: Int, selectionBoundFrameID: UUID?
    ) async -> (isCurrent: Bool, showsFirstImage: Bool) {
        let displayedSize = frame.developedImage?.size ?? .zero
        guard !frame.developedIsSettled,
              max(displayedSize.width, displayedSize.height) < snapshot.proxyMaxDimension,
              usesCameraNativeDecode(frame),
              !snapshot.isInputGammaPreview, snapshot.params.inputGamma == .automatic,
              !snapshot.requiresCleanedRaw, snapshot.preloadedRaw == nil,
              snapshot.cleanedRawURL == nil, snapshot.preloadedPreviewRaw == nil,
              snapshot.preloadedFullPreviewRaw == nil,
              let work = takeSelectionProgressivePreview(
                for: frame, url: snapshot.rawScanURL, firstMaxDimension: snapshot.proxyMaxDimension)
                ?? NativeCameraRAW.beginProgressivePreview(
                    snapshot.rawScanURL, firstMaxDimension: snapshot.proxyMaxDimension) else { return (true, false) }
        let sourceRevision = frame.sourceLocationRevision
        let phase = await withTaskCancellationHandler {
            await Self.nextPhase(of: work)
        } onCancel: {
            work.cancel()
        }
        guard developmentRequestIsCurrent(frame, selectionBoundFrameID: selectionBoundFrameID),
              frame.sourceLocationRevision == sourceRevision,
              frame.cleanRawRevision == cleanRawRevision else {
            await work.cancelAndWait()
            return (false, false)
        }
        switch phase {
        case .first(let raster):
            let input = DevelopFramePreviewRaw(image: raster, usesLinearSRGB: true)
            frame.provisionalPreviewInput = ProvisionalPreviewInput(raw: input, cleanRawRevision: cleanRawRevision)
            beginSettledInputPreparation(for: frame) { await Self.settledInput(from: work) }
            let measurementKey = sceneMeasurementCacheKey(for: frame, baseKey: snapshot.baseKey)
            var first = snapshot
            frame.provisionalPreviewInput?.apply(to: &first, measurementKey: measurementKey)
            first.needsThumbnail = false
            if let result = try? await renderDevelopmentSnapshot(first) {
                frame.provisionalPreviewInput?.store(
                    result, baseKey: snapshot.baseKey, measurementKey: measurementKey)
                applyInitialCameraRAWPreview(result, to: frame, snapshot: first, revision: revision,
                    cleanRawRevision: cleanRawRevision, sourceRevision: sourceRevision)
            }
            return (true, true)
        case .ready(let raster):
            applyPreviewRawCache(DevelopFramePreviewRaw(image: raster, usesLinearSRGB: true),
                to: frame, maxDimension: DevelopFrameRenderer.fullMaxDimension)
            markDevelopedResident(frame)
            await work.cancelAndWait()
            return (true, true)
        case nil:
            // 선행 표시를 만들지 못해도 기존 정착 디코드 경로로 복구한다.
            await work.cancelAndWait()
            return (true, false)
        }
    }

    private nonisolated static func nextPhase(
        of work: NativeCameraRAW.ProgressivePreview
    ) async -> NativeCameraRAW.ProgressivePhase? {
        var updates = work.updates.makeAsyncIterator()
        return try? await updates.next()
    }

    /// 첫 화면 다음에 나오는 정착 크기 입력. 취소되면 LibRaw 핸들이 풀릴 때까지 기다린다.
    private nonisolated static func settledInput(
        from work: NativeCameraRAW.ProgressivePreview
    ) async -> DevelopFramePreviewRaw? {
        await withTaskCancellationHandler {
            var input: DevelopFramePreviewRaw?
            while let phase = await nextPhase(of: work) {
                if case .ready(let raster) = phase {
                    input = DevelopFramePreviewRaw(image: raster, usesLinearSRGB: true)
                }
            }
            await work.cancelAndWait()
            return input
        } onCancel: {
            work.cancel()
        }
    }

    func applyInitialCameraRAWPreview(
        _ result: DevelopFrameRenderResult, to frame: ScanFrame, snapshot: DevelopFrameSnapshot,
        revision: Int, cleanRawRevision: Int, sourceRevision: UInt64
    ) {
        guard !Task.isCancelled, ownsFrame(frame), selectedFrameID == frame.id,
              frame.developRevision == revision, frame.cleanRawRevision == cleanRawRevision,
              frame.sourceLocationRevision == sourceRevision, frame.rawScanURL == snapshot.rawScanURL,
              snapshot.softProofRevision == softProofConfigurationRevision else { return }
        frame.developedImage = NSImage(cgImage: result.developed,
            size: NSSize(width: result.developed.width, height: result.developed.height))
        frame.developedPreviewTransform = snapshot.imageTransform
        frame.developedIsSettled = false
        CameraRAWSelectionTrace.presented(frame, settled: false)
        frame.displayedSoftProofRevision = snapshot.softProofRevision
        frame.displayedCleanRawRevision = max(frame.displayedCleanRawRevision, cleanRawRevision)
        frame.noteDevelopedDisplaySize(
            CGSize(width: result.developed.width, height: result.developed.height), authoritative: false)
        frame.clippingOverlayImage = result.clippingOverlay.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        }
        frame.destinationGamutOverlayImage = result.destinationGamutOverlay.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        }
        // 정착 전에 사진을 넘겨도 임시 표시 이미지가 상주 한도를 벗어나 쌓이지 않는다.
        frameCacheManager.markDevelopedResident(frame, selectedFrameID: selectedFrameID,
            frames: frames, evictBuffers: { [weak self] in self?.evictDevelopBuffers($0) })
    }
}
