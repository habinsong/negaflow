import Foundation

/// 상주 프레임 수 ↔ 메모리 예산 환산.
///
/// 한도는 "미리 잡아 두는 양"이 아니라 **상한**이다. 실제로 방문한 프레임만 버퍼를 갖고, 한도를
/// 넘으면 오래된 것부터 내려놓는다. 그래서 한도를 높인다고 곧바로 그만큼 쓰는 것은 아니지만,
/// 최악의 경우 상주량은 한도에 비례하므로 설치 메모리 기준으로 예산을 잡는다.
enum FrameCacheBudget {
    /// 프레임당 상주 추정치(MB). 24MP 원본 + 긴 변 3600px 현상 기준의 실무 근사값이다.
    ///  - cleaned raw: 원본 해상도 16bit RGBA 한 장(6000×4000 ≈ 183MB).
    ///  - developed: 현상본 + 변형-전 base + 정착 프록시 raw 등 파생 버퍼 합계.
    static let cleanedRawMegabytesPerFrame = 190.0
    static let developedMegabytesPerFrame = 170.0

    /// 앱 전체의 자동 상한이 설치 메모리에서 차지하는 비율. 맥은 GPU 버퍼도 같은 메모리에 들어가고,
    /// 현상 한 번의 작업 버퍼(최대 약 2.5GB)까지 이 안에 들어야 한다. 25%(16GB 에서 4GB)로는 그 몫을
    /// 빼고 나면 사진 캐시가 거의 남지 않는다.
    static let automaticMemoryFraction = 0.35
    /// 수동 모드에서 허용하는 상한 비율.
    static let manualMemoryFraction = 0.70

    /// 아직 재지 못했을 때 비워 둘 캐시 아닌 몫. 41장 실측(24GB 기계, 2026-12-23)에서 앱 자체가 약 1.2GB,
    /// 작업 버퍼가 TIFF·JPEG 는 1.3GB, 카메라 RAW 는 2.5GB 까지 갔다.
    static func expectedOverheadBytes(decodesCameraRAW: Bool) -> Int {
        (decodesCameraRAW ? 3_700 : 2_500) << 20
    }

    /// 미리 알 수 없는 증가분으로 비워 두는 몫. 작업 버퍼를 잰 최댓값만 비우면 그보다 조금 큰 사진에서
    /// 최대 242MB 넘었다(653장 중 3장). 윈도우 판 `unannounced_growth_bytes` 와 같다.
    static let unannouncedGrowthBytes = 256 << 20

    /// 어떤 설정에서도 내려가지 않는 최소 한도.
    static let minimumCleanedRaw = 2
    static let minimumDeveloped = 3
    /// 실용 상한. 한 세션에 이보다 많은 프레임을 되짚어 오갈 일은 사실상 없어 더 늘려도 효과가 없다.
    static let maximumCleanedRaw = 64
    static let maximumDeveloped = 128

    /// developed 는 cleaned raw 보다 자주 오가므로 자동 배분에서 두 배를 준다.
    static let developedPerCleanedRaw = 2

    /// 8GB 이하는 OS·앱 기본 사용량을 빼면 여유가 거의 없어 기존 보수값을 유지한다.
    static let conservativeMemoryCeilingBytes: UInt64 = 8 * 1_024 * 1_024 * 1_024

    static var physicalMemoryBytes: UInt64 { ProcessInfo.processInfo.physicalMemory }

    static func megabytes(_ bytes: UInt64) -> Double {
        Double(bytes) / (1_024 * 1_024)
    }

    /// 한도 한 "단위"(cleaned raw 1 + developed 2)의 메모리 비용(MB).
    private static var unitMegabytes: Double {
        cleanedRawMegabytesPerFrame + Double(developedPerCleanedRaw) * developedMegabytesPerFrame
    }

    /// 설치 메모리에 맞춘 자동 한도.
    static func automaticLimits(physicalMemoryBytes: UInt64) -> FrameCacheLimits {
        guard physicalMemoryBytes > conservativeMemoryCeilingBytes else {
            return FrameCacheLimits(cleanedRaw: minimumCleanedRaw, developed: minimumDeveloped)
        }
        return limits(
            forBudgetMegabytes: megabytes(physicalMemoryBytes)
                * automaticMemoryFraction
        )
    }

    /// 수동 모드 슬라이더의 상한(설치 메모리의 manualMemoryFraction).
    static func manualMaximumLimits(physicalMemoryBytes: UInt64) -> FrameCacheLimits {
        let budgeted = limits(
            forBudgetMegabytes: megabytes(physicalMemoryBytes) * manualMemoryFraction
        )
        // 자동값보다 낮은 상한은 의미가 없다(자동 → 수동 전환 시 값이 잘리는 것을 막는다).
        let automatic = automaticLimits(physicalMemoryBytes: physicalMemoryBytes)
        return FrameCacheLimits(
            cleanedRaw: max(budgeted.cleanedRaw, automatic.cleanedRaw),
            developed: max(budgeted.developed, automatic.developed)
        )
    }

    private static func limits(forBudgetMegabytes budget: Double) -> FrameCacheLimits {
        let units = max(1, Int((budget / unitMegabytes).rounded(.down)))
        return FrameCacheLimits(
            cleanedRaw: min(maximumCleanedRaw, max(minimumCleanedRaw, units)),
            developed: min(maximumDeveloped, max(minimumDeveloped, units * developedPerCleanedRaw))
        )
    }

    /// 이 한도에서 최악의 경우 상주하는 추정 메모리(MB).
    static func estimatedResidentMegabytes(_ limits: FrameCacheLimits) -> Double {
        Double(limits.cleanedRaw) * cleanedRawMegabytesPerFrame
            + Double(limits.developed) * developedMegabytesPerFrame
    }

    /// 장수 한도를 두 캐시가 실제로 쓸 수 있는 바이트로 옮긴다.
    ///
    /// 자동 한도는 앱 전체의 상한이다. 캐시가 아닌 몫(`overheadBytes`)을 뺀 나머지를 캐시가 나눠 쓴다.
    /// 수동 한도는 고른 장수가 곧 캐시의 크기다. 윈도우 판 `frame_cache_budget.cpp` 와 같은 식이고
    /// 비율만 다르다(윈도우는 GPU 메모리 한도가 따로 있다).
    static func byteLimits(
        _ limits: FrameCacheLimits,
        isAutomatic: Bool,
        overheadBytes: Int,
        physicalMemoryBytes: UInt64
    ) -> FrameCacheByteLimits {
        let bytesPerMegabyte = 1_024.0 * 1_024.0
        guard isAutomatic, physicalMemoryBytes > conservativeMemoryCeilingBytes else {
            return FrameCacheByteLimits(
                cleanedRaw: Int(Double(limits.cleanedRaw) * cleanedRawMegabytesPerFrame * bytesPerMegabyte),
                developed: Int(Double(limits.developed) * developedMegabytesPerFrame * bytesPerMegabyte)
            )
        }
        let floor = estimatedResidentMegabytes(
            FrameCacheLimits(cleanedRaw: minimumCleanedRaw, developed: minimumDeveloped)
        )
        let ceiling = megabytes(physicalMemoryBytes) * automaticMemoryFraction
        let outsideCaches = Double(overheadBytes + unannouncedGrowthBytes) / bytesPerMegabyte
        let budget = max(floor, ceiling - outsideCaches) * bytesPerMegabyte
        let cleanedRaw = budget * cleanedRawMegabytesPerFrame / unitMegabytes
        return FrameCacheByteLimits(cleanedRaw: Int(cleanedRaw), developed: Int(budget - cleanedRaw))
    }

    /// 설치 메모리 대비 비율(0~1).
    static func residentMemoryFraction(
        _ limits: FrameCacheLimits,
        physicalMemoryBytes: UInt64
    ) -> Double {
        let total = megabytes(physicalMemoryBytes)
        guard total > 0 else { return 0 }
        return estimatedResidentMegabytes(limits) / total
    }
}
