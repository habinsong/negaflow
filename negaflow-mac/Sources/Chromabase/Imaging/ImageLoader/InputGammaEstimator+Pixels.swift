import CoreGraphics
import Foundation
import ImageIO

extension InputGammaEstimator {
    /// 풀어 둔 RGB 코드 값을 색변환·축소 없이 읽습니다. 표본만 작게 보관합니다.
    static func estimate(_ url: URL, source: CGImageSource, image: CGImage) -> Estimate? {
        guard supports(image) else { return nil }
        if let estimated = TIFFStripDecoder.withRows(sampledRows(height: image.height), of: url, source: source,
                                                     { estimate($0, bytes: $1) }) { return estimated }
        return estimate(image)
    }

    /// 병렬 디코더가 맡지 않는 형식입니다. Image I/O 가 화상 전체의 사본을 만듭니다.
    static func estimate(_ image: CGImage) -> Estimate? {
        guard supports(image), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              image.height <= CFDataGetLength(data) / max(1, image.bytesPerRow) else { return nil }
        return estimate(image, bytes: bytes)
    }

    private static func supports(_ image: CGImage) -> Bool {
        (try? InputGammaDecoder.validate(image)) != nil && [24, 32, 48, 64].contains(image.bitsPerPixel)
    }

    private static func estimate(_ image: CGImage, bytes: UnsafePointer<UInt8>) -> Estimate? {
        let stride = image.bitsPerPixel / 8
        let componentBytes = image.bitsPerComponent / 8
        let skip = image.alphaInfo == .noneSkipFirst ? 1 : 0
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        let reversed = componentBytes == 1 && stride == 4 && order == .byteOrder32Little
        let little = order == .byteOrder16Little
        guard stride / componentBytes >= 3 + skip, image.width <= image.bytesPerRow / stride else { return nil }
        let edges = sample(width: image.width, height: image.height) { x, y in
            var pixel = SIMD3<Double>()
            for channel in 0..<3 {
                let component = reversed ? 3 - (channel + skip) : channel + skip
                let offset = y * image.bytesPerRow + x * stride + component * componentBytes
                if componentBytes == 1 { pixel[channel] = Double(bytes[offset]) / 255 }
                else {
                    let high = bytes[offset + (little ? 1 : 0)], low = bytes[offset + (little ? 0 : 1)]
                    pixel[channel] = Double(Int(high) * 256 + Int(low)) / 65535
                }
            }
            return pixel
        }
        return estimate(edges)
    }
}
