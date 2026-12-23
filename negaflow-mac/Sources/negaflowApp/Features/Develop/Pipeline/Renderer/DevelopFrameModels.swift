import SwiftUI
import ScannerKit
import Chromabase
import CoreImage
import AppKit
import Metal

struct DevelopFrameSnapshot: @unchecked Sendable {
    let rawScanURL: URL
    // raw 입력 출처(로더 분기). 기본은 스캐너 TIFF.
    var sourceKind: FrameSource = .scannerTIFF
    // 결함 제거된 raw(메모리 CGImage). 있으면 이걸 입력으로 써서 원본 TIFF를 재디코딩하지 않는다.
    let preloadedRaw: CGImage?
    var preloadedPreviewRaw: DevelopFramePreviewRaw? = nil
    // 요청 치수의 프록시 캐시가 없을 때 GPU 다운스케일 소스로 쓸 정착(풀) raw 프록시.
    // 거대한 원본 TIFF를 디스크에서 다시 썸네일 디코딩하는 것보다 훨씬 빠르다.
    var preloadedFullPreviewRaw: DevelopFramePreviewRaw? = nil
    // 메모리 적재본이 없을 때의 디스크 백킹(결함 제거된 raw TIFF). 그래도 결함 제거가 유지된다.
    let cleanedRawURL: URL?
    let filmType: FilmType
    var params: DevelopParameters
    let preset: LookPreset?
    let imageTransform: ImageTransform
    var cachedBase: FilmBase?
    let baseKey: FilmBaseCacheKey
    /// 이전 현상에서 이미 잰 장면 측정. 비어 있으면 이번 렌더가 재서 결과로 돌려준다.
    var cachedSceneMeasurements: DevelopSceneMeasurements = DevelopSceneMeasurements()
    let needsRawPreview: Bool
    let needsNeutralPreview: Bool
    var needsMainPreview: Bool = false
    let needsDebugPreviews: Bool
    var softProof: SoftProofSettings = .disabled
    var softProofRevision: UInt64 = 0
    var destinationGamutWarningEnabled: Bool = false
    var clippingOverlayEnabled: Bool = false
    var needsPixelSamplerBase: Bool = false
    /// 프레임에 채널 밀도 범위 모양이 아직 없다 — 이번 렌더가 한 번 재서 돌려준다(롤 교정의 재료).
    var needsRangeShape: Bool = false
    // 현상 프록시 긴 변 상한. 인터랙티브(드래그 중) 패스는 작게, 정착(settle) 패스는 풀해상도로.
    var proxyMaxDimension: CGFloat = DevelopFrameRenderer.fullMaxDimension
    // 썸네일만 생성(인터랙티브 패스에서 부가 비용 없이 스트립용 썸네일 확보).
    var needsThumbnail: Bool = true
    /// 제품 runtime은 아래 세 값을 함께 채운다. legacy 단위 테스트 snapshot은 nil/false 기본값으로
    /// 기존 source fallback 계약을 유지한다.
    var cleanedRawFrameID: UUID? = nil
    var cleanedRawIdentity: DefectRecipeIdentity? = nil
    var requiresCleanedRaw: Bool = false
    var inputGammaPreviewSource: InputGammaPreviewSource? = nil
    var inputPreviewSession: ImagePreviewSession? = nil
    var isInputGammaPreview: Bool = false
    var inputGammaPreviewDefects: [DefectEditItem] = []
    var inputGammaMeasurementKey: InputGammaPreviewMeasurements.Key? = nil
    var inputGammaPreviewSessionRevision: UInt64 = 0
}

struct DevelopFrameRenderResult: @unchecked Sendable {
    let base: FilmBase?
    let rawPreview: CGImage?
    let rawBase: CGImage?          // 변형 전 raw proxy (fast 회전/크롭용 캐시)
    let neutralPreview: CGImage?   // 무보정 현상본 (Before 비교용)
    let neutralBase: CGImage?      // 변형 전 무보정 현상본 (fast 회전/크롭용 캐시)
    let mainPreview: CGImage?      // 현재 조정에서 현상 타깃만 MAIN으로 적용한 비교본
    let mainBase: CGImage?         // 변형 전 MAIN 비교본
    let developed: CGImage
    let developedBase: CGImage     // 변형 전 현상 결과 (fast 회전/크롭용 캐시)
    let workingBase: CGImage?      // 변형 전, soft-proof 미적용 sampler 전용 캐시
    let clippingOverlay: CGImage?
    let clippingOverlayBase: CGImage?
    let destinationGamutOverlay: CGImage?
    let destinationGamutOverlayBase: CGImage?
    let thumbnailBase: CGImage?    // 변형 전·soft-proof 미적용 경량 썸네일 캐시
    let thumbnail: CGImage?        // 필름스트립용 경량 썸네일(긴 변 ~360px)
    let debugPreviews: [DevelopDebugPreview]
    let previewRaw: DevelopFramePreviewRaw?
    /// 이번 렌더가 실제로 쓴 장면 측정(재사용분 + 새로 잰 분). 프레임이 보관했다가 다음
    /// 현상에 돌려준다.
    let sceneMeasurements: DevelopSceneMeasurements
    /// `needsRangeShape` 를 요청했고 측정이 성립했을 때만 채워진다.
    var rangeShape: SIMD3<Double>? = nil
    /// 이번 렌더가 모양 측정을 실제로 시도했다(베이스가 있어 잴 수 있었다). 성립 여부와 무관하다.
    var rangeShapeAttempted: Bool = false
    /// 베이스를 정착 입력보다 작은 화상에서 쟀다. 정착 렌더가 다시 재고, 이 값은 그때까지만 쓴다.
    var baseIsProvisional: Bool = false
}

struct DevelopFrameFastPreviewResult: @unchecked Sendable {
    let preview: CGImage
    let thumbnail: CGImage?
    let previewRaw: DevelopFramePreviewRaw?
}

struct DevelopFramePreviewRaw: @unchecked Sendable {
    let image: CGImage
    let usesLinearSRGB: Bool
}

struct DevelopDebugPreview: @unchecked Sendable {
    let stage: DevelopDebugStage
    let image: CGImage
    let metrics: DevelopDebugMetrics?
}

enum DevelopFrameRenderError: Error {
    case loadFailed
    case rawPreviewFailed
    case developedFailed
    /// 결함 제거 레이어는 붙었는데 cleaned raw 픽셀이 아직 없다 — 실패가 아니라 **아직**이다.
    /// 원본으로 폴백하면 방금 지운 결함이 잠깐 되살아나 보이므로 이 패스는 건너뛰고,
    /// 빌드가 커밋될 때 발행되는 현상이 화면을 채운다(AppModel+CleanedRawBuildTask).
    case cleanedRawPending
}
