import CoreImage
import CoreVideo
import VideoToolbox

/// 화면에 올릴 8bit sRGB 계열 화상을 IOSurface 에 바로 렌더한다.
///
/// `createCGImage` 가 만든 화상은 화면에 한 번 뜨면 CoreAnimation 이 같은 크기의 사본을 따로 만들어 화상이
/// 사는 동안 붙잡는다. IOSurface 로 뒷받침된 화상은 그대로 합성에 쓰인다. 3600×2400 여섯 장을 띄웠을 때
/// 점유가 446MB 에서 216MB 로 줄었다(macOS 27).
enum DisplayRaster {
    static func makeCGImage(
        _ image: CIImage, from rect: CGRect, context: CIContext, colorSpace: CGColorSpace
    ) -> CGImage? {
        surfaceImage(image, from: rect, context: context, colorSpace: colorSpace)
            ?? context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: colorSpace)
    }

    private static func surfaceImage(
        _ image: CIImage, from rect: CGRect, context: CIContext, colorSpace: CGColorSpace
    ) -> CGImage? {
        // 소수점 경계는 `createCGImage` 의 규칙에 맡긴다.
        guard !rect.isInfinite, rect == rect.integral, rect.width >= 1, rect.height >= 1 else { return nil }
        var created: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        guard CVPixelBufferCreate(nil, Int(rect.width), Int(rect.height), kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &created) == kCVReturnSuccess,
              let buffer = created else { return nil }
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = colorSpace
        destination.alphaMode = .premultiplied
        guard let task = try? context.startTask(toRender: image, from: rect, to: destination, at: .zero),
              (try? task.waitUntilCompleted()) != nil else { return nil }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
        var output: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &output)
        return output
    }
}
