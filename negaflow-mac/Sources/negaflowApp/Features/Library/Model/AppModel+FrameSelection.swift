import AppKit
import Chromabase

extension AppModel {
    var rolls: [LibraryRoll] { rollStore.rolls }
    var activeRollID: UUID? { rollStore.activeRollID }
    var activeRoll: LibraryRoll? { rollStore.activeRoll }

    var selectedFrameID: UUID? {
        get { frameStore.selectedFrameID }
        set {
            selectedFrameIDs = newValue.map { [$0] } ?? []
            frameSelectionAnchorID = newValue
            activateFrame(newValue)
        }
    }

    var selectedFrames: [ScanFrame] {
        libraryFrameIDsSnapshot.compactMap { frameID in
            selectedFrameIDs.contains(frameID) ? libraryFramesByIDCache[frameID] : nil
        }
    }

    var interactionFrameIDs: [UUID] {
        normalizedInteractionFrameIDs(interactionScopeFrameIDs ?? frames.map(\.id))
    }

    var actionableFrame: ScanFrame? {
        // 화면마다 여러 번 읽는 값이다. 범위 전체를 새로 만들지 않고 들어 있는지만 본다.
        guard let selectedFrameID, let frame = libraryFramesByIDCache[selectedFrameID],
              interactionScopeFrameIDs?.contains(selectedFrameID)
                ?? frames.contains(where: { $0.id == selectedFrameID }) else { return nil }
        return frame
    }

    var actionableSelectedFrames: [ScanFrame] {
        let selectedIDs = selectedFrameIDs
        let framesByID = libraryFramesByIDCache
        return interactionFrameIDs.compactMap { id in
            selectedIDs.contains(id) ? framesByID[id] : nil
        }
    }

    func isFrameSelected(_ frame: ScanFrame) -> Bool {
        selectedFrameIDs.contains(frame.id)
    }

    /// 이 프레임에 대한 일괄 동작이 몇 장을 대상으로 하는지. 드래그 배지처럼 표시에만 쓰는
    /// 값이라 실제 목록(`framesForContextAction`)을 만들지 않고 O(1)로 답한다.
    func contextActionFrameCount(for frame: ScanFrame) -> Int {
        selectedFrameIDs.contains(frame.id) ? selectedFrameIDs.count : 1
    }

    func selectFrame(
        _ frame: ScanFrame,
        orderedFrameIDs: [UUID],
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) {
        let orderedFrameIDs = normalizedInteractionFrameIDs(orderedFrameIDs)
        guard orderedFrameIDs.contains(frame.id) else { return }
        updateInteractionScope(orderedFrameIDs)
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift),
           let anchor = frameSelectionAnchorID,
           let anchorIndex = orderedFrameIDs.firstIndex(of: anchor),
           let targetIndex = orderedFrameIDs.firstIndex(of: frame.id) {
            let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
            selectedFrameIDs = Set(orderedFrameIDs[range])
            activateFrame(frame.id)
            return
        }

        if flags.contains(.command) {
            if selectedFrameIDs.contains(frame.id) {
                selectedFrameIDs.remove(frame.id)
            } else {
                selectedFrameIDs.insert(frame.id)
            }
            frameSelectionAnchorID = frame.id
            let activeID: UUID?
            if selectedFrameIDs.contains(frame.id) {
                activeID = frame.id
            } else if let current = frameStore.selectedFrameID, selectedFrameIDs.contains(current) {
                activeID = current
            } else {
                activeID = orderedFrameIDs.first(where: { selectedFrameIDs.contains($0) })
            }
            activateFrame(activeID)
            return
        }

        selectedFrameIDs = [frame.id]
        frameSelectionAnchorID = frame.id
        activateFrame(frame.id)
    }

    func clearFrameSelection() {
        selectedFrameIDs = []
        frameSelectionAnchorID = nil
        activateFrame(nil)
    }

    @discardableResult
    func selectMostRecentAvailableFrameIfNeeded() -> Bool {
        guard actionableFrame == nil else { return false }
        let scope = Set(interactionFrameIDs)
        // 다시 켠 직후라면 마지막으로 작업하던 사진이 우선이다.
        //
        // 성공했을 때만 기억을 비운다. 시작 직후에는 원본 존재 확인이 아직 백그라운드에서
        // 도는 중이라 모든 프레임이 잠깐 `.unknown`(= 사용 불가)으로 보이고, 필름스트립 범위도
        // 아직 비어 있을 수 있다. 예전에는 그 순간 기억을 소비해 버려서, 판정이 끝난 뒤에는
        // 되돌아갈 사진이 남지 않았다 — 앱을 켤 때마다 아무 사진도 뜨지 않았고 종료 시
        // 그 빈 선택이 카탈로그에 다시 기록됐다.
        if let remembered = restoredLastActiveFrameID {
            if scope.contains(remembered),
               let frame = frames.first(where: { $0.id == remembered }),
               !frame.isPreviewScan,
               isSourceAvailable(frame) {
                restoredLastActiveFrameID = nil
                LaunchTrace.markOnce("first selection (remembered frame)")
                selectedFrameID = remembered
                return true
            }
            // 아직 판정할 수 없는 구간이면 기억을 지키고 물러난다. 판정이 끝나면
            // (sourceAvailabilityRevision 변화) 호출측이 다시 부른다.
            if !hasResolvedSourceAvailability { return false }
            restoredLastActiveFrameID = nil
        }
        let candidate = frames.enumerated()
            .filter { _, frame in
                !frame.isPreviewScan
                    && scope.contains(frame.id)
                    && isSourceAvailable(frame)
            }
            .max { lhs, rhs in
                if lhs.element.scannedAt == rhs.element.scannedAt {
                    return lhs.offset < rhs.offset
                }
                return lhs.element.scannedAt < rhs.element.scannedAt
            }?
            .element
        guard let candidate else { return false }
        LaunchTrace.markOnce("first selection (most recent frame)")
        selectedFrameID = candidate.id
        return true
    }

    func includeFrameInInteractionScopeIfNeeded(_ frameID: UUID) {
        guard var interactionScopeFrameIDs,
              !interactionScopeFrameIDs.contains(frameID) else { return }
        interactionScopeFrameIDs.append(frameID)
        self.interactionScopeFrameIDs = interactionScopeFrameIDs
    }

    func updateInteractionScope(_ orderedFrameIDs: [UUID]) {
        let previouslyActionableFrameID = actionableFrame?.id
        let normalizedIDs = normalizedInteractionFrameIDs(orderedFrameIDs)
        if interactionScopeFrameIDs != normalizedIDs {
            interactionScopeFrameIDs = normalizedIDs
        }

        let scope = Set(normalizedIDs)
        let projectedSelection = selectedFrameIDs.intersection(scope)
        if selectedFrameIDs != projectedSelection {
            selectedFrameIDs = projectedSelection
        }
        let survivingActiveID = frameStore.selectedFrameID.flatMap { activeID in
            projectedSelection.contains(activeID) ? activeID : nil
        }
        if frameSelectionAnchorID.map(scope.contains) != true,
           !projectedSelection.isEmpty {
            frameSelectionAnchorID = survivingActiveID
                ?? normalizedIDs.first(where: { projectedSelection.contains($0) })
        } else if projectedSelection.isEmpty {
            frameSelectionAnchorID = nil
        }

        if let survivingActiveID {
            if previouslyActionableFrameID != survivingActiveID {
                handleSelectedFrameChange(from: nil)
            }
            return
        }
        activateFrame(normalizedIDs.first(where: { projectedSelection.contains($0) }))
    }

    func reconcileSelection(with orderedFrameIDs: [UUID]) {
        let normalizedIDs = normalizedInteractionFrameIDs(orderedFrameIDs)
        let scope = Set(normalizedIDs)
        let activeIsHidden = selectedFrameID.map { !scope.contains($0) } ?? false
        guard activeIsHidden || !selectedFrameIDs.isSubset(of: scope) else { return }
        updateInteractionScope(normalizedIDs)
    }

    func framesForContextAction(
        _ frame: ScanFrame,
        within orderedFrameIDs: [UUID]? = nil
    ) -> [ScanFrame] {
        let scopeIDs = normalizedInteractionFrameIDs(orderedFrameIDs ?? interactionFrameIDs)
        guard scopeIDs.contains(frame.id) else { return [] }
        if !selectedFrameIDs.contains(frame.id) { return [frame] }

        let framesByID = libraryFramesByIDCache
        return scopeIDs.compactMap { id in
            selectedFrameIDs.contains(id) ? framesByID[id] : nil
        }
    }

    func activateFrame(_ id: UUID?) {
        let oldValue = frameStore.selectedFrameID
        guard id != oldValue else { return }
        developController.cancelPendingDevelopRequest()
        // 취소만 하고 핸들은 남긴다 — handleSelectedFrameChange 가 이 루프의 정리를 기다린 뒤
        // 새 현상을 시작해야 "이미 진행 중"으로 오인돼 요청이 버려지지 않는다.
        selectedFrameDevelopTask?.cancel()
        frameStore.selectedFrameID = id
        CameraRAWSelectionTrace.begin(selectedFrame)
        presentPreparedFirstImage()
        startSelectionDecodeHead()
        startSelectionRenderHead()
        handleSelectedFrameChange(from: oldValue)
        // 마지막으로 작업하던 사진은 카탈로그에 남아야 다시 켰을 때 그 사진으로 돌아간다.
        // 종료 저장만 믿으면 비정상 종료에서 잃는다.
        scheduleLibrarySave()
        AutoAdjustTrace.selection(
            selected: id,
            scopeCount: interactionFrameIDs.count,
            actionable: actionableFrame != nil
        )
    }

    var selectedFrame: ScanFrame? { frameStore.selectedFrame }
    var residentCleanedRawIDs: [UUID] { frameCacheManager.residentCleanedRawIDs }
    var residentDevelopedIDs: [UUID] { frameCacheManager.residentDevelopedIDs }
    var maxResidentCleanedRaw: Int { frameCacheManager.maxResidentCleanedRaw }
    var maxResidentDeveloped: Int { frameCacheManager.maxResidentDeveloped }
    var processingActive: Bool { developController.processingActive }
    var processingDetail: String { developController.processingDetail }

    func handleSelectedFrameChange(from oldValue: UUID?) {
        noteSelectionStep(from: oldValue)
        cancelNeighborCameraRAWPrefetch(keeping: selectedFrameID)
        if let previous = frames.first(where: { $0.id == oldValue }),
           previous.defectActive || previous.defectIsDetecting {
            cancelRegionDefect(previous)
        }
        guard let frame = actionableFrame else { return }
        guard restoreProofCopyConfigurationIfNeeded(for: frame) else {
            frame.destinationGamutOverlayImage = nil
            return
        }
        prepareSelectedFrameDefects(frame)
        warmNeighborDefectRecords(around: frame)
        markDevelopedResident(frame)
        // 이 사진의 편집 되돌리기 기준점. 없으면 첫 조정이 기준점 세우기로 소모돼 되돌릴 수 없다.
        if frameEditBaselines[frame.id] == nil { noteFrameEditBaseline(frame) }
        if selectedFrameNeedsDevelopment(frame) || developmentWaitsForThumbnailSeed(frame) {
            let selectedID = frame.id
            // 방금 취소한 이전 선택 현상 루프가 정리(endFrame)될 때까지 기다린 뒤 시작한다.
            // 정리 전에 시작하면 beginFrame 이 "이미 진행 중"으로 보고 요청을 버리는데, 그 진행 중
            // 루프는 이미 취소돼 아무도 다시 렌더하지 않는다(프리뷰가 영영 갱신되지 않던 경로).
            let previousDevelopTask = selectedFrameDevelopTask
            // 이웃으로 미리 준비하던 바로 그 사진이면(TIFF·Apple 디코드) 원본을 다시 풀지 않고 그 결과를
            // 기다려 쓴다. 카메라 RAW 네거티브는 LibRaw 가 같은 파일 디코드를 합치므로 기다리지 않는다
            // (기다리면 첫 화면이 정착 마스터까지 늦어진다).
            let neighborWarm = neighborCameraRAWPrefetchFrameID == selectedID && !usesCameraNativeDecode(frame)
                ? neighborCameraRAWPrefetchTask : nil
            selectedFrameDevelopTask = Task { [weak self, weak frame] in
                await previousDevelopTask?.value
                await neighborWarm?.value
                guard let self, let frame, !Task.isCancelled,
                      self.selectedFrameID == selectedID else { return }
                // 시드가 도는 동안 현상을 시작하면 같은 원본을 두 번 디코드한다 — 기다렸다가
                // 다시 판정한다. 기다리지 않고 요청을 버리면, 자동 현상이 꺼진 상태에서 방금
                // 가져와 선택된 사진은 아무도 현상하지 않아 시드 썸네일 해상도로 고착된다.
                if let seed = frame.initialThumbnailSeedTask, self.developSharesThumbnailSeedDecode(frame) {
                    await seed.value
                }
                guard !Task.isCancelled,
                      self.selectedFrameID == selectedID,
                      self.selectedFrameNeedsDevelopment(frame) else { return }
                await self.developFrame(
                    frame,
                    preserveThumbnail: true,
                    selectionBoundFrameID: selectedID
                )
            }
        } else if clippingOverlayEnabled,
                  frame.hasDevelopedOnce,
                  frame.clippingOverlayImage == nil {
            requestDevelop(frame)
        } else if destinationGamutWarningEnabled,
                  softProofEnabled,
                  destinationGamutWarningAvailable,
                  frame.hasDevelopedOnce,
                  frame.destinationGamutOverlayImage == nil {
            requestDevelop(frame)
        } else if frame.developedIsSettled {
            prefetchNeighborCameraRAW(around: frame)
        }
    }

    /// 선택한 사진의 결함 기록을 쓸 수 있게 한다. 아직 읽지 않은 기록은 지금 읽기 시작하고(현상
    /// 준비와 겹친다), 다 읽은 뒤 이 선택에 머물러 있으면 나머지 준비를 이어간다.
    private func prepareSelectedFrameDefects(
        _ frame: ScanFrame,
        earlyOriginal: Task<DefectOriginalDecode?, Never>? = nil
    ) {
        if frame.defectEditsLoadDeferred {
            let frameID = frame.id
            let load = startDeferredDefectEditsLoad(frame)
            let original = startEarlyDefectOriginalDecode(frame)
            Task { [weak self, weak frame] in
                guard await load.value, let self, let frame,
                      self.actionableFrame?.id == frameID else {
                    original?.cancel()
                    return
                }
                self.prepareSelectedFrameDefects(frame, earlyOriginal: original)
            }
            return
        }
        if !frame.defectEdits.isEmpty,
           frame.identityMatchedCleanedRawImage == nil,
           frame.identityMatchedCleanedRawDiskURL == nil,
           frame.cleanRawTask == nil {
            discardCleanedRaw(frame, preservingDefectSidecar: true)
            rebuildCleanedRaw(frame, earlyOriginal: earlyOriginal)
        } else {
            earlyOriginal?.cancel()
        }
        // IR 쌍이 있으면 GrainMend IR 을 되살린다. 기록은 세션 메모리에만 살기 때문에,
        // 앱을 다시 켠 뒤 처음 선택하는 프레임은 여기서 다시 만들어야 레이어가 보인다.
        scheduleInfraredCleanForSelection(frame)
    }

    /// 선택된 프레임이 지금 현상(또는 정착 마무리)을 필요로 하는가.
    ///  - 복원 직후처럼 현상 결과가 아예 없을 때
    ///  - 인터랙티브 프록시만 발행되고 정착 패스가 취소된 채 남았을 때(저화질 프리뷰 고착)
    ///  - 프루프 설정 세대가 표시본보다 앞설 때
    func selectedFrameNeedsDevelopment(_ frame: ScanFrame) -> Bool {
        guard frame.isSourceAvailable else {
            return frame.displayedSoftProofRevision != softProofConfigurationRevision
                && frame.hasDevelopedOnce
        }
        // 라이브러리에서 처음 선택하거나 가져왔다는 이유만으로 현상을 시작하지 않는다.
        // 한 번도 현상하지 않은 프레임은 폴더 일괄 적용 또는 현상 작업공간 진입이 명시적 시작점이다.
        if activeWorkspaceModule == .library, !frame.hasDevelopedOnce {
            return false
        }
        if frame.developedImage == nil {
            return frame.initialThumbnailSeedTask == nil || !developSharesThumbnailSeedDecode(frame)
        }
        if !frame.developedIsSettled { return true }
        return frame.displayedSoftProofRevision != softProofConfigurationRevision
            && frame.hasDevelopedOnce
    }

    /// 원본 썸네일 시드와 현상이 같은 원본 디코드를 겹쳐 하는지. 카메라 RAW 네거티브는 시드가 ImageIO
    /// 내장 미리보기를, 현상이 LibRaw 를 쓰므로 겹치지 않는다. 그때 시드를 기다리면 첫 화면만 늦다
    /// (NEF 실측 173ms).
    func developSharesThumbnailSeedDecode(_ frame: ScanFrame) -> Bool {
        !usesCameraNativeDecode(frame)
    }

    /// 시드를 기다리는 동안에도 선택 현상 요청을 유지한다.
    func developmentWaitsForThumbnailSeed(_ frame: ScanFrame) -> Bool {
        guard frame.initialThumbnailSeedTask != nil,
              frame.isSourceAvailable,
              frame.developedImage == nil else { return false }
        return !(activeWorkspaceModule == .library && !frame.hasDevelopedOnce)
    }

    private func normalizedInteractionFrameIDs(_ orderedFrameIDs: [UUID]) -> [UUID] {
        var seen = Set<UUID>(minimumCapacity: orderedFrameIDs.count)
        return orderedFrameIDs.filter { id in
            libraryFramesByIDCache[id] != nil && seen.insert(id).inserted
        }
    }
}
