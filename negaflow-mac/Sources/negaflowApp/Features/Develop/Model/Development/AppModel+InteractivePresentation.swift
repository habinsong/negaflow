import AppKit
import Chromabase
import CoreGraphics

extension AppModel {
    /// 표시 크기로 그린 첫 패스의 결과를 화면과 프레임 캐시에 올린다. 정착 결과는 아니다.
    func presentInteractivePreview(
        _ fast: DevelopFrameRenderResult,
        for frame: ScanFrame,
        snapshot: DevelopFrameSnapshot,
        cleanRawRevision: Int,
        usesProvisionalInput: Bool
    ) {
        if usesProvisionalInput {
            frame.provisionalPreviewInput?.store(
                fast, baseKey: snapshot.baseKey,
                measurementKey: sceneMeasurementCacheKey(for: frame, baseKey: snapshot.baseKey))
        } else if !snapshot.isInputGammaPreview {
            applyBaseCache(fast, to: frame, baseKey: snapshot.baseKey)
            applySceneMeasurementCache(
                fast, to: frame, baseKey: snapshot.baseKey,
                proxyMaxDimension: snapshot.proxyMaxDimension,
                renderedParams: snapshot.params
            )
            applyPreviewRawCache(fast, to: frame, maxDimension: snapshot.proxyMaxDimension)
        } else if let key = snapshot.inputGammaMeasurementKey,
                  frame.inputGammaPreviewOverride != nil {
            frame.inputGammaPreviewMeasurements.store(
                .init(base: fast.base, measurements: fast.sceneMeasurements), for: key)
        }
        frame.noteDevelopedDisplaySize(
            CGSize(width: fast.developed.width, height: fast.developed.height),
            authoritative: snapshot.proxyMaxDimension >= DevelopFrameRenderer.fullMaxDimension - 0.5
        )
        frame.developedImage = NSImage(
            cgImage: fast.developed,
            size: NSSize(width: fast.developed.width, height: fast.developed.height)
        )
        if snapshot.isInputGammaPreview {
            InputGammaPreviewTrace.emit("present", frameID: frame.id,
                session: snapshot.inputGammaPreviewSessionRevision, value: snapshot.params.inputGamma.value)
        }
        frame.setIfChanged(\.clippingOverlayImage, fast.clippingOverlay.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        })
        frame.setIfChanged(\.destinationGamutOverlayImage, fast.destinationGamutOverlay.map {
            NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
        })
        frame.developedPreviewTransform = snapshot.imageTransform
        frame.displayedSoftProofRevision = snapshot.softProofRevision
        // 프록시 결과다 — 정착 패스가 끝나기 전에 취소되면 저화질로 남는다는 표시.
        frame.developedIsSettled = false
        CameraRAWSelectionTrace.presented(frame, settled: false)
        if let thumbnailBase = fast.thumbnailBase {
            frame.cachedThumbnailBase = thumbnailBase
        }
        if let thumb = fast.thumbnail {
            frame.thumbnailImage = NSImage(
                cgImage: thumb,
                size: NSSize(width: thumb.width, height: thumb.height)
            )
            frame.thumbnailTransform = snapshot.imageTransform
            frame.thumbnailRecipeID = frame.params == snapshot.params
                ? frame.currentThumbnailRecipeID() : nil
        }
        frame.setIfChanged(\.hasDevelopedOnce, true)
        frame.displayedCleanRawRevision = max(
            frame.displayedCleanRawRevision, cleanRawRevision
        )
    }
}
