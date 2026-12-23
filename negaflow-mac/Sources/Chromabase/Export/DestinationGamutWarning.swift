import CoreGraphics
import CoreImage
import Foundation

public struct DestinationGamutWarningResult: @unchecked Sendable {
    public let overlay: CGImage
    public let warningPixelCount: Int
    public let totalPixelCount: Int

    public var containsWarnings: Bool { warningPixelCount > 0 }
}

/// 선택한 출력 ICC가 재현할 수 없는 픽셀을 판정한다. ColorSync의 gamut-check transform을 쓰고,
/// 그것이 거부되는 행렬형 RGB 대상(macOS 27)은 자르지 않은 장치 RGB의 [0, 1] 이탈로 판정한다 —
/// 행렬형 대상의 gamut은 정확히 장치 RGB 큐브라 근사가 아니다(`DestinationGamutCheck`).
/// 채널 클리핑이나 변환 전후 RGB 차이로 근사하지 않으며, 판정 방법을 세우지 못하면 결과를
/// 반환하지 않는다.
public enum DestinationGamutWarning {
    private static let checkCache = DestinationGamutCheckCache()
    /// 판정은 표시용 **sRGB 8비트** 값으로 한다(윈도우 `mark_out_of_gamut` 과 같은 데이터).
    /// 선형 8비트로 자르던 앞 판은 암부가 12단계뿐이라 어두운 색의 판정이 계단졌다.
    private static let sourceColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let overlayColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    public static func isSupported(for settings: SoftProofSettings) -> Bool {
        guard settings.isEnabled,
              let destinationICC = destinationICCData(for: settings) else { return false }
        return checkCache.check(for: destinationICC) != nil
    }

    /// 판정표를 미리 만든다. 처음 쓰는 대상은 모든 색을 한 번 변환해야 해서 첫 화면이 그만큼 늦다.
    public static func prepare(for settings: SoftProofSettings) {
        guard settings.isEnabled, let destinationICC = destinationICCData(for: settings) else { return }
        _ = checkCache.table(for: destinationICC)
    }

    public static func makeOverlay(
        for image: CIImage,
        context: CIContext,
        settings: SoftProofSettings
    ) -> DestinationGamutWarningResult? {
        guard !Task.isCancelled,
              settings.isEnabled,
              let destinationICC = destinationICCData(for: settings),
              let table = checkCache.table(for: destinationICC) else {
            return nil
        }

        let bounds = image.extent.integral
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        guard width > 0, height > 0,
              width <= Int.max / 4,
              height <= Int.max / (width * 4) else { return nil }

        guard table.hasOutOfGamutColors else {
            return makeResult(overlay: Data(count: width * height * 4), width: width, height: height, warnings: 0)
        }

        let bytesPerRow = width * 4
        var sourcePixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        context.render(
            image,
            toBitmap: &sourcePixels,
            rowBytes: bytesPerRow,
            bounds: bounds,
            format: .RGBA8,
            colorSpace: sourceColorSpace
        )
        guard !Task.isCancelled else { return nil }

        let rowsPerBand = max(1, height / 16)
        let bands = (height + rowsPerBand - 1) / rowsPerBand
        var counts = [Int](repeating: 0, count: bands)
        var overlayPixels = Data(count: bytesPerRow * height)
        overlayPixels.withUnsafeMutableBytes { overlayBytes in
            sourcePixels.withUnsafeBufferPointer { source in
                counts.withUnsafeMutableBufferPointer { counts in
                    nonisolated(unsafe) let overlay = overlayBytes.bindMemory(to: UInt8.self).baseAddress!
                    nonisolated(unsafe) let source = source.baseAddress!
                    nonisolated(unsafe) let counts = counts.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: bands) { band in
                        for y in (band * rowsPerBand)..<min(height, (band + 1) * rowsPerBand) {
                            counts[band] += table.markRow(
                                source + y * bytesPerRow, width: width, into: overlay + y * bytesPerRow)
                        }
                    }
                }
            }
        }
        return makeResult(overlay: overlayPixels, width: width, height: height, warnings: counts.reduce(0, +))
    }

    private static func makeResult(
        overlay pixels: Data, width: Int, height: Int, warnings: Int
    ) -> DestinationGamutWarningResult? {
        guard let provider = CGDataProvider(data: pixels as CFData),
              let overlay = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: overlayColorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else { return nil }

        return DestinationGamutWarningResult(
            overlay: overlay,
            warningPixelCount: warnings,
            totalPixelCount: width * height
        )
    }

    private static func destinationICCData(for settings: SoftProofSettings) -> Data? {
        if let custom = settings.iccProfileData {
            guard SoftProof.rgbOutputColorSpace(fromICCData: custom) != nil else { return nil }
            return custom
        }
        return SoftProof.profile(for: settings.colorSpace)?.iccData
    }
}
