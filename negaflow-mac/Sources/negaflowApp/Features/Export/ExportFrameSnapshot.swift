import Foundation
import CoreGraphics
import ScannerKit
import Chromabase

struct ExportFrameSnapshot: @unchecked Sendable {
    let rawScanURL: URL
    /// Snapshot 생성 전에 계산한 원본 byte identity. 모든 decode와 산출물은 이 세대에 묶인다.
    let sourceIdentity: RenderManifest.SourceIdentity
    // raw 입력 출처(로더 분기). 기본은 스캐너 TIFF.
    var sourceKind: FrameSource = .scannerTIFF
    // 결함 제거된 raw(메모리 CGImage). 있으면 이걸 입력으로 써서 결함 제거가 export에도 반영된다.
    let preloadedRaw: CGImage?
    // 메모리 적재본이 없을 때의 디스크 백킹(결함 제거된 raw TIFF).
    let cleanedRawURL: URL?
    /// 활성 결함 recipe가 있어 source raw로의 fallback을 허용할 수 없는 snapshot.
    let requiresCleanedRaw: Bool
    let outputURL: URL
    let format: ExportFormat
    let filmType: FilmType
    let params: DevelopParameters
    let baseMode: DevelopParameters.BaseMode
    let manualBaseRGB: SIMD3<Double>?
    let cachedBase: FilmBase?
    let scannerMake: String?
    let scannerDeviceModel: String?
    let scannerModel: String?
    let resolutionDPI: Int?
    let sourceBitDepth: Int?
    let sourcePixelSize: CGSize?
    let backendUsed: String?
    let presetName: String?
    let scannerProfileID: String?
    let cropRect: SIMD4<Double>?
    let virtualCopy: Sidecar.VirtualCopyInfo?
    let rating: Int
    let pickState: FramePickState
    let developHistory: [DevelopHistoryEntry]
    let developSnapshots: [Sidecar.DevelopSnapshotRecord]
    let sourceDate: Date?
    let metadataDate: Date
    let appVersion: String
    let rendererVersion: String
    let writeSidecar: Bool
    let writeMainFlatMaster: Bool
    let writeOriginalRaw: Bool
    let exportOptions: ExportOptions
    /// PRINT 산출물에만 쓰는 exact printer-class ICC. working image에는 적용하지 않는다.
    let printerOutputProfile: ICCOutputProfileSnapshot?
    let printComposition: PrintCompositionSettings?
    let exportRecipeIdentity: ExportRecipeIdentity?
    let appMetadataOverlay: AppMetadataOverlay?
    let sourceMetadataSHA256: String?
    let cleanedRawFrameID: UUID?
    let cleanedRawIdentity: DefectRecipeIdentity?
    /// `sourceIdentity` 를 계산한 시점의 원본 stat identity(dev/inode/size/mtime/ctime).
    /// standard 검증에서 "그 뒤로 바뀌지 않았다"를 전체 재해시 없이 판정하는 기준점이다.
    var sourceFileIdentity: ExportSourceFileIdentity?
    var verificationLevel: ExportVerificationLevel = .default
    /// 인화 워터마크의 블러 바탕·히스토그램에 쓸 필름스트립 썸네일(지금 레시피와 같을 때만).
    var watermarkReference: CGImage?
}

extension ExportFrameSnapshot {
    /// 화면의 정착 패스와 같은 입력·같은 베이스 조건. 베이스를 아직 재지 않은 사진에만 쓴다.
    var settledDevelopSnapshot: DevelopFrameSnapshot {
        var settled = params
        settled.filmType = filmType
        settled.baseEstimationMode = baseMode
        settled.manualBaseRGB = manualBaseRGB
        return DevelopFrameSnapshot(
            rawScanURL: rawScanURL,
            sourceKind: sourceKind,
            preloadedRaw: preloadedRaw,
            cleanedRawURL: cleanedRawURL,
            filmType: filmType,
            params: settled,
            preset: nil,
            imageTransform: params.imageTransform,
            cachedBase: nil,
            baseKey: FilmBaseCacheKey(
                filmType: filmType, mode: baseMode, manualBaseRGB: manualBaseRGB,
                filmStockDminID: params.filmStockDminID, lightSourceProfileID: params.lightSourceProfileID,
                imageTransform: params.imageTransform),
            needsRawPreview: false, needsNeutralPreview: false, needsDebugPreviews: false,
            needsThumbnail: false,
            cleanedRawFrameID: cleanedRawFrameID,
            cleanedRawIdentity: cleanedRawIdentity,
            requiresCleanedRaw: requiresCleanedRaw
        )
    }
}

struct ExportFrameResult: @unchecked Sendable {
    let commitTransactionID: UUID
    let base: FilmBase?
    let mainFlatMasterURL: URL?
    let originalRawURL: URL?
    let artifactURLs: [URL]
}
