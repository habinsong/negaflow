import SwiftUI
import ScannerKit
import Chromabase
import CoreImage
import AppKit
import Metal

extension DevelopFrameRenderer {
    static func displayProxy(_ input: CIImage, maxDimension: CGFloat = fullMaxDimension) -> CIImage {
        ImageDownscale.lanczos(input, longEdge: maxDimension)
    }

    static func renderContext() -> CIContext {
        sharedRenderContext
    }

}
