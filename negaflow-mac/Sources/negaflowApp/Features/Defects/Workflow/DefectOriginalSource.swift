import Chromabase
import CoreGraphics
import CoreImage
import Foundation

/// 제거본의 바탕이 되는 원본 디코드 조건. 현상 입력과 같은 로더·감마·RAW 해석을 쓴다 — 다르면
/// 제거본이 현상 입력과 다른 그림이 된다.
struct DefectOriginalSource: Equatable, @unchecked Sendable {
    let url: URL
    let sourceKind: FrameSource
    let inputGamma: InputGammaInterpretation
    let rawRendering: ImageLoader.RAWRendering
    let gammaPreviewSource: InputGammaPreviewSource?

    @MainActor
    init(_ frame: ScanFrame) {
        url = frame.rawScanURL
        sourceKind = frame.sourceKind
        inputGamma = frame.params.inputGamma
        rawRendering = .forDigitalSource(frame.params.isDigitalSource, filmType: frame.filmType)
        gammaPreviewSource = frame.inputGammaPreviewSource
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url && lhs.sourceKind == rhs.sourceKind && lhs.inputGamma == rhs.inputGamma
            && lhs.rawRendering == rhs.rawRendering && lhs.gammaPreviewSource === rhs.gammaPreviewSource
    }

    /// 원본을 풀해상도 16bit linear 로 굳힌다. 취소되었거나 읽지 못하면 nil.
    func decode() -> CGImage? {
        autoreleasepool {
            let engine = ChromabaseEngine()
            let image: CIImage?
            if let gammaPreviewSource, gammaPreviewSource.matches(url) {
                image = try? gammaPreviewSource.image(gamma: inputGamma, maxDimension: 0,
                                                      applyOrientation: sourceKind == .importedFile)
            } else {
                // 가져온 파일은 develop 과 동일 로더(방향·색 일치). 스캐너 TIFF는 기존 경로.
                image = sourceKind == .importedFile
                    ? engine.loadImportedImage(url, rawRendering: rawRendering, inputGamma: inputGamma)
                    : engine.loadScannerImage(url, inputGamma: inputGamma)
            }
            guard let image, !Task.isCancelled else { return nil }
            return solidLinearRaw(image)
        }
    }
}

/// 미리 풀어 둔 원본과 그때의 파일 식별값.
struct DefectOriginalDecode: @unchecked Sendable {
    let source: DefectOriginalSource
    let identity: DefectSourceIdentity
    let image: CGImage
}
