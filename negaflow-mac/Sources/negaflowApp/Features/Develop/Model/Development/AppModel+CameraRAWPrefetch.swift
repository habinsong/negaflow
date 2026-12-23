import Chromabase
import Foundation

extension AppModel {
    func usesCameraNativeDecode(_ frame: ScanFrame) -> Bool {
        ImageLoader.kind(of: frame.rawScanURL) == .rawDng
            && ImageLoader.RAWRendering.forDigitalSource(frame.params.isDigitalSource, filmType: frame.filmType)
                == .cameraNativeNegative
    }

    func noteSelectionStep(from previousID: UUID?) {
        let ids = interactionFrameIDs
        guard let previousID, let selectedFrameID,
              let from = ids.firstIndex(of: previousID),
              let to = ids.firstIndex(of: selectedFrameID), from != to else { return }
        selectionStep = to > from ? 1 : -1
    }

    /// 넘기던 방향의 다음 사진. 끝에 닿았으면 되돌아갈 쪽을 준비한다.
    func neighborToPrepare(for frame: ScanFrame) -> ScanFrame? {
        let ids = interactionFrameIDs
        guard let index = ids.firstIndex(of: frame.id) else { return nil }
        let target = ids.indices.contains(index + selectionStep) ? index + selectionStep : index - selectionStep
        return ids.indices.contains(target) ? libraryFramesByIDCache[ids[target]] : nil
    }

    func cameraRAWPrefetchCandidate(after frame: ScanFrame) -> ScanFrame? {
        guard ownsFrame(frame), selectedFrameID == frame.id,
              usesCameraNativeDecode(frame), frameCacheManager.pressureLevel == .normal,
              let next = neighborToPrepare(for: frame),
              usesCameraNativeDecode(next), next.isSourceAvailable,
              next.cachedSettledPreviewRaw == nil,
              !next.requiresCleanedRawForActiveDefects else { return nil }
        return next
    }

    func cancelNeighborCameraRAWPrefetch(keeping frameID: UUID? = nil) {
        // 미리 읽던 바로 그 사진을 선택했다면 디코드를 끝내고 선택 렌더와 공유한다.
        if let frameID, frameID == neighborCameraRAWPrefetchFrameID { return }
        neighborCameraRAWPrefetchTask?.cancel()
        neighborCameraRAWPrefetchFrameID.flatMap { libraryFramesByIDCache[$0] }.map(cancelPreparedCleanedRawBuild)
        neighborCameraRAWPrefetchFrameID = nil
        neighborRenderHead?.cancel()
        neighborRenderHead = nil
    }

    func prefetchNeighborCameraRAW(around frame: ScanFrame) {
        // 값을 조절할 때마다 불린다. 이미 준비했거나 준비 중인 이웃은 그대로 둔다.
        if let prepared = neighborCameraRAWPrefetchFrameID, prepared == neighborToPrepare(for: frame)?.id { return }
        let previous = neighborCameraRAWPrefetchTask
        cancelNeighborCameraRAWPrefetch()
        guard let next = cameraRAWPrefetchCandidate(after: frame) else {
            prefetchNeighborPreviewInput(around: frame, after: previous)
            return
        }
        let url = next.rawScanURL
        neighborCameraRAWPrefetchFrameID = next.id
        neighborCameraRAWPrefetchTask = Task { [weak self, weak next] in
            // 취소된 LibRaw 호출이 마무리되기 전에 새 추측 디코드를 겹쳐 쌓지 않는다.
            await previous?.value
            guard !Task.isCancelled else { return }
            await Self.prefetchPreviewMaster(url)
            guard let self, let next, !Task.isCancelled else { return }
            await self.prepareNeighborFirstImage(next)
        }
    }

    /// 호출한 작업이 취소되면 LibRaw 디코드도 멈춘다.
    private nonisolated static func prefetchPreviewMaster(_ url: URL) async {
        let decode = Task.detached(priority: .utility) {
            await NativeCameraRAW.prefetchPreviewMasterUntilCancelled(url)
        }
        await withTaskCancellationHandler { await decode.value } onCancel: { decode.cancel() }
    }

    /// TIFF·JPEG 와 Apple RAW 디코드(포지티브·디지털)를 쓰는 다음 사진의 정착 입력을 미리 굳힌다. 넘기는 순간
    /// 원본 디코드 없이 메모리에서 바로 현상한다. 결과는 그 프레임의 정착 입력 캐시에 들어가고 현상 상주
    /// FIFO 에 등록되므로 자동/수동 상주 한도와 메모리 압박 처리를 그대로 따른다.
    private func prefetchNeighborPreviewInput(around frame: ScanFrame, after previous: Task<Void, Never>?) {
        guard ownsFrame(frame), selectedFrameID == frame.id, activeWorkspaceModule == .develop,
              frameCacheManager.pressureLevel == .normal, frameCacheManager.maxResidentDeveloped >= 2,
              let next = neighborToPrepare(for: frame),
              !usesCameraNativeDecode(next), next.isSourceAvailable,
              librarySourceAvailability(for: next) != .offline,
              next.inputGammaPreviewOverride == nil, next.inputGammaPreviewSource == nil else { return }
        if neighborNeedsCleanedRaw(next) {
            prepareNeighborCleanedRaw(next, after: previous)
            return
        }
        guard !next.defectEditsLoadDeferred, !next.requiresCleanedRawForActiveDefects,
              next.identityMatchedCleanedRawImage == nil,
              let key = selectionPreviewSessionKey(for: next) else { return }
        guard cachedSettledPreviewRaw(for: next) == nil else {
            prepareNeighborFirstImageOnly(next, after: previous)
            return
        }
        let baseKey = FilmBaseCacheKey(
            filmType: next.filmType,
            mode: next.params.baseEstimationMode,
            manualBaseRGB: next.params.manualBaseRGB,
            filmStockDminID: next.params.filmStockDminID,
            lightSourceProfileID: next.params.lightSourceProfileID,
            imageTransform: next.imageTransform
        )
        var snapshot = makeSnapshot(
            for: next, baseKey: baseKey,
            needsRawPreview: false, needsNeutralPreview: false, needsDebugPreviews: false,
            needsThumbnail: false, proxyMaxDimension: DevelopFrameRenderer.fullMaxDimension
        )
        snapshot.inputPreviewSession = ImagePreviewSession(
            url: key.url, inputGamma: key.inputGamma, rawRendering: key.rendering,
            applyOrientation: key.applyOrientation, interpretInputGamma: key.interpretInputGamma)
        let prepared = snapshot
        let cleanRawRevision = next.cleanRawRevision
        let params = next.params
        let sourceURL = next.rawScanURL
        neighborCameraRAWPrefetchFrameID = next.id
        neighborCameraRAWPrefetchTask = Task { [weak self, weak next] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let input = await Task.detached(priority: .utility) { () -> DevelopFramePreviewRaw? in
                guard !Task.isCancelled, !ExportSourceMaterialization.isEvicted(sourceURL) else { return nil }
                return try? DevelopFrameRenderer.settledPreviewInput(prepared)
            }.value
            guard let self, let next, let input, !Task.isCancelled, self.ownsFrame(next),
                  self.frameCacheManager.pressureLevel == .normal,
                  next.cleanRawRevision == cleanRawRevision, next.params == params,
                  next.rawScanURL == sourceURL,
                  self.cachedSettledPreviewRaw(for: next) == nil else { return }
            self.applyPreviewRawCache(input, to: next, maxDimension: DevelopFrameRenderer.fullMaxDimension)
            self.markDevelopedResident(next)
            await self.prepareNeighborFirstImage(next)
        }
    }

    /// 입력은 이미 있고 첫 화면만 없는 이웃.
    private func prepareNeighborFirstImageOnly(_ next: ScanFrame, after previous: Task<Void, Never>?) {
        guard next.developedImage == nil || !next.developedIsSettled else { return }
        neighborCameraRAWPrefetchFrameID = next.id
        neighborCameraRAWPrefetchTask = Task { [weak self, weak next] in
            await previous?.value
            guard let self, let next, !Task.isCancelled else { return }
            await self.prepareNeighborFirstImage(next)
        }
    }
}
