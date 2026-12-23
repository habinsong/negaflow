import Chromabase
import CoreImage
import Metal

extension DevelopFrameRenderer {
    /// 현상 그래프를 GPU 텍스처 한 장으로 굳힌다. 화면·변형본·썸네일·경고 오버레이는 모두 같은 현상에서
    /// 나오는데, `createCGImage` 를 부를 때마다 Core Image 가 그래프를 처음부터 다시 계산한다
    /// (3600px 실측: 크롭한 사진 51 → 27ms, 선명도·노이즈 제거를 켠 사진 843 → 177ms).
    /// 그래프를 한 번만 쓰면 굳힐 이유가 없어 그대로 돌려준다.
    ///
    /// 반정밀도 확장 선형이라 [0,1] 밖 값도 남는다. GPU 가 실패하면 원래 그래프로 돌아간다.
    static func workingRaster(
        _ image: CIImage,
        context: CIContext,
        isReused: Bool
    ) -> CIImage {
        let extent = image.extent.integral
        guard isReused, let device = metalDevice, metalQueue != nil,
              !extent.isInfinite, extent.width >= 1, extent.height >= 1,
              max(extent.width, extent.height) <= workingRasterMaxDimension,
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return image }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: Int(extent.width), height: Int(extent.height), mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return image }
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        destination.colorSpace = space
        guard let task = try? context.startTask(toRender: image, from: extent, to: destination, at: .zero),
              (try? task.waitUntilCompleted()) != nil,
              let raster = CIImage(mtlTexture: texture, options: [.colorSpace: space]) else { return image }
        return raster.transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: image.extent)
    }

    /// 프리뷰 프록시 전용이다. 원본 크기 그림을 통째로 GPU 메모리에 올리지 않는다.
    private static let workingRasterMaxDimension: CGFloat = 4096
}
