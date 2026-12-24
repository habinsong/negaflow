import Chromabase
import Foundation

/// 고르기 전에 제거본을 준비한다. 결함 기록이 있는 사진은 기록 읽기 → 원본 디코드 → 제거가 끝나야
/// 첫 화면이 나오므로, 넘기던 방향의 다음 사진은 미리 만들고 바로 고른 사진은 앞 두 단계를 겹친다.
extension AppModel {
    func neighborNeedsCleanedRaw(_ frame: ScanFrame) -> Bool {
        guard frame.identityMatchedCleanedRawImage == nil,
              frame.identityMatchedCleanedRawDiskURL == nil else { return false }
        return frame.defectEditsLoadDeferred || frame.requiresCleanedRawForActiveDefects
    }

    /// 다음 사진의 제거본만 만들어 상주시킨다(현상은 고를 때 한다). 썸네일이 아직 없으면 시작 때 썸네일
    /// 복구가 도는 중이라 건드리지 않는다 — 제거본 세대가 바뀌면 복구 결과가 버려진다.
    func prepareNeighborCleanedRaw(_ next: ScanFrame, after previous: Task<Void, Never>?) {
        guard frameCacheManager.maxResidentCleanedRaw >= 2, next.thumbnailImage != nil,
              next.cleanRawTask == nil else { return }
        neighborCameraRAWPrefetchFrameID = next.id
        let sourceURL = next.rawScanURL
        neighborCameraRAWPrefetchTask = Task { [weak self, weak next] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let isEvicted = await Task.detached(priority: .utility) {
                ExportSourceMaterialization.isEvicted(sourceURL)
            }.value
            guard let self, let next, !isEvicted, !Task.isCancelled,
                  await self.loadDeferredDefectEdits(next),
                  !Task.isCancelled, self.ownsFrame(next), next.rawScanURL == sourceURL,
                  self.frameCacheManager.pressureLevel == .normal,
                  next.requiresCleanedRawForActiveDefects, self.neighborNeedsCleanedRaw(next),
                  next.boundDefectRecipeIdentity?.sourceIdentity != nil, next.cleanRawTask == nil else { return }
            self.rebuildCleanedRaw(next, quiet: true, preparesOnly: true)
            await next.cleanRawTask?.value
            guard !Task.isCancelled else { return }
            await self.prepareNeighborFirstImage(next)
        }
    }

    /// 준비가 끝났다. 그 사이 현상 요청이 왔으면 false — 평소처럼 현상까지 이어간다.
    func finishPreparedCleanedRaw(_ frame: ScanFrame, revision: Int) -> Bool {
        guard ownsFrame(frame), frame.cleanRawRevision == revision, frame.cleanRawBuildPreparesOnly else {
            return false
        }
        frame.cleanRawBuildPreparesOnly = false
        frame.cleanRawTask = nil
        // 상주 목록은 오래된 순서로 비운다. 지금 보는 사진이 먼저 밀려나지 않게 다시 등록한다.
        if let selected = selectedFrameID.flatMap({ libraryFramesByIDCache[$0] }), selected !== frame,
           selected.cleanedRawImage != nil {
            cleanedRawResidentInsert(selected)
        }
        cleanedRawResidentInsert(frame)
        return true
    }

    /// 다른 사진으로 넘어갔다. 준비 중이던 제거본만 멈춘다.
    func cancelPreparedCleanedRawBuild(_ frame: ScanFrame) {
        guard frame.cleanRawBuildPreparesOnly else { return }
        frame.cleanRawBuildPreparesOnly = false
        frame.cleanRawRevision += 1
        frame.cleanRawTask?.cancel()
        frame.cleanRawTask = nil
    }

    /// 결함 기록을 읽는 동안 원본을 함께 풀고, 둘이 모이면 패치까지 계산한다. 메인 스레드는 이때 선택
    /// 화면을 갱신하느라 약 0.1초 바쁘므로 여기서 이어 간다. 제거본이 이미 있으면 시작하지 않는다.
    func startEarlyDefectOriginalDecode(_ frame: ScanFrame) -> Task<DefectOriginalDecode?, Never>? {
        guard activeWorkspaceModule != .library, frame.isSourceAvailable,
              librarySourceAvailability(for: frame) != .offline,
              frame.cleanRawTask == nil, neighborCameraRAWPrefetchFrameID != frame.id,
              frame.identityMatchedCleanedRawImage == nil,
              frame.identityMatchedCleanedRawDiskURL == nil,
              let bound = frame.boundDefectRecipeIdentity?.sourceIdentity else { return nil }
        let source = DefectOriginalSource(frame)
        let recipe = frame.defectEditsReading
        return Task.detached(priority: .userInitiated) {
            guard !ExportSourceMaterialization.isEvicted(source.url),
                  let identity = try? AppModel.defectSourceIdentity(for: source.url, bound: bound),
                  identity == bound, !Task.isCancelled,
                  let image = source.decode() else { return nil }
            var decoded = DefectOriginalDecode(source: source, identity: identity, image: image)
            if let recipe = await recipe?.value, !Task.isCancelled { decoded.preparePatches(for: recipe) }
            return decoded
        }
    }
}
