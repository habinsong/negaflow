import CoreImage
import CoreGraphics
import Foundation
import simd

/// 원근·수평 보정을 한 번의 읽기로 합친 매핑. Windows `image_transform_resample.h` 와 같은 식이다.
///
/// 두 보정을 차례로 그리면 그림을 두 번 보간해 그만큼 흐려진다. 출력 화소 중심을 회전된 원본으로 바로
/// 되돌리는 3×3 행렬 하나로 합쳐 바이큐빅(Catmull-Rom)으로 한 번만 읽는다. 링잉은 가장 가까운 네 화소의
/// 범위로 눌러 막는다. 1.64° 회전에서 잰 값(0.3 cycle/px 응답, 균일 잡음의 자리별 표준편차, 경계 오차):
/// 이중선형 0.74·0.51~0.81·1.96, 이 식 0.88·0.66~0.94·1.68. 누르지 않으면 밝은 경계 옆이 −0.11 까지
/// 내려가 검은 테가 생긴다.
struct ImageTransformResample: Equatable {
    /// 자르기 전 출력 크기(정수).
    let outputSize: CGSize
    let sourceSize: CGSize
    /// 출력 좌표(중심 원점) → 원본 좌표(중심 원점). 좌표는 y 아래 화소다.
    let matrix: simd_double3x3
    /// 원본이 닿지 않는 자리가 남는가. 아니면 가장자리 화소를 그대로 늘려 읽는다.
    let leavesUncoveredArea: Bool
    /// 출력 화소 한 변을 나누어 읽는 수. 줄어드는 자리의 앨리어싱을 막는다.
    let subsamples: Int

    init?(transform: ImageTransform, orientedSize: CGSize) {
        let w = Double(orientedSize.width), h = Double(orientedSize.height)
        guard w > 1, h > 1 else { return nil }
        let mapping = transform.perspective.changesGeometry
            ? PerspectiveGeometry.mapping(for: transform.perspective, size: orientedSize) : nil
        let straightens = abs(transform.straightenAngle) > ImageTransform.straightenThreshold
        guard mapping != nil || straightens else { return nil }

        let canvas = mapping?.outputRect ?? CGRect(origin: .zero, size: orientedSize)
        let output = straightens
            ? ImageTransform.straightenedSize(canvas.size, degrees: transform.straightenAngle) : canvas.size
        let theta = straightens ? transform.straightenAngle * .pi / 180 : 0
        // 출력 중심 기준 좌표 → 캔버스 좌표(양수 각도 = 그림이 시계방향으로 돈다).
        let toCanvas = simd_double3x3(rows: [
            SIMD3(cos(theta), sin(theta), Double(canvas.midX)),
            SIMD3(-sin(theta), cos(theta), Double(canvas.midY)),
            SIMD3(0, 0, 1),
        ])
        let center = simd_double3x3(rows: [SIMD3(1, 0, -w / 2), SIMD3(0, 1, -h / 2), SIMD3(0, 0, 1)])
        outputSize = output
        sourceSize = orientedSize
        matrix = center * (mapping?.inverse ?? matrix_identity_double3x3) * toCanvas
        leavesUncoveredArea = mapping != nil && transform.perspective.leavesUncoveredArea
        subsamples = Self.subsamples(matrix: matrix, outputSize: output)
    }

    /// 네 모서리와 중심에서 출력 한 화소가 덮는 원본 화소 수의 최댓값으로 정한다. 화소마다 바꾸면
    /// 선명도가 갈리는 선이 보인다.
    private static func subsamples(matrix m: simd_double3x3, outputSize: CGSize) -> Int {
        let x = Double(outputSize.width) / 2, y = Double(outputSize.height) / 2
        var largest = 1.0
        for p in [SIMD3(0, 0, 1.0), SIMD3(-x, -y, 1), SIMD3(x, -y, 1), SIMD3(x, y, 1), SIMD3(-x, y, 1)] {
            let v = m * p
            guard v.z > 1e-9 else { return 4 }
            let u = v / v.z
            let dx = (m.columns.0 - u * m.columns.0.z) / v.z, dy = (m.columns.1 - u * m.columns.1.z) / v.z
            largest = max(largest, max(hypot(dx.x, dx.y), hypot(dy.x, dy.y)))
        }
        return largest <= 1.001 ? 1 : (largest <= 2 ? 2 : 4)
    }

    func apply(to image: CIImage, fill: ImageTransformFill) -> CIImage? {
        guard let kernel = ChromabaseMetalKernels.generalKernel(named: "geometryResample") else { return nil }
        let rows = matrix.transpose
        func row(_ v: SIMD3<Double>) -> CIVector { CIVector(x: v.x, y: v.y, z: v.z) }
        let mode: Double = leavesUncoveredArea ? (fill == .white ? 2 : 1) : 0
        let extent = CGRect(origin: .zero, size: outputSize)
        return kernel.apply(
            extent: extent,
            roiCallback: { _, rect in sourceRect(for: rect) },
            arguments: [
                image, row(rows.columns.0), row(rows.columns.1), row(rows.columns.2),
                CIVector(x: sourceSize.width, y: sourceSize.height, z: outputSize.width, w: outputSize.height),
                CIVector(x: Double(subsamples), y: mode),
            ]
        )
    }

    /// 출력 사각형(CI 좌표, y 위)을 그리는 데 읽는 원본 사각형(CI 좌표).
    func sourceRect(for rect: CGRect) -> CGRect {
        let whole = CGRect(origin: .zero, size: sourceSize)
        let half = SIMD2(Double(outputSize.width) / 2, Double(outputSize.height) / 2)
        var low = SIMD2(Double.infinity, .infinity), high = SIMD2(-Double.infinity, -.infinity)
        for (x, y) in [(rect.minX, rect.minY), (rect.maxX, rect.minY), (rect.maxX, rect.maxY), (rect.minX, rect.maxY)] {
            let v = matrix * SIMD3(Double(x) - half.x, half.y - Double(y), 1)
            guard v.z > 1e-9 else { return whole }
            let p = SIMD2(v.x / v.z + Double(sourceSize.width) / 2, Double(sourceSize.height) / 2 - v.y / v.z)
            low = simd_min(low, p); high = simd_max(high, p)
        }
        let read = CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
            .insetBy(dx: -3, dy: -3).integral.intersection(whole)
        // 사진 밖만 읽는 타일도 가장자리 화소를 늘려 읽으므로 빈 사각형은 돌려주지 않는다.
        return read.isEmpty ? whole : read
    }
}
