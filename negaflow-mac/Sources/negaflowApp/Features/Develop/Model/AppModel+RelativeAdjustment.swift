import Foundation

extension AppModel {
    /// 보고 있는 사진을 `value` 로 옮기고, 선택한 다른 사진도 같은 양만큼 옮긴다. 끌기 한 번이
    /// 되돌리기 한 단계이고, 선택 밖 사진은 바뀌지 않는다.
    func adjustSelection(
        of frame: ScanFrame,
        _ adjustment: RelativeAdjustment,
        to value: Double,
        now: Date = Date()
    ) {
        let targets = framesForContextAction(frame)
        guard let activeIndex = targets.firstIndex(where: { $0.id == frame.id }) else { return }
        let restoredFrame = restoreSnapshotCompareState()
        let frameIDs = targets.map(\.id)
        let current = targets.map(frameEditSnapshot)

        var gesture: RelativeAdjustmentGesture
        let isNewGesture: Bool
        if let running = relativeAdjustmentGesture,
           running.continues(adjustment, frameIDs: frameIDs, current: current, now: now) {
            gesture = running
            isNewGesture = false
        } else {
            gesture = RelativeAdjustmentGesture(
                adjustment: adjustment,
                frameIDs: frameIDs,
                startValues: current.map { $0.params[keyPath: adjustment.keyPath] },
                applied: current,
                expires: now
            )
            isNewGesture = true
        }
        let start = gesture.startValues[activeIndex]
        let next = min(max(value, adjustment.range.lowerBound), adjustment.range.upperBound)
        let values = gesture.startValues.map { adjustment.adjusted($0, by: next - start) }
        guard restoredFrame != nil
            || zip(current, values).contains(where: { $0.params[keyPath: adjustment.keyPath] != $1 })
        else { return }

        // 끝에 닿아 아직 안 바뀐 사진도 같은 칸에 담는다. 되돌아 끌면 그때 바뀐다.
        if isNewGesture { registerFrameEditUndo(targets) }
        for (target, newValue) in zip(targets, values) {
            target.updateParams { $0[keyPath: adjustment.keyPath] = newValue }
            settleFrameEditBaseline(target)
        }
        gesture.applied = targets.map(frameEditSnapshot)
        gesture.expires = now.addingTimeInterval(Self.frameEditCoalesceInterval)
        relativeAdjustmentGesture = gesture
        scheduleLibrarySave()

        // 보고 있는 사진은 슬라이더와 같은 길로 바로 다시 그린다.
        requestDevelop(frame)
        let others = targets.filter { $0.id != frame.id }
        relativeAdjustmentDevelopQueue.schedule(
            restoredFrame.map { $0.id == frame.id ? others : [$0] + others } ?? others,
            develop: { [weak self] in self?.developFramesAfterSettingsTransfer($0) }
        )
    }
}

/// 함께 조절한 나머지 사진의 다시 현상하기.
///
/// 끄는 동안 값이 바뀔 때마다 부르면 그 횟수만큼 선택 전체가 줄을 선다. 잠시 기다려 마지막 값으로 한 번만
/// 현상하고, 끊긴 묶음의 사진은 다음 묶음에 합친다 — 그사이 선택이 바뀌어도 빠지지 않는다.
@MainActor
final class RelativeAdjustmentDevelopQueue {
    private var pending: [ScanFrame] = []
    private var wait: Task<Void, Never>?
    private var development: Task<Void, Never>?

    func schedule(
        _ frames: [ScanFrame],
        after delay: Duration = .milliseconds(250),
        develop: @escaping ([ScanFrame]) -> Task<Void, Never>?
    ) {
        let known = Set(pending.map(\.id))
        pending += frames.filter { !known.contains($0.id) }
        wait?.cancel()
        development?.cancel()
        guard !pending.isEmpty else { return }
        wait = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            let development = develop(pending)
            self.development = development
            await development?.value
            guard !Task.isCancelled else { return }
            pending.removeAll()
        }
    }
}
