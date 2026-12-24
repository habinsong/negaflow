import AppKit
import CoreGraphics

/// 사진 한 장이 메모리 캐시에 붙잡고 있는 실제 크기.
///
/// 장수 한도는 24MP 한 장을 기준으로 한 추정이라, 큰 스캔과 적외선 결함 기록에서는 장당 몇 배까지
/// 어긋난다. 같은 버퍼를 여러 자리가 함께 가리키는 일이 많아 버퍼마다 한 번만 센다.
@MainActor
enum FrameResidentBytes {
    /// 클린 raw 캐시 몫: 제거본, 증분 합성 캔버스, 패치, 결함 기록의 마스크.
    static func cleanedRaw(_ frame: ScanFrame) -> Int {
        var images = UniqueImageBytes()
        images.add(frame.cleanedRawImage)
        images.add(frame.cleanedRawPreviousImage)
        images.add(frame.defectSessionRaw)
        var masks = 0
        for item in frame.defectEdits {
            item.cachedPatches?.forEach { images.add($0.image) }
            masks += maskBytes(item.edit)
        }
        return images.total + masks + (frame.cleanedRawCanvas?.residentBytes ?? 0)
    }

    /// 현상본 캐시 몫: 표시본, 변형 전 base, 프리뷰 입력, 비교·경고 화면.
    static func developed(_ frame: ScanFrame) -> Int {
        var images = UniqueImageBytes()
        for image in [
            frame.cachedDevelopedBase, frame.cachedRawBase, frame.cachedNeutralBase, frame.cachedMainBase,
            frame.cachedClippingOverlayBase, frame.cachedDestinationGamutOverlayBase, frame.cachedThumbnailBase,
            frame.cachedSettledPreviewRaw?.image, frame.cachedInteractivePreviewRaw?.image,
        ] { images.add(image) }
        for image in [
            frame.developedImage, frame.rawPreviewImage, frame.neutralPreviewImage, frame.mainPreviewImage,
            frame.clippingOverlayImage, frame.destinationGamutOverlayImage,
        ] { images.add(image?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }
        return images.total
    }

    private static func maskBytes(_ edit: DefectEdit) -> Int {
        switch edit {
        case .region(let mask, _, _, _):
            mask.data.count
        case .infrared(let clusters):
            clusters.reduce(0) { $0 + $1.maskRGBA8.count + ($1.attenuationR16?.count ?? 0) }
        case .brush, .clone:
            0
        }
    }

    private struct UniqueImageBytes {
        private(set) var total = 0
        private var seen: [CGImage] = []

        mutating func add(_ image: CGImage?) {
            guard let image, !seen.contains(where: { $0 === image }) else { return }
            seen.append(image)
            total += image.bytesPerRow * image.height
        }
    }
}
