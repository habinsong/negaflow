import CryptoKit
import Foundation
import ScannerKit

/// 원본 파일의 세대 식별값. inode·크기·수정 시각으로 만든다.
///
/// 장치 번호(st_dev)는 넣지 않는다. 마운트할 때 매기는 번호라 재부팅하면 바뀌고(`NSURLVolumeIdentifierKey`
/// 도 "Not persistent across system restarts"), 그때마다 같은 원본을 바뀐 것으로 보고 제거본을 다시
/// 만들고 검토 표시를 지웠다. ctime 도 넣지 않는다. iCloud 업로드·태그·백업이 확장 속성만 바꿔도 바뀐다.
extension DefectSourceIdentity {
    /// `bound` 는 recipe 에 이미 묶인 값이다. 예전 형식으로 묶였어도 파일이 그대로면 그 값을 돌려준다.
    static func current(
        of observation: CaptureFileObservation,
        bound: DefectSourceIdentity?
    ) throws -> DefectSourceIdentity {
        let generation = [
            "\(observation.inode)", "\(observation.byteCount)",
            "\(observation.modifiedSeconds).\(observation.modifiedNanoseconds)",
        ].joined(separator: "/")
        let current = try DefectSourceIdentity(
            byteCount: observation.byteCount,
            sha256: SHA256.hash(data: Data(generation.utf8)).map { String(format: "%02x", $0) }.joined()
        )
        guard let bound, bound != current, bound.byteCount == observation.byteCount,
              bound.matchesRecordedDevice(generation: generation, observation: observation) else { return current }
        return bound
    }

    /// 1.2.8 까지는 장치 번호를, 1.1.7 까지는 ctime 까지 함께 묶었다. 묶던 때의 장치 번호는 기록에
    /// 없으므로 같은 종류의 장치 번호를 차례로 넣어 본다. 나머지 성분이 하나라도 다르면 맞지 않는다.
    private func matchesRecordedDevice(generation: String, observation: CaptureFileObservation) -> Bool {
        let withChangeTime = "\(generation)/\(observation.changedSeconds).\(observation.changedNanoseconds)"
        let family = observation.device & ~Self.deviceMinorMask
        let minors = 0..<Self.recordedDeviceMinorLimit
        return ([observation.device] + minors.lazy.map { family | $0 }).contains { device in
            [generation, withChangeTime].contains { suffix in
                SHA256.hash(data: Data("\(device)/\(suffix)".utf8)).elementsEqual(digestBytes)
            }
        }
    }

    private var digestBytes: [UInt8] {
        let digits = Array(sha256.utf8).map { $0 < 58 ? $0 - 48 : $0 - 87 }
        return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
    }

    private static let deviceMinorMask: UInt64 = 0xFF_FFFF
    private static let recordedDeviceMinorLimit: UInt64 = 1024
}
