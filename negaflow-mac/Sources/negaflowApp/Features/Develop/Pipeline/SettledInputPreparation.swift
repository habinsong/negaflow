import Chromabase
import Foundation

/// 정착 입력(3600px 프록시)을 만드는 작업 하나. 원본 디코드는 카메라 RAW 에서 1초를 넘는다. 그동안
/// 편집이 들어오면 현상 루프는 기다림만 그만두고 첫 화면 입력으로 계속 그리며, 디코드는 끝까지 돌아
/// 다음 정착이 이어 쓴다.
@MainActor
final class SettledInputPreparation {
    /// 같은 픽셀을 만드는 조건. 입력 감마·RAW 해석이 바뀌면 `cleanRawRevision` 이 오른다.
    struct Key: Equatable {
        let sourceURL: URL
        let cleanedURL: URL?
        let sourceRevision: UInt64
        let cleanRawRevision: Int
    }

    enum Outcome {
        case ready(DevelopFramePreviewRaw)
        /// 따로 굳힐 입력이 없거나 만들지 못했다. 정착 렌더가 원래 경로로 읽는다.
        case unavailable
        /// 기다리는 동안 새 편집이 들어왔다.
        case superseded
    }

    let key: Key
    private let work: Task<DevelopFramePreviewRaw?, Never>
    private var outcome: Outcome?
    private var waiter: CheckedContinuation<Outcome, Never>?

    init(
        key: Key,
        produce: @escaping @Sendable () async -> DevelopFramePreviewRaw?,
        onReady: @escaping @MainActor (DevelopFramePreviewRaw) -> Void
    ) {
        self.key = key
        let work = Task.detached(priority: .userInitiated, operation: produce)
        self.work = work
        Task {
            let input = await work.value
            if let input, !work.isCancelled { onReady(input) }
            finish(input.map(Outcome.ready) ?? .unavailable)
        }
    }

    var isAwaited: Bool { waiter != nil }

    func wait() async -> Outcome {
        if let outcome { return outcome }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .superseded)
                } else {
                    waiter = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.supersede() }
        }
    }

    func supersede() {
        waiter?.resume(returning: .superseded)
        waiter = nil
    }

    func cancel() { work.cancel() }

    /// 디코더가 실제로 멈출 때까지 기다린다. 빠르게 넘길 때 지나간 사진의 디코드가 쌓이지 않는다.
    func cancelAndWait() async {
        work.cancel()
        _ = await work.value
    }

    private func finish(_ result: Outcome) {
        outcome = result
        waiter?.resume(returning: result)
        waiter = nil
    }
}

/// 카메라 RAW 의 첫 화면 입력. 정착 입력보다 해상도가 낮아 여기서 잰 베이스와 장면 측정은 정착 캐시에
/// 넣지 않고 이 안에만 둔다. 정착 입력이 준비되면 통째로 버린다.
struct ProvisionalPreviewInput {
    let raw: DevelopFramePreviewRaw
    let cleanRawRevision: Int
    private var base: (key: FilmBaseCacheKey, value: FilmBase)?
    private var measurements: (key: SceneMeasurementCacheKey, value: DevelopSceneMeasurements)?

    init(raw: DevelopFramePreviewRaw, cleanRawRevision: Int) {
        self.raw = raw
        self.cleanRawRevision = cleanRawRevision
    }

    func apply(to snapshot: inout DevelopFrameSnapshot, measurementKey: SceneMeasurementCacheKey) {
        snapshot.preloadedPreviewRaw = raw
        snapshot.needsRangeShape = false
        if snapshot.cachedBase == nil, let base, base.key == snapshot.baseKey { snapshot.cachedBase = base.value }
        if let measurements, measurements.key == measurementKey {
            snapshot.cachedSceneMeasurements = measurements.value
        }
    }

    mutating func store(
        _ result: DevelopFrameRenderResult, baseKey: FilmBaseCacheKey, measurementKey: SceneMeasurementCacheKey
    ) {
        base = result.base.map { (baseKey, $0) }
        measurements = (measurementKey, result.sceneMeasurements)
    }
}
