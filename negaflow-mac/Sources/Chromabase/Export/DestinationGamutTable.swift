import Foundation

/// 대상 ICC 하나의 색별 판정표. 판정은 8비트 sRGB 색 하나에만 달려 있어서, 사진마다 수백만 화소를
/// ColorSync 에 다시 넣지 않고 모든 색을 한 번만 변환해 비트로 남긴다(2MB). 결과는 직접 변환과 같다.
/// 3600×2400 프리뷰, Display P3 대상 실측: 판정 362ms → 표를 만든 뒤 수 ms.
struct DestinationGamutTable: Sendable {
    private let words: [UInt64]
    /// 재현하지 못하는 색이 하나라도 있는지. sRGB 를 통째로 담는 대상(Display P3 등)은 없다.
    let hasOutOfGamutColors: Bool

    /// ColorSync 변환 하나를 여러 스레드가 나눠 쓰지 않도록 작업마다 따로 만든다.
    init?(destinationICC: Data) {
        let workers = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
        let wordsPerRed = 256 * 256 / 64
        var words = [UInt64](repeating: 0, count: 256 * wordsPerRed)
        let failed = FailureFlag()
        words.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let output = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                guard let check = DestinationGamutCheck.make(destinationICC: destinationICC) else {
                    failed.set()
                    return
                }
                var slice = [UInt8](repeating: 255, count: 256 * 256 * 4)
                for green in 0..<256 {
                    for blue in 0..<256 {
                        let offset = (green * 256 + blue) * 4
                        slice[offset + 1] = Self.inset(green)
                        slice[offset + 2] = Self.inset(blue)
                    }
                }
                for red in stride(from: worker, to: 256, by: workers) {
                    for offset in stride(from: 0, to: slice.count, by: 4) { slice[offset] = Self.inset(red) }
                    guard !failed.isSet,
                          let mask = check.outOfGamutMask(rgbx: slice, width: 256, height: 256) else {
                        failed.set()
                        return
                    }
                    let target = output + red * wordsPerRed
                    for index in 0..<(256 * 256) where mask[index] != 0 {
                        target[index >> 6] |= 1 << UInt64(index & 63)
                    }
                }
            }
        }
        guard !failed.isSet else { return nil }
        self.words = words
        hasOutOfGamutColors = words.contains { $0 != 0 }
    }

    /// ColorSync 는 같은 RGB gamut 의 수학적 경계(정확한 0/255)를 반올림 때문에 바깥으로 판정할 수 있다.
    /// 판정에 넣는 값만 1 LSB 안쪽으로 넣어 같은 프로파일끼리의 거짓 경고를 막는다.
    private static func inset(_ value: Int) -> UInt8 { UInt8(min(max(value, 1), 254)) }

    /// RGBA8 한 줄을 판정해 재현하지 못하는 화소만 빨간 경고로 채운다. 투명 화소는 사진이 아니라
    /// 판정하지 않는다. 돌려주는 값은 경고 화소 수.
    func markRow(_ source: UnsafePointer<UInt8>, width: Int, into overlay: UnsafeMutablePointer<UInt8>) -> Int {
        words.withUnsafeBufferPointer { words in
            var count = 0
            for x in 0..<width {
                let pixel = source + x * 4
                guard pixel[3] != 0 else { continue }
                let index = Int(pixel[0]) << 16 | Int(pixel[1]) << 8 | Int(pixel[2])
                guard words[index >> 6] >> UInt64(index & 63) & 1 != 0 else { continue }
                count += 1
                overlay[x * 4] = 255
                overlay[x * 4 + 3] = 166
            }
            return count
        }
    }

    private final class FailureFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
