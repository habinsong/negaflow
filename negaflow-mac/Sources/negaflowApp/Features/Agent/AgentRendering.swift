import Foundation

/// 도구가 바꾼 사진을 그린다.
@MainActor
struct AgentRendering {
    static let immediateLimit = 4
    let model: AppModel

    /// 몇 장이면 바로 그리고, 많으면 앱의 순서 대기열에 맡긴다.
    /// 대기열에는 앞선 일괄 작업이 있을 수 있어 몇 장짜리 요청까지 줄을 세우지 않는다.
    func render(_ frames: [ScanFrame]) async {
        guard frames.count <= Self.immediateLimit else {
            model.developFramesAfterSettingsTransfer(frames)
            return
        }
        for frame in frames { await settle(frame) }
    }

    /// 그리는 중이거나 순서 대기열에 남아 있는가.
    func isRendering(_ frame: ScanFrame) -> Bool {
        frame.developRequestCount > 0 || frame.isDeveloping || frame.isRemovingDefects
            || frame.transformTask != nil || model.isDevelopmentQueued(frame)
    }

    /// 적외선 채널에서 먼지를 찾는 중인가.
    func isCleaningDust(_ frame: ScanFrame) -> Bool {
        InfraredCleanSessionRegistry.isRunning(owner: model, frameID: frame.id)
    }

    func isBusy(_ frame: ScanFrame) -> Bool { isRendering(frame) || isCleaningDust(frame) }

    /// 걸려 있는 일이 모두 끝나기를 기다리고, 아직 그린 적이 없으면 그린다.
    func finish(_ frame: ScanFrame) async {
        while isBusy(frame), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        if !frame.hasDevelopedOnce, !Task.isCancelled { await settle(frame) }
    }

    /// `report` 는 기다리는 동안 바뀐 진행을 받는다. 끝나면 빈 값이 온다.
    func waitUntilRendered(_ frames: [ScanFrame], for limit: Duration, report: (AgentJSON) -> Void) async {
        let deadline = ContinuousClock.now + limit
        var shown: Int?
        while case let left = frames.count(where: isRendering), left > 0,
              ContinuousClock.now < deadline, !Task.isCancelled {
            if left != shown {
                report(["tool": "develop_set", "done": AgentJSON(frames.count - left), "total": AgentJSON(frames.count)])
                shown = left
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if shown != nil { report([:]) }
    }

    /// 화면이 이미 그리고 있으면 새 요청은 거기에 합쳐지고 바로 돌아온다. 그 결과가 나올 때까지 기다린다.
    func settle(_ frame: ScanFrame) async {
        await model.developFrame(frame, preserveThumbnail: true)
        let deadline = ContinuousClock.now + .seconds(60)
        while frame.isDeveloping, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }
}
