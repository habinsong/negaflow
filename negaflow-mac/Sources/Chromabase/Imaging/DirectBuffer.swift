import Darwin

/// 화상 한 장 크기의 버퍼를 `malloc` 을 거치지 않고 시스템에서 바로 받는다.
///
/// macOS 의 `malloc` 은 해제한 큰 블록을 다시 쓰려고 들고 있고, 그 크기는 앱이 쓰는 메모리로 계속
/// 잡힌다(사진을 넘기며 2.5GB 까지 쌓였다). 작은 버퍼는 그대로 `malloc` 이 빠르다.
public enum DirectBuffer {
    static let minimumMappedBytes = 1 << 20

    public static func allocate(_ byteCount: Int) -> UnsafeMutableRawPointer? {
        guard byteCount >= minimumMappedBytes else { return malloc(byteCount) }
        let pointer = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        return pointer == MAP_FAILED ? nil : pointer
    }

    /// `byteCount` 는 `allocate` 에 준 값과 같아야 한다.
    public static func deallocate(_ pointer: UnsafeMutableRawPointer, byteCount: Int) {
        if byteCount >= minimumMappedBytes {
            munmap(pointer, byteCount)
        } else {
            free(pointer)
        }
    }
}
