import Chromabase
import Foundation

extension AppModel {
    /// 설정(자동/수동)의 상주 한도를 캐시 매니저에 연결한다. 시작 시 한 번 적용하고, 이후 설정이
    /// 바뀔 때마다 다시 적용한다 — 낮추면 초과분이 즉시 축출된다.
    func bindFrameCacheResidencySettings() {
        applyFrameCacheLimits(frameCacheResidencyStore.effectiveLimits)
        frameCacheResidencyStore.onLimitsChange = { [weak self] limits in
            self?.applyFrameCacheLimits(limits)
        }
    }

    func applyFrameCacheLimits(_ limits: FrameCacheLimits) {
        frameCacheManager.updateNormalLimits(
            limits,
            selectedFrameID: selectedFrameID,
            frames: frames,
            evictCleanedRaw: { [weak self] frame in
                self?.evictCleanedRawBuffers(frame)
            },
            evictDeveloped: { [weak self] frame in
                self?.evictDevelopBuffers(frame)
            }
        )
        NativeCameraRAW.setPreviewCacheResidencyLimit(
            frameCacheManager.pressureLevel == .normal ? frameCacheManager.maxResidentDeveloped : 1)
    }

    func applyFrameCachePressure(_ pressure: FrameCachePressureLevel) {
        // 카메라 RAW 프리뷰 마스터도 같은 압박 신호를 따른다.
        if pressure != .normal {
            cancelNeighborCameraRAWPrefetch()
            NativeCameraRAW.purgePreviewCache()
            ChromabaseEngine.releaseRenderCaches()
        }
        frameCacheManager.applyPressure(
            pressure,
            selectedFrameID: selectedFrameID,
            frames: frames,
            evictCleanedRaw: { [weak self] frame in
                self?.evictCleanedRawBuffers(frame)
            },
            evictDeveloped: { [weak self] frame in
                self?.evictDevelopBuffers(frame)
            }
        )
        // 경고 중에는 진행 중 디코드가 끝나도 별도 마스터를 다시 쌓지 않는다.
        NativeCameraRAW.setPreviewCacheResidencyLimit(
            pressure == .normal ? frameCacheManager.maxResidentDeveloped : 1)
    }

    /// 지금 보는 사진과 넘기던 방향의 다음 사진. 바이트 한도 때문에 내려놓지 않는다.
    var frameCacheProtectedIDs: Set<UUID> {
        Set([selectedFrameID, neighborCameraRAWPrefetchFrameID].compactMap { $0 })
    }

    /// 두 캐시의 실제 크기를 설정한 메모리 캐시 한도 안으로 맞춘다.
    func trimFrameCachesToByteLimits() {
        releaseIdleDefectRecipes()
        let frames = libraryFramesByIDCache
        let cleanedRawBytes = { (id: UUID) in frames[id].map(FrameResidentBytes.cleanedRaw) ?? 0 }
        let developedBytes = { (id: UUID) in frames[id].map(FrameResidentBytes.developed) ?? 0 }
        let noteCacheBytes = { [self] in
            processMemoryOverhead.noteCacheBytes(
                residentCleanedRawIDs.reduce(0) { $0 + cleanedRawBytes($1) }
                    + residentDevelopedIDs.reduce(0) { $0 + developedBytes($1) })
        }
        noteCacheBytes()
        processMemoryOverhead.sampleWhileWorking()
        let limits = FrameCacheBudget.byteLimits(
            frameCacheResidencyStore.effectiveLimits,
            isAutomatic: frameCacheResidencyStore.mode == .automatic,
            overheadBytes: max(
                processMemoryOverhead.bytes,
                FrameCacheBudget.expectedOverheadBytes(decodesCameraRAW: frameCacheProtectedIDs.contains {
                    frames[$0].map { ImageLoader.kind(of: $0.rawScanURL) == .rawDng } ?? false
                })),
            physicalMemoryBytes: frameCacheResidencyStore.physicalMemoryBytes
        )
        frameCacheManager.trimCleanedRaw(
            toBytes: limits.cleanedRaw,
            protecting: frameCacheProtectedIDs,
            bytes: cleanedRawBytes,
            slim: { [weak self] id in frames[id].map { self?.releaseDefectWorkingMemory($0) } },
            evict: { [weak self] id in frames[id].map { self?.evictCleanedRawBuffers($0) } }
        )
        frameCacheManager.trimDeveloped(
            toBytes: limits.developed,
            protecting: frameCacheProtectedIDs,
            bytes: developedBytes,
            evict: { [weak self] id in frames[id].map { self?.evictDevelopBuffers($0) } }
        )
        noteCacheBytes()
    }

    /// 보고 있지 않은 사진의 증분 합성 캔버스를 내려놓는다. 캔버스와 그 원본 사본은 제거본의 두 배
    /// 크기인데 쓰는 때는 그 사진을 다시 편집할 때뿐이고, 그때 제거본에서 바로 다시 만든다.
    func releaseIdleDefectCanvases() {
        let protected = frameCacheProtectedIDs
        for id in residentCleanedRawIDs where !protected.contains(id) {
            guard let frame = libraryFramesByIDCache[id], frame.cleanRawTask == nil else { continue }
            frame.cleanedRawCanvas = nil
        }
    }

    /// 제거본은 두고, 원본과 기록에서 다시 만들 수 있는 것만 내려놓는다.
    private func releaseDefectWorkingMemory(_ frame: ScanFrame) {
        guard frame.cleanRawTask == nil else { return }
        frame.cleanedRawCanvas = nil
        frame.cleanedRawPreviousImage = nil
        frame.cleanedRawPreviousEditCount = -1
        frame.cleanedRawPreviousIdentity = nil
        frame.defectSessionRaw = nil
        frame.defectSessionRawRevision = -1
        frame.stripDefectPatchCaches()
        unloadCommittedDefectEditsIfIdle(frame)
    }

    func evictCleanedRawBuffers(_ frame: ScanFrame) {
        // 디스크 백킹은 지금처럼 메모리에서 내려놓을 때만 만든다.
        persistCleanedRawBeforeEviction(frame)
        frame.cleanedRawImage = nil
        frame.cleanedRawCanvas = nil
        frame.cleanedRawMemoryIdentity = nil
        frame.cleanedRawAppliedStamps = []
        frame.cleanedRawPreviousImage = nil
        frame.cleanedRawPreviousEditCount = -1
        frame.cleanedRawPreviousIdentity = nil
        frame.defectSessionRaw = nil
        frame.defectSessionRawRevision = -1
        frame.stripDefectPatchCaches()
        // 진행 중인 persist 는 취소하지 않는다 — 그 결과(디스크 백킹)가 곧 축출의 안전망이다.
        // 결함 항목도 같은 한도를 따른다 — 확정된 기록은 내려놓고 다음에 쓸 때 다시 읽는다.
        unloadCommittedDefectEditsIfIdle(frame)
    }
}
