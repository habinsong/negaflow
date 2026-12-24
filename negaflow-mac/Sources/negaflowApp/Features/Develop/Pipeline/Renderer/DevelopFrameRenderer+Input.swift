import SwiftUI
import ScannerKit
import Chromabase
import CoreImage
import AppKit
import Metal

extension DevelopFrameRenderer {
    static func renderRawPreview(_ snapshot: DevelopFrameSnapshot) throws -> CGImage {
        try renderRawPreviewPair(snapshot).transformed
    }

    /// 원본(반전 전) 미리보기와 그 변형 전 그림.
    static func renderRawPreviewPair(_ snapshot: DevelopFrameSnapshot) throws -> (transformed: CGImage, base: CGImage) {
        let engine = ChromabaseEngine()
        let context = renderContext()
        guard let input = try resolveRenderInput(snapshot, engine: engine, context: context) else {
            throw loadError(for: snapshot)
        }
        var measurements = DevelopSceneMeasurements()
        var params = snapshot.params
        params.filmType = snapshot.filmType
        try NativeCameraRAW.prepare(source: snapshot.rawScanURL, params: params, measurements: &measurements)
        return try renderRawPreview(
            from: displayProxy(measurements.cameraToWorking?.apply(to: input.image) ?? input.image,
                               maxDimension: snapshot.proxyMaxDimension),
            transform: snapshot.imageTransform,
            context: context
        )
    }

    /// 정착 패스가 굳힐 입력만 만든다(이웃 사진 미리 준비). 실제 정착 렌더와 같은 함수로 만드니 결과도 같다.
    static func settledPreviewInput(_ snapshot: DevelopFrameSnapshot) throws -> DevelopFramePreviewRaw? {
        try autoreleasepool {
            try resolveRenderInput(snapshot, engine: ChromabaseEngine(), context: renderContext())?.generatedPreviewRaw
        }
    }

    /// 화면의 정착 패스가 재는 것과 같은 베이스. 한 번도 열지 않은 사진을 내보낼 때 쓴다 — 내보내는
    /// 크기에서 재면 같은 사진이 콘택트 시트·축소본·원본 크기마다 다른 색이 된다.
    static func settledBase(for snapshot: DevelopFrameSnapshot) throws -> FilmBase? {
        try autoreleasepool {
            let engine = ChromabaseEngine()
            guard let input = try resolveRenderInput(snapshot, engine: engine, context: renderContext()) else {
                throw loadError(for: snapshot)
            }
            return developBase(for: snapshot, input: input.image, engine: engine,
                               analysisRegion: AnalysisRegion(transform: snapshot.imageTransform,
                                                              imageSize: input.image.extent.size))
        }
    }

    struct RenderInput {
        let image: CIImage
        let generatedPreviewRaw: DevelopFramePreviewRaw?
        /// `image` 를 줄여 만든 원래의 정착 입력. 베이스 측정은 화상 크기에 따라 답이 달라지므로(실측
        /// 카메라 RAW 51장 중 16장이 1% 넘게, 넷은 5% 넘게) 정착과 같은 화상에서 잰다.
        var settledImage: CIImage? = nil
    }

    /// 입력을 못 구한 이유를 가른다. cleaned raw 를 기다리는 중이면 실패가 아니라 보류다 —
    /// 사용자에게 "이미지 로드 실패"를 띄우거나 진단에 실패로 남기면 안 된다.
    static func loadError(for snapshot: DevelopFrameSnapshot) -> DevelopFrameRenderError {
        snapshot.requiresCleanedRaw
            && snapshot.preloadedRaw == nil
            && verifiedCleanedRawURL(snapshot) == nil
            ? .cleanedRawPending
            : .loadFailed
    }

    static func resolveRenderInput(
        _ snapshot: DevelopFrameSnapshot,
        engine: ChromabaseEngine,
        context: CIContext
    ) throws -> RenderInput? {
        if snapshot.isInputGammaPreview && snapshot.requiresCleanedRaw {
            return try inputGammaDefectPreview(snapshot)
        }
        let verifiedCleanedRawURL = verifiedCleanedRawURL(snapshot)
        if snapshot.requiresCleanedRaw,
           snapshot.preloadedRaw == nil,
           verifiedCleanedRawURL == nil {
            return nil
        }
        if let cached = snapshot.preloadedPreviewRaw {
            return RenderInput(image: ciImage(from: cached), generatedPreviewRaw: nil)
        }
        // 요청 치수 캐시가 없어도 정착(풀) raw 프록시가 있으면 GPU 다운스케일로 파생한다.
        // 수십 MP 원본을 디스크에서 재디코딩(수백 ms)하는 대신 한 번의 Lanczos 축소로 끝난다.
        if let full = snapshot.preloadedFullPreviewRaw {
            let fullImage = ciImage(from: full)
            let extent = fullImage.extent.integral
            if max(extent.width, extent.height) <= snapshot.proxyMaxDimension {
                return RenderInput(image: fullImage, generatedPreviewRaw: nil)
            }
            if let proxy = materializedPreviewRaw(
                displayProxy(fullImage, maxDimension: snapshot.proxyMaxDimension),
                usesLinearSRGB: full.usesLinearSRGB,
                sourceBitsPerComponent: sourceBitsPerComponent(snapshot, cleanedRawURL: verifiedCleanedRawURL),
                context: rawProxyContext(usesLinearSRGB: full.usesLinearSRGB),
                extendedRange: snapshot.params.isDigitalSource == true
            ) {
                return RenderInput(image: ciImage(from: proxy), generatedPreviewRaw: proxy, settledImage: fullImage)
            }
        }
        if !snapshot.requiresCleanedRaw, let source = snapshot.inputGammaPreviewSource,
           source.matches(snapshot.rawScanURL) {
            let image = try source.image(gamma: snapshot.params.inputGamma,
                maxDimension: snapshot.proxyMaxDimension, applyOrientation: snapshot.sourceKind == .importedFile)
            if snapshot.isInputGammaPreview {
                return RenderInput(image: image, generatedPreviewRaw: nil)
            }
            let proxy = materializedPreviewRaw(image, usesLinearSRGB: true,
                sourceBitsPerComponent: 16, context: rawProxyContext(usesLinearSRGB: true))
            return RenderInput(image: proxy.map(ciImage(from:)) ?? image, generatedPreviewRaw: proxy)
        }
        // 활성 프레임의 메모리 결함 제거 raw(cleanedRawImage)는 항상 최신이다 — 커밋 시 동기 갱신되는 반면
        // 디스크 백킹(cleanedRawURL)은 커밋 후 비동기로 저장된다. 여기서 메모리 raw 를 프록시로 파생해,
        // 저장 지연으로 아직 stale/부재한 cleanedRawURL(→원본)로 내려가 방금 제거한 결함이 되살아나거나
        // 반영이 안 되는(브러시·가이드 오락가락) 문제를 막는다. 메모리가 없을 때만 아래 디스크/원본으로 폴백.
        if let pre = snapshot.preloadedRaw {
            let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
            let fullImage = CIImage(cgImage: pre, options: [.colorSpace: linear])
            let extent = fullImage.extent.integral
            if max(extent.width, extent.height) <= snapshot.proxyMaxDimension {
                return RenderInput(image: fullImage, generatedPreviewRaw: nil)
            }
            if let proxy = materializedPreviewRaw(
                displayProxy(fullImage, maxDimension: snapshot.proxyMaxDimension),
                usesLinearSRGB: true,
                sourceBitsPerComponent: sourceBitsPerComponent(snapshot, cleanedRawURL: verifiedCleanedRawURL),
                context: rawProxyContext(usesLinearSRGB: true),
                extendedRange: snapshot.params.isDigitalSource == true
            ) {
                return RenderInput(image: ciImage(from: proxy), generatedPreviewRaw: proxy)
            }
        }
        if let preview = try resolvePreviewInput(
            snapshot,
            cleanedRawURL: verifiedCleanedRawURL
        ) {
            let usesLinear = snapshot.filmType.requiresInversion || preview.usesLinearSRGB
            // LibRaw의 RGBA16은 이미 불변 버퍼다. GPU에 올렸다 읽어 오는 복사 없이 공유한다.
            if let raster = preview.rasterImage {
                return RenderInput(image: preview.image,
                    generatedPreviewRaw: DevelopFramePreviewRaw(image: raster, usesLinearSRGB: usesLinear))
            }
            let wide = snapshot.params.isDigitalSource == true && isWideGamutSource(preview.image)
            let proxy = materializedPreviewRaw(
                preview.image,
                usesLinearSRGB: usesLinear,
                sourceBitsPerComponent: sourceBitsPerComponent(snapshot, cleanedRawURL: verifiedCleanedRawURL),
                context: rawProxyContext(usesLinearSRGB: usesLinear || wide),
                extendedRange: snapshot.params.isDigitalSource == true,
                wideGamutSource: wide
            )
            return RenderInput(
                image: proxy.map(ciImage(from:)) ?? preview.image,
                generatedPreviewRaw: proxy
            )
        }
        guard let rawInput = resolveRawInput(
            snapshot,
            engine: engine,
            cleanedRawURL: verifiedCleanedRawURL
        ) else { return nil }
        guard shouldCachePreviewInput(rawInput.extent, maxDimension: snapshot.proxyMaxDimension) else {
            return RenderInput(image: rawInput, generatedPreviewRaw: nil)
        }
        // Keep negative caches in the same linear space used by inversion and export.
        let usesLinear = snapshot.filmType.requiresInversion
            || snapshot.params.inputGamma != .automatic
            || snapshot.preloadedRaw != nil
            || verifiedCleanedRawURL != nil
            || rawInput.colorSpace?.name == CGColorSpace(name: CGColorSpace.linearSRGB)?.name
        let wide = snapshot.params.isDigitalSource == true && isWideGamutSource(rawInput)
        let proxy = materializedPreviewRaw(
            displayProxy(rawInput, maxDimension: snapshot.proxyMaxDimension),
            usesLinearSRGB: usesLinear,
            sourceBitsPerComponent: sourceBitsPerComponent(snapshot, cleanedRawURL: verifiedCleanedRawURL),
            context: rawProxyContext(usesLinearSRGB: usesLinear || wide),
            extendedRange: snapshot.params.isDigitalSource == true,
            wideGamutSource: wide
        )
        return RenderInput(
            image: proxy.map(ciImage(from:)) ?? rawInput,
            generatedPreviewRaw: proxy
        )
    }

    /// 정착 입력은 어느 경로로 오든 같은 디코드를 쓴다. ImageIO 축소로 만들면 세션 디코드와 화소가
    /// 달라, 같은 사진의 베이스가 여는 순서에 따라 최대 2.4% 갈렸다.
    private static func settledPreviewSession(
        for snapshot: DevelopFrameSnapshot, cleanedRawURL: URL?
    ) -> ImagePreviewSession? {
        guard snapshot.proxyMaxDimension >= fullMaxDimension - 0.5 else { return nil }
        let rendering = ImageLoader.RAWRendering.forDigitalSource(
            snapshot.params.isDigitalSource, filmType: snapshot.filmType)
        if let cleanedRawURL {
            return ImagePreviewSession(url: cleanedRawURL, inputGamma: .automatic, rawRendering: rendering,
                                       applyOrientation: false, interpretInputGamma: false)
        }
        guard ImagePreviewSession.canShareDecode(snapshot.rawScanURL, rawRendering: rendering) else { return nil }
        return ImagePreviewSession(url: snapshot.rawScanURL, inputGamma: snapshot.params.inputGamma,
                                   rawRendering: rendering, applyOrientation: snapshot.sourceKind == .importedFile)
    }

    private static func resolvePreviewInput(
        _ snapshot: DevelopFrameSnapshot,
        cleanedRawURL: URL?
    ) throws -> ImageLoader.PreviewImage? {
        if let session = snapshot.inputPreviewSession
            ?? settledPreviewSession(for: snapshot, cleanedRawURL: cleanedRawURL),
           session.url == (cleanedRawURL ?? snapshot.rawScanURL),
           let preview = try session.preview(maxDimension: snapshot.proxyMaxDimension) {
            return preview
        }
        if let url = cleanedRawURL {
            return ImageLoader.loadScannerPreview(
                url,
                maxDimension: snapshot.proxyMaxDimension,
                highResolutionThreshold: fullMaxDimension
            )
        }
        switch snapshot.sourceKind {
        case .scannerTIFF:
            return try ImageLoader.loadScannerPreview(
                snapshot.rawScanURL,
                maxDimension: snapshot.proxyMaxDimension,
                highResolutionThreshold: fullMaxDimension,
                inputGamma: snapshot.params.inputGamma
            )
        case .importedFile:
            return try ImageLoader.loadImportedPreview(
                snapshot.rawScanURL,
                maxDimension: snapshot.proxyMaxDimension,
                highResolutionThreshold: fullMaxDimension,
                inputGamma: snapshot.params.inputGamma,
                rawRendering: .forDigitalSource(snapshot.params.isDigitalSource, filmType: snapshot.filmType)
            )
        }
    }

    /// 굳혀 둘 프리뷰 입력의 픽셀 포맷.
    ///
    /// 이 버퍼는 화면에 그대로 나가는 그림이 아니라 **현상 입력**이다. 8bit 로 내려앉으면
    /// 그 뒤의 반전·커브가 이미 사라진 계조 위에서 돈다 — sRGB 태그가 붙은 16bit 스캔
    /// (VueScan/SilverFast 출력이 흔히 그렇다)이 정확히 그 경우였다. sRGB 로 굳히는 8bit 원본
    /// (JPEG 등)을 16bit 로 부풀리면 메모리만 두 배로 먹고 얻는 건 없다. 하지만 linear 로 굳힐
    /// 때는 8bit 원본도 16bit 여야 한다. linear 8bit 는 sRGB 코드 0~50 을 9단계로 뭉개서 어두운
    /// 면이 계단으로 깨지고, 네거티브 반전이 그 계단을 그대로 키운다(1.2.1 JPEG 깨짐).
    static func previewRawFormat(sourceBitsPerComponent: Int, usesLinearSRGB: Bool) -> CIFormat {
        sourceBitsPerComponent > 8 || usesLinearSRGB ? .RGBA16 : .RGBA8
    }

    /// 디지털 원본이 sRGB 가 아닌 RGB 색공간(Display P3·Adobe RGB·이름 없는 ICC)인지. 그런 원본은
    /// 감마 인코딩이어도 sRGB 로 굳히면 원색이 프리뷰에서만 잘린다.
    static func isWideGamutSource(_ image: CIImage) -> Bool {
        guard let space = image.colorSpace, space.model == .rgb else { return false }
        guard let name = space.name else { return true }
        let srgbFamily: [CFString] = [
            CGColorSpace.sRGB, CGColorSpace.extendedSRGB,
            CGColorSpace.linearSRGB, CGColorSpace.extendedLinearSRGB,
        ]
        return !srgbFamily.contains { $0 == name }
    }

    /// `extendedRange` 는 디지털 원본이다. 선형 입력(RAW)과 광색역 입력(P3·Adobe RGB)을
    /// RGBA16·sRGB 로 굳히면 1.0 넘는 하이라이트와 sRGB 밖 원색이 **프리뷰에서만** 잘렸다
    /// (내보내기는 원본에서 다시 현상해 남는다). 확장 선형 half-float 로 굳힌다. 필름 스캔은
    /// 지침상 경로를 바꾸지 않으므로 그대로다.
    static func materializedPreviewRaw(
        _ input: CIImage,
        usesLinearSRGB: Bool,
        sourceBitsPerComponent: @autoclosure () -> Int,
        context: CIContext,
        extendedRange: Bool = false,
        wideGamutSource: Bool = false
    ) -> DevelopFramePreviewRaw? {
        // 디지털 원본의 선형 입력과 광색역 입력은 확장 선형 half-float 로 굳힌다. sRGB 원본
        // (대부분의 JPEG)은 잘릴 색이 없으므로 메모리를 아끼려고 그대로 둔다.
        let extended = extendedRange && (usesLinearSRGB || wideGamutSource)
        let colorSpace = extended
            ? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            : usesLinearSRGB
            ? CGColorSpace(name: CGColorSpace.linearSRGB)!
            : CGColorSpace(name: CGColorSpace.sRGB)!
        // Linear proxies always use RGBA16. Resolving the source depth here can
        // otherwise reopen/estimate the original TIFF even when using cleaned pixels.
        let format: CIFormat = extended ? .RGBAh : usesLinearSRGB ? .RGBA16 : previewRawFormat(
            sourceBitsPerComponent: sourceBitsPerComponent(), usesLinearSRGB: false)
        guard let cg = context.createCGImage(input, from: input.extent.integral, format: format, colorSpace: colorSpace) else {
            return nil
        }
        // 확장 프록시는 감마 원본이었어도 값이 선형이다.
        return DevelopFramePreviewRaw(image: cg, usesLinearSRGB: usesLinearSRGB || extended)
    }

    /// 원본이 채널당 몇 비트인지. 못 읽으면 16 으로 본다 — 굳히는 쪽에서 계조를 깎는 것보다
    /// 메모리를 조금 더 쓰는 편이 안전하다.
    static func sourceBitsPerComponent(_ snapshot: DevelopFrameSnapshot, cleanedRawURL: URL?) -> Int {
        if snapshot.params.inputGamma != .automatic { return 16 }
        if (try? ImageLoader.inputGammaSourceInfo(snapshot.rawScanURL))?.estimatedGamma != nil { return 16 }
        if let preloaded = snapshot.preloadedRaw { return preloaded.bitsPerComponent }
        let url = cleanedRawURL ?? snapshot.rawScanURL
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let depth = properties[kCGImagePropertyDepth] as? Int,
              depth > 0 else { return 16 }
        return depth
    }

    private static func ciImage(from preview: DevelopFramePreviewRaw) -> CIImage {
        // 확장 범위 half-float 프록시는 제 색공간(extendedLinearSRGB)을 그대로 쓴다 — linearSRGB 로
        // 덮으면 [0,1] 밖 값이 다시 잘린다.
        if preview.image.bitmapInfo.contains(.floatComponents) {
            return CIImage(cgImage: preview.image)
        }
        if preview.usesLinearSRGB {
            return CIImage(cgImage: preview.image, options: [.colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
        }
        return CIImage(cgImage: preview.image)
    }

    /// 원본을 축소본으로 굳히는 렌더는 한 번 쓰고 끝난다. 그런데 살아 있는 컨텍스트는 원본 크기의 중간
    /// 결과를 몇 장 뒤까지 붙잡는다(12MP DNG 를 넘길 때 반정밀도 RGBA 92MB 가 열 장 넘게 쌓여 약 3.5GB).
    /// 렌더마다 만들어 놓아 주면 곧바로 돌아온다. `clearCaches` 는 바로 비우지 않는다(macOS 27 실측).
    static func rawProxyContext(usesLinearSRGB: Bool) -> CIContext {
        let space = CGColorSpace(name: usesLinearSRGB ? CGColorSpace.linearSRGB : CGColorSpace.sRGB)!
        let options: [CIContextOption: Any] = [.workingColorSpace: space, .outputColorSpace: space]
        return metalQueue.map { CIContext(mtlCommandQueue: $0, options: options) } ?? CIContext(options: options)
    }

    /// 디코딩한 프리뷰 입력을 프레임에 굳혀 둘지.
    ///
    /// 예전에는 원본이 정착 상한(3600px)보다 **클 때만** 굳혔다. 그보다 작은 사진은 축소가
    /// 필요 없다는 이유였는데, 축소가 필요 없다고 디코딩이 공짜인 건 아니다 — 그 경로는
    /// 슬라이더를 한 칸 움직일 때마다 원본 파일을 처음부터 다시 디코딩했다(2816px 합성 스캔
    /// 실측: 드래그 중 화면 갱신 8.5/s, 굳혀 두는 큰 원본은 23.9/s).
    private static func shouldCachePreviewInput(_ extent: CGRect, maxDimension: CGFloat) -> Bool {
        maxDimension > 0 && extent.width > 0 && extent.height > 0
    }

    /// 우선순위: 결함 제거 메모리 raw → 결함 제거 디스크 백킹 → 원본 파일. 앞 둘이면 결함 제거가 반영된다.
    private static func resolveRawInput(
        _ snapshot: DevelopFrameSnapshot,
        engine: ChromabaseEngine,
        cleanedRawURL: URL?
    ) -> CIImage? {
        if let pre = snapshot.preloadedRaw {
            let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
            return CIImage(cgImage: pre, options: [.colorSpace: linear])
        }
        if let url = cleanedRawURL, let ci = ImageLoader.loadScannerTIFF(url) {
            return ci
        }
        if snapshot.requiresCleanedRaw { return nil }
        // 원본 파일 로드는 출처에 따라 분기한다. 스캐너 TIFF는 임베디드 ICC를 존중하고 프로필 없는
        // 16bit raw만 linear로 해석한다. 가져온 파일은 RAW 데모사이크와 동일한 프로필 규칙을 쓴다.
        switch snapshot.sourceKind {
        case .scannerTIFF:  return engine.loadScannerImage(snapshot.rawScanURL, inputGamma: snapshot.params.inputGamma)
        case .importedFile: return engine.loadImportedImage(snapshot.rawScanURL,
                                                            params: snapshot.params)
        }
    }

    private static func verifiedCleanedRawURL(_ snapshot: DevelopFrameSnapshot) -> URL? {
        guard let url = snapshot.cleanedRawURL else { return nil }
        if snapshot.cleanedRawFrameID == nil, snapshot.cleanedRawIdentity == nil {
            return url
        }
        guard let frameID = snapshot.cleanedRawFrameID,
              let identity = snapshot.cleanedRawIdentity,
              identity.sourceIdentity != nil,
              CleanedRawCacheFile.isOwnedCacheURL(url, frameID: frameID) else { return nil }
        return url
    }


}
