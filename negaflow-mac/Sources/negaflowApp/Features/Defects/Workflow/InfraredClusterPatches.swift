import Chromabase
import CoreImage
import Foundation

/// 적외선 레이어의 묶음별 패치를 만든다. 묶음들은 모두 같은 `base` 에서 계산하고 서로의 결과를 읽지
/// 않으므로 나눠 돌려도 값이 같다. 합성 순서를 지키려고 결과는 묶음 순서대로 돌려준다.
/// 하나라도 실패하거나 취소되면 nil.
func infraredClusterPatches(
    _ clusters: [InfraredDefectRemoval.Cluster],
    base: CIImage,
    shouldCancel: @escaping @Sendable () -> Bool
) -> [DefectPatch]? {
    let results = DefectPatchResultStore(count: clusters.count)
    DispatchQueue.concurrentPerform(iterations: clusters.count) { index in
        guard !shouldCancel(), let patch = clusterPatch(clusters[index], base: base) else { return }
        results.set((patch.rect, patch.image), at: index)
    }
    let patches = results.snapshot().compactMap { $0 }.map { DefectPatch(rect: $0.rect, image: $0.image) }
    return patches.count == clusters.count ? patches : nil
}

private func clusterPatch(_ cluster: InfraredDefectRemoval.Cluster, base: CIImage) -> DefectPatch? {
    autoreleasepool {
        // 가려진 만큼 되돌린다(나눗셈). 완전히 막힌 심만 기존 복원 코어가 메운다.
        if cluster.attenuationR16 != nil { return infraredPatch(img: base, cluster: cluster) }
        // 예전 기록(감쇠 없음) — 마스크 복원 경로 그대로.
        return regionPatch(img: base, mask: cluster.maskRGBA8, roi: cluster.roiYup,
                           width: cluster.width, height: cluster.height)
    }
}
