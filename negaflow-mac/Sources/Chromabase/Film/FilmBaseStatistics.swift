import Foundation

enum FilmBaseStatistics {
    struct Cluster {
        let rgb: SIMD3<Double>
        let retained: [FilmBaseSample]
    }

    static func coherentCluster(_ samples: [FilmBaseSample]) -> Cluster? {
        guard !samples.isEmpty else { return nil }
        let lumas = samples.map(\.luma)
        let medianLuma = median(lumas)
        let mad = median(lumas.map { abs($0 - medianLuma) })
        let tolerance = max(mad * 1.4826 * 3.0, 1e-4)
        let filtered = zip(samples, lumas)
            .filter { abs($0.1 - medianLuma) <= tolerance }
            .map(\.0)
        let retained = filtered.count >= max(4, samples.count / 4) ? filtered : samples
        return Cluster(
            rgb: SIMD3(
                median(retained.map { $0.color.x }),
                median(retained.map { $0.color.y }),
                median(retained.map { $0.color.z })
            ),
            retained: retained
        )
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        var values = values
        let midpoint = values.count / 2
        let upper = values.partitionToRank(midpoint)
        guard values.count.isMultiple(of: 2) else { return upper }
        // 고른 자리 앞에는 그보다 크지 않은 값만 남으므로, 그 가운데 가장 큰 값이 바로 앞 순위다.
        return (values[..<midpoint].max()! + upper) / 2
    }

    /// 짝수 개여도 평균하지 않는 가운데 값(`count / 2` 번째).
    static func upperMedian(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        var values = values
        return values.partitionToRank(values.count / 2)
    }

    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        var values = values
        return values.partitionToRank(max(0, min(values.count - 1, Int(Double(values.count - 1) * fraction))))
    }

    /// 가장 밝은 `count` 개. 밝기가 같으면 먼저 나온 것을 고른다(안정 정렬의 앞부분과 같은 표본).
    /// 뒤에서는 중앙값과 개수만 보므로 원래 순서대로 돌려준다.
    static func brightest(_ samples: [FilmBaseSample], count: Int) -> [FilmBaseSample] {
        guard count < samples.count else { return samples }
        guard count > 0 else { return [] }
        let lumas = samples.map(\.luma)
        var ranked = lumas
        let threshold = ranked.partitionToRank(samples.count - count)
        var ties = count - lumas.reduce(into: 0) { if $1 > threshold { $0 += 1 } }
        var selected: [FilmBaseSample] = []
        selected.reserveCapacity(count)
        for (sample, luma) in zip(samples, lumas) {
            if luma > threshold {
                selected.append(sample)
            } else if luma == threshold, ties > 0 {
                selected.append(sample)
                ties -= 1
            }
        }
        return selected
    }
}

private extension Array where Element == Double {
    /// 오름차순으로 정렬했을 때 `rank` 자리에 올 값을 그 자리에 놓는다. 앞에는 그보다 크지 않은 값,
    /// 뒤에는 작지 않은 값이 남는다. 값 하나를 꺼내려고 표본 수십만 개를 끝까지 정렬하지 않는다.
    mutating func partitionToRank(_ rank: Int) -> Double {
        withUnsafeMutableBufferPointer { values in
            var low = 0
            var high = values.count - 1
            // 한쪽으로만 줄어드는 배열이면 남은 구간을 그냥 정렬한다.
            var budget = 64
            while high - low > 16, budget > 0 {
                budget -= 1
                let middle = low + (high - low) / 2
                let a = values[low], b = values[middle], c = values[high]
                let pivot = Swift.max(Swift.min(a, b), Swift.min(Swift.max(a, b), c))
                guard !pivot.isNaN else { break }
                var left = low, right = high
                while left <= right {
                    while left < high, values[left] < pivot { left += 1 }
                    while right > low, values[right] > pivot { right -= 1 }
                    if left <= right {
                        values.swapAt(left, right)
                        left += 1
                        right -= 1
                    }
                }
                if rank <= right {
                    high = right
                } else if rank >= left {
                    low = left
                } else {
                    return values[rank]
                }
            }
            values[low...high].sort()
            return values[rank]
        }
    }
}
