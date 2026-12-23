import Chromabase
import CoreGraphics
import CoreImage
import XCTest
@testable import negaflowApp

/// 적외선 묶음은 나눠서 함께 계산한다. 하나씩 계산한 것과 순서·자리·화소가 모두 같아야 한다.
final class InfraredClusterPatchesTests: XCTestCase {
    private let width = 480, height = 360

    func testTogetherMatchesOneByOne() throws {
        let base = try gradient()
        // 겹치는 묶음, 완전히 막힌 심이 있는 묶음, 감쇠가 없는 예전 기록을 함께 넣는다.
        let clusters = (0..<24).map { index in
            cluster(x: 10 + (index % 6) * 70, y: 10 + (index / 6) * 80, size: 90,
                    blocked: index % 3 == 0, recordsAttenuation: index % 5 != 0)
        }
        let together = try XCTUnwrap(infraredClusterPatches(clusters, base: base) { false })
        XCTAssertEqual(together.count, clusters.count)
        for (index, cluster) in clusters.enumerated() {
            let alone = try XCTUnwrap(infraredClusterPatches([cluster], base: base) { false }?.first)
            XCTAssertEqual(together[index].rect, alone.rect, "\(index)")
            XCTAssertEqual(together[index].image.dataProvider?.data, alone.image.dataProvider?.data, "\(index)")
        }
    }

    func testCancellationAndBrokenClusterReturnNothing() throws {
        let base = try gradient()
        let good = cluster(x: 20, y: 20, size: 60, blocked: false, recordsAttenuation: true)
        XCTAssertNil(infraredClusterPatches([good], base: base) { true })
        let outside = cluster(x: width - 10, y: 20, size: 60, blocked: false, recordsAttenuation: true)
        XCTAssertNil(infraredClusterPatches([good, outside, good], base: base) { false })
    }

    private func cluster(
        x: Int, y: Int, size: Int, blocked: Bool, recordsAttenuation: Bool
    ) -> InfraredDefectRemoval.Cluster {
        var mask = [UInt8](repeating: 0, count: size * size * 4)
        var attenuation = [UInt16](repeating: 0, count: size * size)
        for row in 0..<size {
            for column in 0..<size {
                let distance = hypot(Double(column - size / 2), Double(row - size / 2))
                guard distance < 14 else { continue }
                attenuation[row * size + column] = UInt16((1 - distance / 14) * 40_000)
                guard (blocked || !recordsAttenuation), distance < 4 else { continue }
                for channel in 0..<4 { mask[(row * size + column) * 4 + channel] = 255 }
            }
        }
        return InfraredDefectRemoval.Cluster(
            roiYup: CGRect(x: x, y: y, width: size, height: size),
            maskRGBA8: Data(mask),
            attenuationR16: recordsAttenuation ? attenuation.withUnsafeBytes { Data($0) } : nil,
            width: size, height: size
        )
    }

    private func gradient() throws -> CIImage {
        var pixels = [UInt16](repeating: 65_535, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let grain = (column &* 7919 &+ row &* 104_729) % 900
                pixels[offset] = UInt16(9_000 + column * 60 + grain)
                pixels[offset + 1] = UInt16(7_000 + row * 70 + grain)
                pixels[offset + 2] = UInt16(5_000 + (column + row) * 30 + grain)
            }
        }
        return CIImage(
            bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: width * 8,
            size: CGSize(width: width, height: height), format: .RGBA16, colorSpace: linearColorSpace
        )
    }
}
