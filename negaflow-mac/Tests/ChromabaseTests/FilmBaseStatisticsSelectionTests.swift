import XCTest
@testable import Chromabase

/// 부분 선택은 속도만 바꾼다. 끝까지 정렬했을 때와 값도, 고른 표본도 같아야 한다.
final class FilmBaseStatisticsSelectionTests: XCTestCase {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    private func arrays() -> [[Double]] {
        var generator = Generator(state: 0x51D3)
        var result: [[Double]] = [[0.4], [0.4, 0.1], [0.2, 0.2, 0.2]]
        for count in [16, 17, 18, 63, 64, 1000, 4097] {
            result.append((0..<count).map { _ in Double.random(in: 0...1, using: &generator) })
            result.append((0..<count).map { Double($0) })
            result.append((0..<count).map { Double(count - $0) })
            result.append(Array(repeating: 0.25, count: count))
            // 스캔 표본처럼 같은 값이 많이 겹치는 경우
            result.append((0..<count).map { _ in Double(Int.random(in: 0..<7, using: &generator)) / 7 })
            // 가운데가 솟은 배열은 한쪽으로만 줄어드는 갈래를 지난다.
            result.append((0..<count).map { Double(min($0, count - $0)) })
        }
        return result
    }

    func testMedianAndPercentileMatchAFullSort() {
        for values in arrays() {
            let sorted = values.sorted()
            let middle = sorted.count / 2
            let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
            XCTAssertEqual(FilmBaseStatistics.median(values).bitPattern, median.bitPattern)
            XCTAssertEqual(FilmBaseStatistics.upperMedian(values).bitPattern, sorted[middle].bitPattern)
            for fraction in [0, 0.02, 0.1, 0.5, 0.9, 0.995, 1] {
                let rank = max(0, min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction)))
                XCTAssertEqual(
                    FilmBaseStatistics.percentile(values, fraction).bitPattern, sorted[rank].bitPattern,
                    "count=\(values.count) fraction=\(fraction)")
            }
        }
    }

    func testEmptyInputIsZero() {
        XCTAssertEqual(FilmBaseStatistics.median([]), 0)
        XCTAssertEqual(FilmBaseStatistics.upperMedian([]), 0)
        XCTAssertEqual(FilmBaseStatistics.percentile([], 0.5), 0)
    }

    func testBrightestKeepsTheSamplesAStableSortWouldKeep() {
        for values in arrays() {
            // 파랑에 번호를 적어 밝기가 같은 표본끼리도 구별한다.
            let samples = values.enumerated().map { index, value in
                sample(luma: value, index: index)
            }
            let ordered = samples.enumerated().sorted {
                $0.element.luma == $1.element.luma ? $0.offset < $1.offset : $0.element.luma > $1.element.luma
            }
            for count in Set([0, 1, samples.count / 2, samples.count - 1, samples.count, samples.count + 3]) {
                let expected = ordered.prefix(count).map(\.offset).sorted()
                let actual = FilmBaseStatistics.brightest(samples, count: count).map(\.x)
                XCTAssertEqual(actual, expected, "count=\(count) of \(samples.count)")
            }
        }
    }

    private func sample(luma: Double, index: Int) -> FilmBaseSample {
        FilmBaseSample(x: index, y: 0, color: SIMD3(luma, luma, luma))
    }
}
