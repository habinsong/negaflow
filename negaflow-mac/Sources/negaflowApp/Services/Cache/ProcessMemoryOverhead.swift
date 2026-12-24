import Darwin
import Foundation

/// 앱이 쓰는 메모리 가운데 사진 캐시가 아닌 몫: 코드·화면·썸네일과, 디코드·현상하는 동안만 잡는 작업 버퍼.
///
/// 자동 한도는 앱 전체의 상한이라 작업 버퍼가 가장 큰 순간에도 그 안에 들어야 한다. 카탈로그 41장을
/// 넘겨 재니 작업 버퍼는 한 번에 1.0~2.5GB 였고(24GB 기계, 2026-12-23), 이 몫을 빼지 않은 캐시는
/// 그만큼 한도를 넘겼다. 그래서 일하는 동안 점유를 계속 재고 최근의 가장 큰 값을 쓴다.
final class ProcessMemoryOverhead: @unchecked Sendable {
    /// 최댓값을 들고 있는 기간. 쉬는 동안은 재지 않으므로 일한 시간만 흐른다.
    private static let window: TimeInterval = 60
    /// 캐시에서 내려놓은 버퍼가 실제로 돌아오기까지의 여유. 그사이의 점유를 작업 버퍼로 잘못 읽지 않는다.
    private static let releaseDelay: TimeInterval = 0.25
    private static let samplingInterval = DispatchTimeInterval.milliseconds(10)
    private static let samplingTail: TimeInterval = 3

    private let lock = NSLock()
    /// 1초마다의 최댓값.
    private var peaks: [(second: Int, bytes: Int)] = []
    private var cacheBytes: [(time: TimeInterval, bytes: Int)] = []
    private var workedSeconds = 0
    private var lastSecond = -1
    private var timer: (any DispatchSourceTimer)?
    private var samplesUntil: TimeInterval = 0
    private let footprint: @Sendable () -> Int?
    private let now: @Sendable () -> TimeInterval

    var bytes: Int { lock.withLock { peaks.map(\.bytes).max() ?? 0 } }

    init(
        footprint: @escaping @Sendable () -> Int? = { ProcessMemoryOverhead.processFootprint() },
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.footprint = footprint
        self.now = now
    }

    /// 사진 캐시의 지금 크기. 캐시가 바뀔 때마다 알린다.
    func noteCacheBytes(_ bytes: Int) {
        let time = now()
        lock.withLock {
            cacheBytes.append((time, bytes))
            pruneCacheBytes(before: time - Self.releaseDelay)
        }
    }

    func sample() {
        guard let footprint = footprint() else { return }
        let time = now()
        lock.withLock {
            guard !cacheBytes.isEmpty else { return }
            pruneCacheBytes(before: time - Self.releaseDelay)
            let outside = max(0, footprint - (cacheBytes.map(\.bytes).max() ?? 0))
            let second = Int(time)
            if second != lastSecond {
                lastSecond = second
                workedSeconds += 1
                peaks.append((workedSeconds, outside))
                peaks.removeAll { workedSeconds - $0.second >= Int(Self.window) }
            } else if let last = peaks.last, last.bytes < outside {
                peaks[peaks.count - 1].bytes = outside
            }
        }
    }

    /// 디코드·현상을 시작할 때 부른다. 마지막으로 부른 뒤 몇 초가 지나면 스스로 멈춘다.
    func sampleWhileWorking() {
        let time = now()
        lock.withLock {
            samplesUntil = time + Self.samplingTail
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            timer.schedule(deadline: .now(), repeating: Self.samplingInterval, leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.sampleOrStop() }
            self.timer = timer
            timer.resume()
        }
    }

    private func sampleOrStop() {
        sample()
        let time = now()
        lock.withLock {
            guard time > samplesUntil else { return }
            timer?.cancel()
            timer = nil
        }
    }

    /// 경계 바로 앞의 값 하나는 남긴다. 그 값이 경계 시점의 크기다.
    private func pruneCacheBytes(before limit: TimeInterval) {
        while cacheBytes.count > 1, cacheBytes[1].time <= limit { cacheBytes.removeFirst() }
    }

    /// 활성 상태 보기의 "메모리" 와 같은 값.
    static func processFootprint() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : nil
    }
}
