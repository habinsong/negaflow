import Foundation

/// 마지막 편집 뒤 풀해상도 정착을 언제 시작할지 정한다.
///
/// 정착을 미루는 이유는 이어지는 편집이 곧 올 때 무거운 렌더가 다음 화면을 늦추지 않게 하려는 것뿐이다.
/// 손을 뗐거나 한 번짜리 조절이면 기다릴 편집이 없으니 바로 정착한다. 언제나 0.14초를 기다리던 때에는
/// 한 칸 조절의 정착 215ms 중 140ms 가 대기였다.
struct DevelopSettleTiming {
    /// 누른 채 끄는 중이거나 편집이 잇달아 들어올 때, 멎었다고 볼 때까지의 시간.
    static let window: TimeInterval = 0.14

    private var lastEdit: TimeInterval?
    private var isRepeating = false
    private var editedWhilePressed = false

    mutating func noteEdit(at now: TimeInterval, pointerIsPressed: Bool) {
        isRepeating = lastEdit.map { now - $0 < Self.window * 2 } ?? false
        editedWhilePressed = pointerIsPressed
        lastEdit = now
    }

    /// 더 기다릴 편집이 없는지. 누르고 있는 동안에는 언제든 다음 값이 올 수 있다.
    func expectsNoMoreEdits(pointerIsPressed: Bool) -> Bool {
        guard !pointerIsPressed else { return false }
        return editedWhilePressed || !isRepeating
    }
}
