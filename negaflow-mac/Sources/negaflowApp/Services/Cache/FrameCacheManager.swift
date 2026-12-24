import Foundation

@MainActor
final class FrameCacheManager {
    private(set) var policy: FrameCachePolicy
    private(set) var pressureLevel: FrameCachePressureLevel = .normal

    var maxResidentCleanedRaw: Int { currentLimits.cleanedRaw }
    var maxResidentDeveloped: Int { currentLimits.developed }

    private(set) var residentCleanedRawIDs: [UUID] = []
    private(set) var residentDevelopedIDs: [UUID] = []

    init(maxResidentCleanedRaw: Int = 2, maxResidentDeveloped: Int = 3) {
        policy = FrameCachePolicy(normalLimits: FrameCacheLimits(
            cleanedRaw: maxResidentCleanedRaw,
            developed: maxResidentDeveloped
        ))
    }

    private var currentLimits: FrameCacheLimits { policy.limits(for: pressureLevel) }

    /// 설정에서 상주 한도를 바꾼다. 낮추면 초과분을 즉시 축출한다(메모리 압박 강등과 같은 경로).
    func updateNormalLimits(
        _ limits: FrameCacheLimits,
        selectedFrameID: UUID?,
        frames: [ScanFrame],
        evictCleanedRaw: (ScanFrame) -> Void,
        evictDeveloped: (ScanFrame) -> Void
    ) {
        guard policy.normalLimits != limits else { return }
        policy = FrameCachePolicy(normalLimits: limits)
        trimCleanedRaw(frames: frames, onEvict: evictCleanedRaw)
        trimDeveloped(
            selectedFrameID: selectedFrameID,
            frames: frames,
            evictBuffers: evictDeveloped
        )
    }

    /// FIFO 재등록 후 한도 초과분을 축출한다. 축출 프레임은 `onEvict`로 넘기며,
    /// 호출자가 메모리 이미지와 재생성 가능한 임시 상태를 내려놓는다.
    func markCleanedRawResident(_ frame: ScanFrame, frames: [ScanFrame],
                                onEvict: (ScanFrame) -> Void) {
        residentCleanedRawIDs.removeAll { $0 == frame.id }
        residentCleanedRawIDs.append(frame.id)
        trimCleanedRaw(frames: frames, onEvict: onEvict)
    }

    func removeCleanedRawResident(_ frame: ScanFrame) {
        residentCleanedRawIDs.removeAll { $0 == frame.id }
    }

    func markDevelopedResident(
        _ frame: ScanFrame,
        selectedFrameID: UUID?,
        frames: [ScanFrame],
        evictBuffers: (ScanFrame) -> Void
    ) {
        residentDevelopedIDs.removeAll { $0 == frame.id }
        residentDevelopedIDs.append(frame.id)
        trimDeveloped(
            selectedFrameID: selectedFrameID,
            frames: frames,
            evictBuffers: evictBuffers
        )
    }

    func applyPressure(
        _ pressure: FrameCachePressureLevel,
        selectedFrameID: UUID?,
        frames: [ScanFrame],
        evictCleanedRaw: (ScanFrame) -> Void,
        evictDeveloped: (ScanFrame) -> Void
    ) {
        pressureLevel = pressure
        trimCleanedRaw(frames: frames, onEvict: evictCleanedRaw)
        trimDeveloped(
            selectedFrameID: selectedFrameID,
            frames: frames,
            evictBuffers: evictDeveloped
        )
    }

    private func trimCleanedRaw(
        frames: [ScanFrame],
        onEvict: (ScanFrame) -> Void
    ) {
        while residentCleanedRawIDs.count > maxResidentCleanedRaw {
            let evictID = residentCleanedRawIDs.removeFirst()
            if let evicted = frames.first(where: { $0.id == evictID }) {
                onEvict(evicted)
            }
        }
    }

    private func trimDeveloped(
        selectedFrameID: UUID?,
        frames: [ScanFrame],
        evictBuffers: (ScanFrame) -> Void
    ) {
        while residentDevelopedIDs.count > maxResidentDeveloped {
            guard let evictID = residentDevelopedIDs.first else { break }
            if evictID == selectedFrameID {
                residentDevelopedIDs.removeFirst()
                residentDevelopedIDs.append(evictID)
                if residentDevelopedIDs.allSatisfy({ $0 == selectedFrameID }) { break }
                continue
            }
            residentDevelopedIDs.removeFirst()
            if let evicted = frames.first(where: { $0.id == evictID }) {
                evictBuffers(evicted)
            }
        }
    }

    /// 실제 크기가 몫을 넘으면 오래된 사진부터 `slim`(다시 만들 수 있는 부속만 내려놓기)하고, 그래도
    /// 넘으면 버퍼째 축출한다. `protected` 와 방금 등록한 사진은 건드리지 않는다.
    func trimCleanedRaw(
        toBytes limit: Int,
        protecting protected: Set<UUID>,
        bytes: (UUID) -> Int,
        slim: (UUID) -> Void,
        evict: (UUID) -> Void
    ) {
        var total = residentCleanedRawIDs.reduce(0) { $0 + bytes($1) }
        let candidates = residentCleanedRawIDs.dropLast().filter { !protected.contains($0) }
        for id in candidates where total > limit {
            let before = bytes(id)
            slim(id)
            total -= before - bytes(id)
        }
        for id in candidates where total > limit {
            total -= bytes(id)
            residentCleanedRawIDs.removeAll { $0 == id }
            evict(id)
        }
    }

    func trimDeveloped(
        toBytes limit: Int,
        protecting protected: Set<UUID>,
        bytes: (UUID) -> Int,
        evict: (UUID) -> Void
    ) {
        var total = residentDevelopedIDs.reduce(0) { $0 + bytes($1) }
        for id in residentDevelopedIDs.dropLast().filter({ !protected.contains($0) }) where total > limit {
            total -= bytes(id)
            residentDevelopedIDs.removeAll { $0 == id }
            evict(id)
        }
    }

    func removeDevelopedResident(_ frame: ScanFrame) {
        residentDevelopedIDs.removeAll { $0 == frame.id }
    }
}
