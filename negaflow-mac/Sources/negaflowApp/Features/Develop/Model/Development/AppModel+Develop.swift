import SwiftUI
import ScannerKit
import Chromabase
import CoreImage
import AppKit

extension AppModel {
    /// 같은 UUID가 아니라 현재 FrameStore가 실제로 소유한 객체인지 확인한다.
    func ownsFrame(_ frame: ScanFrame) -> Bool {
        if let indexedFrame = libraryFramesByIDCache[frame.id] {
            return indexedFrame === frame
        }
        return frames.contains(where: { $0 === frame })
    }

    // MARK: 슬라이더 라이브 현상 요청(레이트 throttle)
    //
    // 리딩+트레일링 throttle: 즉시(리딩) 한 번 띄우고, 간격 내 추가 변경은 트레일링으로 모은다.
    // 간격은 이 기기에서 잰 값에서 나온다(DevelopController.throttleInterval). 요청이 겹쳐도
    // 현상은 한 번에 하나만 돈다 — 진행 중이면 리비전만 올라가고 그 루프가 최신 값으로 다시
    // 그린다. 마지막(정착) 호출이 풀해상도 패스까지 마무리한다.
    func requestDevelop(_ frame: ScanFrame) {
        cancelNeighborCameraRAWPrefetch()
        // 인스펙터의 모든 조정이 여기로 모인다 — 되돌리기 기록도 여기 한 곳에서 남긴다.
        recordFrameEditIfChanged(frame)
        developController.noteEdit()
        developController.requestDevelop(frame) { [weak self] frame in
            await self?.developFrame(frame)
        }
    }

    func refreshSoftProofPreviewIfNeeded() {
        // 인화 패키지 시트는 썸네일 크기 셀에 여러 장을 늘어놓는 화면이다. 프루프 설정이 바뀔
        // 때마다 선택 전체를 풀해상도로 다시 현상하면 장수만큼 화면이 멈춘다 — 활성 사진만
        // 최신 프루프로 맞추고, 나머지 셀은 이미 만들어 둔 썸네일을 그대로 쓴다.
        var candidates = usesPrintPackageLayout
            ? [actionableFrame].compactMap { $0 }.filter(\.hasDevelopedOnce)
            : actionableSelectedFrames.filter(\.hasDevelopedOnce)
        if candidates.isEmpty, let frame = actionableFrame, frame.hasDevelopedOnce {
            candidates = [frame]
        }
        // 프루프 설정은 이산 변경이며 선택 전체가 같은 프로파일 세대를 보여야 한다. 프레임별
        // 독립 Task를 동시에 띄우면 큰 원본에서 메모리 피크가 겹치고 일부 작업이 탈락할 수 있으므로,
        // 최신 세대의 한 Task를 보관하고 선택 순서대로 렌더한다.
        softProofRefreshTask?.cancel()
        let revision = softProofConfigurationRevision
        softProofRefreshTask = Task { [weak self] in
            guard let self else { return }
            for frame in candidates {
                guard !Task.isCancelled,
                      revision == self.softProofConfigurationRevision else { return }
                guard self.ownsFrame(frame) else { continue }
                await self.developFrame(frame, preserveThumbnail: true)
            }
        }
    }

    func refreshClippingOverlayPreviewIfNeeded() {
        guard let frame = actionableFrame, frame.hasDevelopedOnce else { return }
        requestDevelop(frame)
    }

    // MARK: develop (엔진 호출 — 색감 로직은 그대로)
    // preserveThumbnail=true: 이미 표시 중인 썸네일을 현상 결과로 덮지 않는다. 메모리 복원용
    // 재현상과 포지티브 원본의 최초 현상에 쓰며, 네거티브 최초 현상은 정착 썸네일로 갱신한다.
    func developFrame(
        _ frame: ScanFrame,
        preserveThumbnail: Bool = false,
        skipInteractivePreview: Bool = false,
        selectionBoundFrameID: UUID? = nil
    ) async {
        guard developmentRequestIsCurrent(frame, selectionBoundFrameID: selectionBoundFrameID) else { return }
        frame.developRequestCount += 1
        defer { frame.developRequestCount -= 1 }
        LaunchTrace.markOnce("first developFrame begin")
        // 원본을 읽기 전에 iCloud 사본을 먼저 확보한다. 현상 슬롯을 잡은 뒤 커널 대기에 걸리면
        // 뒤따르는 현상이 전부 멈춘다.
        guard await materializeDevelopSourceIfNeeded(frame) else { return }
        guard developmentRequestIsCurrent(frame, selectionBoundFrameID: selectionBoundFrameID) else { return }
        guard await developSourceIsReachable(frame) else { return }
        if frame.defectEditsLoadDeferred {
            await loadDeferredDefectEdits(frame)
            guard developmentRequestIsCurrent(frame, selectionBoundFrameID: selectionBoundFrameID) else { return }
        }
        guard !frame.defectEditsNeedRestore else {
            AppDiagnostics.start(.developFrame, category: .develop)
                .fail(code: "defect_restore_pending")
            reportError(text(AppLocalizedPhrase.removingDefectsFailedStatus))
            return
        }
        if frame.inputGammaPreviewOverride == nil, frame.requiresCleanedRawForActiveDefects,
           frame.identityMatchedCleanedRawImage == nil,
           frame.identityMatchedCleanedRawDiskURL == nil {
            if frame.cleanRawTask == nil { rebuildCleanedRaw(frame) }
            frame.cleanRawBuildPreparesOnly = false
            return
        }
        if frame.inputGammaPreviewOverride == nil {
            guard await prepareCleanedRawForConsumption(frame) else { return }
        }
        guard developmentRequestIsCurrent(frame, selectionBoundFrameID: selectionBoundFrameID) else { return }
        // filmType 동기화는 실제로 다를 때만(슬라이더 핫패스에서 불필요한 @Published 발행 방지).
        if frame.params.filmType != frame.filmType {
            frame.updateParams { $0.filmType = frame.filmType }
        }
        frame.developRevision += 1
        // 이미 진행 중이면 리비전만 올리고 종료 — 진행 중 루프가 최신 값으로 재렌더한다(코얼레싱).
        guard developController.beginFrame(frame) else {
            supersedeSettledDevelop(frame)
            return
        }
        guard await developController.acquireDevelopSlot() else {
            developController.endFrame(frame)
            return
        }
        await renderLatestDevelopment(
            for: frame,
            preserveThumbnail: preserveThumbnail,
            skipInteractivePreview: skipInteractivePreview,
            selectionBoundFrameID: selectionBoundFrameID
        )
    }

    /// 현상을 뒤에서 시작한다. 부른 순간부터 그리는 중으로 센다.
    func scheduleDevelopment(of frame: ScanFrame, afterFastPreview: Bool = false) {
        frame.developRequestCount += 1
        Task {
            defer { frame.developRequestCount -= 1 }
            await afterFastPreview ? developFrameAfterFastPreview(frame) : developFrame(frame)
        }
    }

    func developmentRequestIsCurrent(
        _ frame: ScanFrame,
        selectionBoundFrameID: UUID?
    ) -> Bool {
        guard !Task.isCancelled, ownsFrame(frame) else { return false }
        guard let selectionBoundFrameID else { return true }
        return frame.id == selectionBoundFrameID && selectedFrameID == selectionBoundFrameID
    }

    func developFrameAfterFastPreview(_ frame: ScanFrame) async {
        frame.developRequestCount += 1
        defer { frame.developRequestCount -= 1 }
        // 원본 프리뷰 시드(백그라운드 디코드)를 먼저 기다린다. 네거티브는 이 단계에서
        // thumbnailImage 를 비워 두므로 seedFastPreview 가 포지티브 썸네일을 최초로 발행한다.
        if let seed = frame.initialThumbnailSeedTask, developSharesThumbnailSeedDecode(frame) {
            await seed.value
        }
        await seedFastPreview(frame)
        // 네거티브는 빠른 포지티브 썸네일을 정착 패스의 고품질 결과로 교체한다.
        // 이미 fast preview를 발행했으므로 같은 화면용 패스를 한 번 더 만들지 않는다.
        await developFrame(
            frame,
            preserveThumbnail: !frame.filmType.requiresInversion,
            skipInteractivePreview: true
        )
    }

    /// 썸네일 크기의 가벼운 현상 프리뷰 한 장만 만든다(정착 패스 없음). 인화 시트처럼 작은
    /// 셀에 여러 장을 늘어놓을 때, 장마다 풀해상도 현상을 돌리지 않기 위한 경로다.
    func seedFastPreview(_ frame: ScanFrame) async {
        await renderLightThumbnail(frame, keepsPreviewRaw: true) { $0.thumbnailImage == nil }
    }

    /// 재시작 때 디스크에 없거나 레시피가 낡은 현상 썸네일 한 장만 다시 만든다. 화면에 없는 사진마다
    /// 정착 현상과 결함 재구축을 돌리면 결함 기록이 있는 사진은 장당 수 초라, 수백 장이면 십수 분 동안
    /// 프리뷰 생성이 이어지고 고른 사진까지 밀렸다. 썸네일 크기에서 안 보이는 결함 제거는 건너뛰고,
    /// 사진을 고르면 정착 패스가 정확한 썸네일로 덮어쓴다.
    func refreshThumbnailOnly(_ frame: ScanFrame) async {
        await renderLightThumbnail(frame, keepsPreviewRaw: false, skipsDefectRebuild: true) { [developController] in
            !developController.isDevelopingFrame($0)
                && $0.thumbnailRecipeID != $0.currentThumbnailRecipeID()
        }
    }

    private func renderLightThumbnail(
        _ frame: ScanFrame,
        keepsPreviewRaw: Bool,
        skipsDefectRebuild: Bool = false,
        isWanted: (ScanFrame) -> Bool
    ) async {
        guard ownsFrame(frame), isWanted(frame) else { return }
        guard await materializeDevelopSourceIfNeeded(frame) else { return }
        guard ownsFrame(frame), isWanted(frame) else { return }
        guard await developController.acquireDevelopSlot() else { return }
        defer { developController.releaseDevelopSlot() }
        guard ownsFrame(frame), isWanted(frame) else { return }
        let baseKey = FilmBaseCacheKey(
            filmType: frame.filmType,
            mode: frame.params.baseEstimationMode,
            manualBaseRGB: frame.params.manualBaseRGB,
            filmStockDminID: frame.params.filmStockDminID,
            lightSourceProfileID: frame.params.lightSourceProfileID,
            imageTransform: frame.imageTransform
        )
        var snapshot = makeSnapshot(
            for: frame,
            baseKey: baseKey,
            needsRawPreview: false,
            needsNeutralPreview: false,
            needsDebugPreviews: false,
            needsThumbnail: true,
            proxyMaxDimension: DevelopFrameRenderer.fastPreviewMaxDimension
        )
        if skipsDefectRebuild { snapshot.requiresCleanedRaw = false }
        let finalSnapshot = snapshot
        let inputRevision = frame.cleanRawRevision
        do {
            let preview = try await Task.detached(priority: .utility) {
                try DevelopFrameRenderer.renderFastPreview(finalSnapshot)
            }.value
            guard ownsFrame(frame), isWanted(frame),
                  frame.cleanRawRevision == inputRevision, frame.params == snapshot.params,
                  frame.filmType == snapshot.filmType, frame.preset?.id == snapshot.preset?.id,
                  frame.imageTransform == snapshot.imageTransform else { return }
            let thumbnail = preview.thumbnail ?? preview.preview
            frame.thumbnailImage = NSImage(
                cgImage: thumbnail,
                size: NSSize(width: thumbnail.width, height: thumbnail.height)
            )
            frame.thumbnailTransform = snapshot.imageTransform
            frame.thumbnailRecipeID = frame.currentThumbnailRecipeID()
            persistThumbnail(for: frame, cgImage: thumbnail)
            if keepsPreviewRaw {
                applyPreviewRawCache(preview, to: frame, maxDimension: snapshot.proxyMaxDimension)
            }
        } catch {
            return
        }
    }

}
