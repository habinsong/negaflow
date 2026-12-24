import Chromabase
import CoreGraphics
import Foundation
import XCTest
@testable import negaflowApp

/// 장수 대신 실제 크기로 거는 메모리 캐시 한도.
@MainActor
final class FrameCacheByteLimitTests: XCTestCase {
    func testAutomaticLimitsLeaveRoomForMemoryOutsideTheCaches() {
        let memory: UInt64 = 24 << 30
        let limits = FrameCacheBudget.automaticLimits(physicalMemoryBytes: memory)
        let whole = FrameCacheBudget.byteLimits(
            limits, isAutomatic: true, overheadBytes: 0, physicalMemoryBytes: memory
        )
        let shared = FrameCacheBudget.byteLimits(
            limits, isAutomatic: true, overheadBytes: 1 << 30, physicalMemoryBytes: memory
        )
        let crowded = FrameCacheBudget.byteLimits(
            limits, isAutomatic: true, overheadBytes: 100 << 30, physicalMemoryBytes: memory
        )

        XCTAssertEqual(
            Double(whole.cleanedRaw + whole.developed + FrameCacheBudget.unannouncedGrowthBytes),
            Double(memory) * FrameCacheBudget.automaticMemoryFraction,
            accuracy: 4
        )
        XCTAssertEqual(
            whole.cleanedRaw + whole.developed - shared.cleanedRaw - shared.developed, 1 << 30, accuracy: 4
        )
        XCTAssertGreaterThan(crowded.cleanedRaw, 0)
        XCTAssertGreaterThan(crowded.developed, 0)
    }

    func testManualLimitsFollowTheChosenFrameCounts() {
        let bytes = FrameCacheBudget.byteLimits(
            FrameCacheLimits(cleanedRaw: 4, developed: 10),
            isAutomatic: false, overheadBytes: 50 << 30, physicalMemoryBytes: 24 << 30
        )

        XCTAssertEqual(bytes.cleanedRaw, 4 * 190 << 20)
        XCTAssertEqual(bytes.developed, 10 * 170 << 20)
    }

    func testOversizedCleanedRawIsSlimmedOldestFirstBeforeEviction() {
        let manager = FrameCacheManager(maxResidentCleanedRaw: 8)
        let frames = (1...4).map(Self.makeFrame)
        frames.forEach { manager.markCleanedRawResident($0, frames: frames) { _ in } }
        let ids = frames.map(\.id)
        var bytes = Dictionary(uniqueKeysWithValues: ids.map { ($0, 100) })
        var evicted: [UUID] = []
        func trim(to limit: Int) {
            manager.trimCleanedRaw(
                toBytes: limit, protecting: [ids[1]], bytes: { bytes[$0] ?? 0 },
                slim: { bytes[$0] = min(bytes[$0] ?? 0, 40) },
                evict: { evicted.append($0); bytes[$0] = 0 }
            )
        }

        trim(to: 400)
        XCTAssertEqual(bytes[ids[0]], 100)
        trim(to: 350)
        XCTAssertEqual(ids.map { bytes[$0] }, [40, 100, 100, 100])
        XCTAssertTrue(evicted.isEmpty)
        trim(to: 0)
        XCTAssertEqual(evicted, [ids[0], ids[2]], "보는 사진과 방금 등록한 사진은 남는다")
        XCTAssertEqual(manager.residentCleanedRawIDs, [ids[1], ids[3]])
    }

    func testOversizedDevelopedBuffersAreEvictedOldestFirst() {
        let manager = FrameCacheManager(maxResidentDeveloped: 8)
        let frames = (1...3).map(Self.makeFrame)
        frames.forEach { manager.markDevelopedResident($0, selectedFrameID: nil, frames: frames) { _ in } }
        var evicted: [UUID] = []

        manager.trimDeveloped(
            toBytes: 200, protecting: [], bytes: { _ in 100 }, evict: { evicted.append($0) }
        )

        XCTAssertEqual(evicted, [frames[0].id])
        XCTAssertEqual(manager.residentDevelopedIDs, [frames[1].id, frames[2].id])
    }

    func testFrameBytesCountSharedImagesOnceAndIncludeInfraredMasks() throws {
        let frame = Self.makeFrame(1)
        let image = try XCTUnwrap(Self.makeImage(width: 64, height: 32))
        frame.cachedDevelopedBase = image
        frame.cachedThumbnailBase = image
        XCTAssertEqual(FrameResidentBytes.developed(frame), image.bytesPerRow * 32)

        frame.cleanedRawImage = image
        frame.defectEdits = [Self.makeInfraredEdit(maskBytes: 4_096, attenuationBytes: 2_048)]
        XCTAssertEqual(FrameResidentBytes.cleanedRaw(frame), image.bytesPerRow * 32 + 6_144)
    }

    func testOnlyTheFrameOnScreenKeepsItsCompositingCanvas() throws {
        let model = AppModel()
        let frames = (1...2).map(Self.makeFrame)
        model.frames = frames
        let image = try XCTUnwrap(Self.makeImage(width: 8, height: 8))
        for frame in frames {
            frame.cleanedRawImage = image
            frame.cleanedRawCanvas = CleanedRawCanvas(width: 8, height: 8)
            model.cleanedRawResidentInsert(frame)
        }

        model.selectedFrameID = frames[0].id
        XCTAssertNotNil(frames[0].cleanedRawCanvas)
        XCTAssertNil(frames[1].cleanedRawCanvas)
        model.selectedFrameID = frames[1].id
        XCTAssertNil(frames[0].cleanedRawCanvas)

        XCTAssertTrue(frames.allSatisfy { $0.cleanedRawImage != nil })
    }

    /// 작업 버퍼가 가장 컸던 순간을 60초(일한 시간) 동안 기억한다.
    func testOverheadKeepsTheLargestWorkingPeak() {
        let probe = Probe(footprint: 5_000, time: 100)
        let overhead = ProcessMemoryOverhead(footprint: { probe.footprint }, now: { probe.time })
        overhead.sample()
        XCTAssertEqual(overhead.bytes, 0, "캐시 크기를 모르면 재지 않는다")

        overhead.noteCacheBytes(1_000)
        overhead.sample()
        probe.footprint = 2_500
        overhead.sample()
        XCTAssertEqual(overhead.bytes, 4_000)
        for _ in 0..<59 { probe.time += 1; overhead.sample() }
        XCTAssertEqual(overhead.bytes, 4_000)
        probe.time += 1
        overhead.sample()
        XCTAssertEqual(overhead.bytes, 1_500)
        probe.time += 3_600
        overhead.sample()
        XCTAssertEqual(overhead.bytes, 1_500, "쉰 시간은 세지 않는다")
    }

    /// 방금 내려놓은 사진의 메모리가 아직 돌아오지 않았을 때 그것을 작업 버퍼로 읽으면, 비울수록 한도가
    /// 줄어 캐시가 계속 비워진다.
    func testOverheadDoesNotCountBuffersBeingReleased() {
        let probe = Probe(footprint: 5_000, time: 100)
        let overhead = ProcessMemoryOverhead(footprint: { probe.footprint }, now: { probe.time })
        overhead.noteCacheBytes(4_000)
        probe.time += 1
        overhead.noteCacheBytes(1_000)
        overhead.sample()
        XCTAssertEqual(overhead.bytes, 1_000)
        probe.time += 0.3
        probe.footprint = 2_200
        overhead.sample()
        XCTAssertEqual(overhead.bytes, 1_200)
    }

    private final class Probe: @unchecked Sendable {
        var footprint: Int
        var time: TimeInterval
        init(footprint: Int, time: TimeInterval) { self.footprint = footprint; self.time = time }
    }

    private static func makeFrame(_ index: Int) -> ScanFrame {
        ScanFrame(
            scanIndex: index,
            rawScanURL: URL(fileURLWithPath: "/tmp/negaflow-cache-bytes-\(index).tif"),
            filmType: .colorNegative
        )
    }

    private static func makeImage(width: Int, height: Int) -> CGImage? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage()
    }

    private static func makeInfraredEdit(maskBytes: Int, attenuationBytes: Int) -> DefectEditItem {
        DefectEditItem(
            edit: .infrared(clusters: [InfraredDefectRemoval.Cluster(
                roiYup: CGRect(x: 0, y: 0, width: 32, height: 32),
                maskRGBA8: Data(count: maskBytes), attenuationR16: Data(count: attenuationBytes),
                width: 32, height: 32
            )]),
            label: .infrared(count: 1), summaryKind: .brush, preview: [], baseSize: nil
        )
    }
}
