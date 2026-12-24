import Foundation

/// 지금 도는 LibRaw 디코드의 명부.
///
/// 앱이 끝날 때 `exit()` 는 OpenMP 라이브러리를 먼저 정리한다. 그때 디코드 스레드가 병렬 구간 안에 있으면
/// "OMP Error #132" 로 프로세스가 abort 된다(X-Trans RAW 를 여는 중에 종료하면 재현). 그래서 끝내기 전에
/// 새 디코드를 막고, 도는 것은 취소한 뒤 라이브러리에서 나올 때까지 기다린다.
final class NativeDecodeActivity: @unchecked Sendable {
    private let condition = NSCondition()
    private var cancels: [UUID: @Sendable () -> Void] = [:]
    private var closed = false

    /// 끝내는 중이면 nil. 받은 표는 디코드가 끝난 뒤 `end` 로 돌려준다.
    func begin(cancel: @escaping @Sendable () -> Void) -> UUID? {
        condition.lock()
        defer { condition.unlock() }
        guard !closed else { return nil }
        let ticket = UUID()
        cancels[ticket] = cancel
        return ticket
    }

    func end(_ ticket: UUID) {
        condition.lock()
        cancels[ticket] = nil
        condition.broadcast()
        condition.unlock()
    }

    /// 도는 디코드가 모두 끝났으면 true.
    @discardableResult
    func close(timeout: TimeInterval) -> Bool {
        condition.lock()
        closed = true
        let running = Array(cancels.values)
        condition.unlock()
        running.forEach { $0() }
        let deadline = Date(timeIntervalSinceNow: timeout)
        condition.lock()
        defer { condition.unlock() }
        while !cancels.isEmpty {
            guard condition.wait(until: deadline) else { return cancels.isEmpty }
        }
        return true
    }
}
