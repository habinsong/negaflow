import Foundation

/// 도구가 바꾼 사진을 그린다.
@MainActor
struct AgentRendering {
    static let immediateLimit = 4
    let model: AppModel

    /// 몇 장이면 바로 그리고 끝날 때까지 기다린다. 많으면 앱의 순서 대기열에 맡기고 `true` 를 돌려준다.
    /// 대기열에는 앞선 일괄 작업이 있을 수 있어 몇 장짜리 요청까지 줄을 세우지 않는다.
    @discardableResult
    func render(_ frames: [ScanFrame]) async -> Bool {
        guard frames.count <= Self.immediateLimit else {
            model.developFramesAfterSettingsTransfer(frames)
            return true
        }
        for frame in frames { await settle(frame) }
        return false
    }

    /// 화면이 이미 그리고 있으면 새 요청은 거기에 합쳐지고 바로 돌아온다. 그 결과가 나올 때까지 기다린다.
    func settle(_ frame: ScanFrame) async {
        await model.developFrame(frame, preserveThumbnail: true)
        let deadline = ContinuousClock.now + .seconds(60)
        while frame.isDeveloping, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }
}
