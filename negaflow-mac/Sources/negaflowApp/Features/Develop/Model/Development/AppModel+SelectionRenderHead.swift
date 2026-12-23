import CoreGraphics
import Foundation
import os

/// 현상 루프보다 먼저 시작한 첫 화면 렌더.
///
/// 선택이 바뀌면 SwiftUI 갱신이 메인 스레드를 잡아 현상 루프의 첫 렌더가 그만큼 늦게 시작한다. 그래서
/// 이웃은 준비할 때 첫 화면까지 그려 두었다가 고르는 순간 바로 올리고, 나머지는 고르는 순간 렌더를
/// 시작한다(디코드할 것이 있으면 선택 디코드에 이어서). 조건이 하나라도 다르면 쓰지 않고 현상 루프가
/// 직접 그린다.
@MainActor
final class SelectionRenderHead {
    struct Output: Sendable {
        let result: DevelopFrameRenderResult
        let duration: TimeInterval
    }

    let frameID: UUID
    private let snapshot: DevelopFrameSnapshot
    private let task: Task<Output, Error>
    private let finished: OSAllocatedUnfairLock<Output?>

    init(
        frameID: UUID, snapshot: DevelopFrameSnapshot,
        after previous: SelectionRenderHead? = nil, priority: TaskPriority = .userInitiated
    ) {
        self.frameID = frameID
        self.snapshot = snapshot
        let previousTask = previous?.task
        let finished = OSAllocatedUnfairLock<Output?>(initialState: nil)
        self.finished = finished
        task = Task.detached(priority: priority) {
            // 빠르게 넘길 때 지나간 사진의 렌더와 겹쳐 돌지 않는다.
            _ = try? await previousTask?.value
            try Task.checkCancellation()
            // iCloud 에서 내려받지 않은 원본은 현상 루프가 받아 온 뒤 디코드한다.
            if snapshot.inputPreviewSession != nil, ExportSourceMaterialization.isEvicted(snapshot.rawScanURL) {
                throw CancellationError()
            }
            let started = Date()
            let result = try DevelopFrameRenderer.render(snapshot)
            let output = Output(result: result, duration: -started.timeIntervalSinceNow)
            finished.withLock { $0 = output }
            return output
        }
    }

    /// 이미 끝난 같은 그림. 아직 그리는 중이거나 조건이 다르면 nil.
    func finishedOutput(for current: DevelopFrameSnapshot) -> Output? {
        snapshot.drawsSamePreview(as: current) ? finished.withLock { $0 } : nil
    }

    func waitUntilFinished() async { _ = try? await task.value }

    func cancel() { task.cancel() }

    /// 같은 그림을 그리는 조건이면 결과를 기다린다. 실패했거나 조건이 다르면 nil.
    func output(for current: DevelopFrameSnapshot) async -> Output? {
        guard snapshot.drawsSamePreview(as: current) else {
            cancel()
            return nil
        }
        return await withTaskCancellationHandler {
            try? await task.value
        } onCancel: { [task] in
            task.cancel()
        }
    }
}

extension DevelopFrameSnapshot {
    /// 두 스냅샷이 같은 첫 화면을 만드는가. 화소와 돌려주는 캐시에 영향을 주는 값을 모두 비교한다.
    func drawsSamePreview(as other: DevelopFrameSnapshot) -> Bool {
        hasSamePreviewRecipe(as: other)
            && preloadedRaw === other.preloadedRaw
            && preloadedPreviewRaw?.image === other.preloadedPreviewRaw?.image
            && preloadedFullPreviewRaw?.image === other.preloadedFullPreviewRaw?.image
            && cleanedRawURL == other.cleanedRawURL
            && inputPreviewSession === other.inputPreviewSession
            && cachedBase == other.cachedBase
            && cachedSceneMeasurements == other.cachedSceneMeasurements
            && needsThumbnail == other.needsThumbnail
            && needsRangeShape == other.needsRangeShape
    }

    /// 입력 캐시와 측정값을 뺀 비교. 그린 결과를 프레임에 올리면 캐시만 채워지므로, 올린 화면이 아직
    /// 유효한지는 이것으로 본다.
    func hasSamePreviewRecipe(as other: DevelopFrameSnapshot) -> Bool {
        guard inputGammaPreviewSource == nil, other.inputGammaPreviewSource == nil,
              !isInputGammaPreview, !other.isInputGammaPreview else { return false }
        return rawScanURL == other.rawScanURL && sourceKind == other.sourceKind
            && cleanedRawFrameID == other.cleanedRawFrameID
            && cleanedRawIdentity == other.cleanedRawIdentity
            && requiresCleanedRaw == other.requiresCleanedRaw
            && filmType == other.filmType && params == other.params && preset == other.preset
            && imageTransform == other.imageTransform
            && baseKey == other.baseKey
            && needsRawPreview == other.needsRawPreview
            && needsNeutralPreview == other.needsNeutralPreview
            && needsMainPreview == other.needsMainPreview
            && needsDebugPreviews == other.needsDebugPreviews
            && needsPixelSamplerBase == other.needsPixelSamplerBase
            && softProof == other.softProof && softProofRevision == other.softProofRevision
            && destinationGamutWarningEnabled == other.destinationGamutWarningEnabled
            && clippingOverlayEnabled == other.clippingOverlayEnabled
            && proxyMaxDimension == other.proxyMaxDimension
    }
}

/// 고른 순간 화면에 올린 첫 화면. 현상 루프는 조건이 그대로면 첫 패스를 건너뛴다.
struct PresentedFirstImage {
    let frameID: UUID
    let cleanRawRevision: Int
    let snapshot: DevelopFrameSnapshot
}

extension AppModel {
    /// 이웃의 입력이 준비된 뒤 첫 화면까지 그려 둔다.
    func prepareNeighborFirstImage(_ next: ScanFrame) async {
        guard ownsFrame(next), neighborCameraRAWPrefetchFrameID == next.id, activeWorkspaceModule == .develop,
              frameCacheManager.pressureLevel == .normal,
              next.developedImage == nil || !next.developedIsSettled,
              next.initialThumbnailSeedTask == nil, next.params.filmType == next.filmType,
              !next.defectEditsLoadDeferred, !next.defectEditsNeedRestore,
              !next.requiresCleanedRawForActiveDefects || next.identityMatchedCleanedRawImage != nil else { return }
        let snapshot = interactiveSnapshot(for: next, baseKey: filmBaseCacheKey(for: next))
        guard snapshot.drawsSamePreview(as: snapshot) else { return }
        let head = SelectionRenderHead(frameID: next.id, snapshot: snapshot, priority: .utility)
        neighborRenderHead = head
        await head.waitUntilFinished()
    }

    /// 고른 사진의 첫 화면이 이미 그려져 있으면 이번 화면 갱신에 바로 넣는다.
    func presentPreparedFirstImage() {
        presentedFirstImage = nil
        guard let head = neighborRenderHead, let frame = selectedFrame, head.frameID == frame.id,
              activeWorkspaceModule == .develop, selectedFrameNeedsDevelopment(frame),
              !developController.isDevelopingFrame(frame) else { return }
        let snapshot = interactiveSnapshot(for: frame, baseKey: filmBaseCacheKey(for: frame))
        guard let output = head.finishedOutput(for: snapshot) else { return }
        neighborRenderHead = nil
        presentInteractivePreview(output.result, for: frame, snapshot: snapshot,
                                  cleanRawRevision: frame.cleanRawRevision, usesProvisionalInput: false)
        presentedFirstImage = PresentedFirstImage(
            frameID: frame.id, cleanRawRevision: frame.cleanRawRevision, snapshot: snapshot)
    }

    /// 고른 순간 올린 화면이 지금 조건에서도 맞는가. 한 번만 확인한다.
    func takePresentedFirstImage(for frame: ScanFrame, matching current: DevelopFrameSnapshot) -> Bool {
        guard let presented = presentedFirstImage, presented.frameID == frame.id else { return false }
        presentedFirstImage = nil
        return presented.cleanRawRevision == frame.cleanRawRevision && frame.developedImage != nil
            && presented.snapshot.hasSamePreviewRecipe(as: current)
    }

    /// 고른 사진의 첫 화면 렌더를 지금 시작한다. 입력이 메모리에 없으면 방금 시작한 선택 디코드를 함께
    /// 쓴다. 조건은 현상 루프의 첫 패스와 같다.
    func startSelectionRenderHead() {
        let previous = selectionRenderHead
        previous?.cancel()
        selectionRenderHead = nil
        if let prepared = neighborRenderHead {
            neighborRenderHead = nil
            // 고른 바로 그 사진을 그리는 중이면 이어서 기다려 쓴다.
            if prepared.frameID == selectedFrameID, activeWorkspaceModule == .develop {
                selectionRenderHead = prepared
                return
            }
            prepared.cancel()
        }
        guard activeWorkspaceModule == .develop, let frame = selectedFrame, presentedFirstImage == nil,
              frame.isSourceAvailable, librarySourceAvailability(for: frame) != .offline,
              frame.initialThumbnailSeedTask == nil, selectedFrameNeedsDevelopment(frame),
              !frame.defectEditsLoadDeferred, !frame.defectEditsNeedRestore,
              frame.params.filmType == frame.filmType,
              !developController.isDevelopingFrame(frame) else { return }
        var snapshot = interactiveSnapshot(for: frame, baseKey: filmBaseCacheKey(for: frame))
        if snapshot.preloadedPreviewRaw == nil, snapshot.preloadedFullPreviewRaw == nil, snapshot.preloadedRaw == nil {
            guard let key = selectionPreviewSessionKey(for: frame),
                  let session = takeSelectionPreviewSession(for: frame, key: key) else { return }
            snapshot.inputPreviewSession = session
        }
        guard snapshot.drawsSamePreview(as: snapshot) else { return }
        selectionRenderHead = SelectionRenderHead(frameID: frame.id, snapshot: snapshot, after: previous)
    }

    /// 첫 화면 렌더의 결과를 한 번만 이어받는다.
    func takeSelectionRenderHead(for frame: ScanFrame) -> SelectionRenderHead? {
        guard let head = selectionRenderHead else { return nil }
        guard head.frameID == frame.id else {
            if frame.id == selectedFrameID {
                head.cancel()
                selectionRenderHead = nil
            }
            return nil
        }
        selectionRenderHead = nil
        return head
    }

    func filmBaseCacheKey(for frame: ScanFrame) -> FilmBaseCacheKey {
        FilmBaseCacheKey(
            filmType: frame.filmType,
            mode: frame.params.baseEstimationMode,
            manualBaseRGB: frame.params.manualBaseRGB,
            filmStockDminID: frame.params.filmStockDminID,
            lightSourceProfileID: frame.params.lightSourceProfileID,
            imageTransform: frame.imageTransform
        )
    }

    /// 표시 크기 프록시로 그리는 첫 패스의 스냅샷.
    func interactiveSnapshot(for frame: ScanFrame, baseKey: FilmBaseCacheKey) -> DevelopFrameSnapshot {
        makeSnapshot(
            for: frame, baseKey: baseKey,
            needsRawPreview: false, needsNeutralPreview: false, needsDebugPreviews: false,
            needsThumbnail: frame.thumbnailImage == nil,
            proxyMaxDimension: DevelopFrameRenderer.interactiveProxyDimension(
                displayTargetPixels: canvasDisplayTargetPixels)
        )
    }
}
