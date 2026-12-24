import CoreGraphics
import CoreImage
import Foundation

/// 켜진 결함 레이어를 순서대로 쌓은 결과. 패치는 앞선 레이어까지 쌓인 그림에서 계산한다.
/// 패치 계산은 필요한 국소 창만 렌더하므로 레이어마다 화상 전체를 굳히지 않는다.
struct DefectLayerStack: @unchecked Sendable {
    /// 이번에 쓴 레이어별 패치(항목에 이미 캐시된 것은 빼고).
    private(set) var patches: [UUID: [DefectPatch]] = [:]
    private(set) var applied: [(patch: DefectPatch, strength: Double)] = []
    private(set) var image: CIImage

    /// 계산에 실패하거나 지금 작업이 취소되면 nil. `prepared` 에 있는 레이어는 다시 계산하지 않는다.
    init?(_ items: [DefectEditItem], over base: CGImage, prepared: [UUID: [DefectPatch]] = [:]) {
        image = CIImage(cgImage: base, options: [.colorSpace: linearColorSpace])
        for item in items {
            if Task.isCancelled { return nil }
            guard item.enabled, item.strength > 1e-3 else { continue }
            let layer: [DefectPatch]
            if let cached = item.cachedPatches {
                layer = cached
            } else {
                guard let fresh = prepared[item.id] ?? Self.compute(item.edit, over: image, base: base) else { return nil }
                layer = fresh
                patches[item.id] = fresh
            }
            for patch in layer {
                image = patch.composited(over: image, strength: item.strength, colorSpace: linearColorSpace)
                applied.append((patch, item.strength))
            }
        }
        if Task.isCancelled { return nil }
    }

    /// 묶음을 나눠 돌리는 스레드에서는 `Task.isCancelled` 가 늘 false 다. 지금 작업을 직접 물어야
    /// 다른 사진으로 넘어갔을 때 남은 묶음이 멈춘다. 계산은 이 범위 안에서 끝난다.
    private static func compute(_ edit: DefectEdit, over image: CIImage, base: CGImage) -> [DefectPatch]? {
        withUnsafeCurrentTask { task in
            let current = CurrentTask(task: task)
            return computeDefectPatches(edit, base: image, pixelWidth: base.width, pixelHeight: base.height,
                                        shouldCancel: { current.task?.isCancelled ?? false })
        }
    }

    private struct CurrentTask: @unchecked Sendable { let task: UnsafeCurrentTask? }
}
