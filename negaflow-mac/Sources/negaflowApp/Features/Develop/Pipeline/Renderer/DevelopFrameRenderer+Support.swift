import SwiftUI
import ScannerKit
import Chromabase
import CoreImage
import AppKit
import Metal

extension DevelopFrameRenderer {
    static func displayProxy(_ input: CIImage, maxDimension: CGFloat = fullMaxDimension) -> CIImage {
        let extent = input.extent.integral
        let maxSide = max(extent.width, extent.height)
        guard maxSide > maxDimension else {
            return input
        }
        let scale = maxDimension / maxSide
        let scaled = input
            .applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": scale,
                "inputAspectRatio": 1.0,
            ])
        // 소수점 크기로 자르면 마지막 줄이 투명하게 섞인다. 세션 디코드(ImagePreviewSession)와 같게 자른다.
        return scaled.cropped(to: CGRect(x: scaled.extent.minX, y: scaled.extent.minY,
            width: scaled.extent.width.rounded(.down), height: scaled.extent.height.rounded(.down)))
    }

    static func renderContext() -> CIContext {
        sharedRenderContext
    }

}
