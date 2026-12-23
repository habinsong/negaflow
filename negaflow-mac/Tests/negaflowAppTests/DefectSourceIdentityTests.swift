import CryptoKit
import Foundation
import ScannerKit
import XCTest
@testable import negaflowApp

/// 원본 식별값은 내용이 바뀐 원본만 가려내야 한다. iCloud·태그·백업이 확장 속성만 바꿔도
/// ctime 이 바뀌는데, 그때마다 결함 제거를 처음부터 다시 만들고 검토 표시를 지우면 안 된다.
final class DefectSourceIdentityTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "negaflow-source-identity-\(UUID().uuidString)",
        isDirectory: true
    )

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testMetadataOnlyChangeKeepsIdentityAndContentChangeDoesNot() throws {
        let url = root.appendingPathComponent("frame.tiff")
        try Data(repeating: 7, count: 64).write(to: url)
        let original = try AppModel.defectSourceIdentity(for: url)

        let ctimeBefore = try CaptureFileObservation.capture(for: url).changedNanoseconds
        try changeMetadataOnly(url)
        XCTAssertNotEqual(try CaptureFileObservation.capture(for: url).changedNanoseconds, ctimeBefore)
        XCTAssertEqual(try AppModel.defectSourceIdentity(for: url), original)

        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        XCTAssertNotEqual(try AppModel.defectSourceIdentity(for: url), original)
    }

    /// 1.1.7 까지는 ctime 까지 넣어 묶었다. 그 뒤로 원본이 그대로면 형식이 바뀌었다는 이유만으로
    /// 다시 만들지 않고, 원본이 달라졌으면 새 형식으로 다시 묶는다.
    func testLegacyBindingIsKeptOnlyWhileTheFileIsUntouched() throws {
        let url = root.appendingPathComponent("legacy.tiff")
        try Data(repeating: 3, count: 64).write(to: url)
        let legacy = try legacyIdentity(for: url)

        XCTAssertEqual(try AppModel.defectSourceIdentity(for: url, bound: legacy), legacy)

        try changeMetadataOnly(url)
        let rebound = try AppModel.defectSourceIdentity(for: url, bound: legacy)
        XCTAssertNotEqual(rebound, legacy)
        XCTAssertEqual(rebound, try AppModel.defectSourceIdentity(for: url))
    }

    /// 1.2.8 까지는 장치 번호도 넣어 묶었다. 재부팅하면 번호가 바뀌는데, 그때 같은 원본을 바뀐 것으로 보면
    /// 제거본을 다시 만들고 검토 표시를 지운다.
    func testRecordBoundBeforeRebootStillMatchesTheSameFile() throws {
        let url = root.appendingPathComponent("rebooted.tiff")
        try Data(repeating: 5, count: 64).write(to: url)
        let device = try CaptureFileObservation.capture(for: url).device
        let earlier = (device & ~0xFF_FFFF) | ((device & 0xFF_FFFF) ^ 0x1C)

        for includesChangeTime in [false, true] {
            let recorded = try legacyIdentity(for: url, device: earlier, includesChangeTime: includesChangeTime)
            XCTAssertEqual(try AppModel.defectSourceIdentity(for: url, bound: recorded), recorded)
        }

        let recorded = try legacyIdentity(for: url, device: earlier, includesChangeTime: false)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        XCTAssertNotEqual(try AppModel.defectSourceIdentity(for: url, bound: recorded), recorded)
    }

    func testIdentityDoesNotDependOnTheDeviceNumber() throws {
        let url = root.appendingPathComponent("device.tiff")
        try Data(repeating: 9, count: 64).write(to: url)
        let now = try CaptureFileObservation.capture(for: url)
        let afterReboot = try CaptureFileObservation(
            originalURL: url, device: now.device ^ 0x1C, inode: now.inode, byteCount: now.byteCount,
            modifiedSeconds: now.modifiedSeconds, modifiedNanoseconds: now.modifiedNanoseconds,
            changedSeconds: now.changedSeconds, changedNanoseconds: now.changedNanoseconds
        )
        XCTAssertEqual(
            try DefectSourceIdentity.current(of: afterReboot, bound: nil),
            try DefectSourceIdentity.current(of: now, bound: nil)
        )
    }

    private func changeMetadataOnly(_ url: URL) throws {
        let permissions = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        )
        // 같은 나노초 안에 바뀌면 ctime 이 그대로일 수 있다.
        Thread.sleep(forTimeInterval: 0.01)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: permissions.int16Value ^ 0o040)],
            ofItemAtPath: url.path
        )
    }

    private func legacyIdentity(
        for url: URL,
        device: UInt64? = nil,
        includesChangeTime: Bool = true
    ) throws -> DefectSourceIdentity {
        let observation = try CaptureFileObservation.capture(for: url)
        var components = [
            "\(device ?? observation.device)", "\(observation.inode)", "\(observation.byteCount)",
            "\(observation.modifiedSeconds).\(observation.modifiedNanoseconds)",
        ]
        if includesChangeTime {
            components.append("\(observation.changedSeconds).\(observation.changedNanoseconds)")
        }
        let digest = SHA256.hash(data: Data(components.joined(separator: "/").utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return try DefectSourceIdentity(byteCount: observation.byteCount, sha256: digest)
    }
}
