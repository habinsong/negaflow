import CoreImage
import Foundation

/// macOS 카메라 RAW 지원의 첫 사용 준비.
///
/// 앱에서 RAW 를 처음 열면 macOS 가 카메라 지원 목록을 시스템 서비스에 동기로 묻는다(약 0.2초). 그 질의는
/// 부른 스레드의 우선순위로 처리되고, 그동안 다른 RAW 는 모두 같은 큐에서 기다린다. 이웃 사진 준비가
/// 먼저 부르면 CPU 가 바쁠 때 3~7초가 걸려 방금 고른 사진까지 멈췄다(2026-12-23 실측). 그래서 낮은
/// 우선순위에서 처음 열 때는 높은 우선순위 스레드에 맡기고 기다린다.
public enum AppleRAWSupport {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var isReady = false
    }

    private static let state = State()

    /// 낮은 우선순위 작업이 RAW 를 열기 직전에 부른다. 사용자가 기다리는 작업에서는 아무 일도 하지 않는다.
    public static func prepare(for url: URL) {
        guard qos_class_self().rawValue < QOS_CLASS_USER_INITIATED.rawValue else { return }
        state.lock.withLock {
            guard !state.isReady else { return }
            let opened = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async(flags: .enforceQoS) {
                state.isReady = CIRAWFilter(imageURL: url) != nil
                opened.signal()
            }
            opened.wait()
        }
    }
}
