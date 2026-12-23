import CoreImage
import CryptoKit

// MARK: - SamplingContextPool
//
// 작은 비트맵 readback(히스토그램/퍼센타일/메디안 샘플링)용 CIContext 공유 캐시.
//
// 왜 필요한가: `CIContext` 생성은 Metal 디바이스·커맨드큐·중간 버퍼 힙을 할당하는 무거운
// 작업이다. 기존엔 AutoLevels/NeutralBalance/NegativeInversion/ToneMapper/FilmBaseEstimator가
// 매 현상(슬라이더 드래그마다)마다 `CIContext(...)`를 새로 만들었다. 드래그 중 초당 수십 개의
// 컨텍스트가 생성되고 GPU 자원이 즉시 회수되지 않아 메모리가 누적 → 렌더 실패(이미지가 사라지거나
// 직전 프레임이 남음)·오버플로우를 유발했다.
//
// 해결: 작업 색공간(workingColorSpace)별로 컨텍스트를 하나만 만들어 재사용한다. CIContext는
// 스레드 안전하므로 백그라운드 렌더 스레드에서 공유해도 된다(Apple 권장: 생성 비용이 크니 한 번
// 만들어 재사용). 색공간이 다르면 다운스케일 리샘플링 결과(linear vs sRGB 평균)가 달라지므로
// 색공간을 키로 분리해 기존 동작을 정확히 보존한다.
//
// 중간 결과 캐시를 끄지 않는다. 끄면 Core Image(macOS 27.0 실측)가 약 100MB 를 넘는 3채널 원본을
// 두 단계 이상으로 줄일 때 타일 하나를 쓰레기 값으로 채운다. 5088×3401 16비트 스캔을 긴 변
// 2048 로 내보내면 그림이 깨지고, 베이스도 부를 때마다 달랐다. 켜 두면 모두 정확하고 같은 원본을
// 여러 번 재는 시간도 26ms → 5ms 로 준다. 늘어난 메모리는 `releaseCaches` 로 돌려준다.
enum SamplingContextPool {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var contexts: [String: CIContext] = [:]
    }
    private static let state = State()

    /// `workingColorSpace == nil` 이면 색 관리 비활성(NSNull)로 만든다 — 입력 태그를 무시하고
    /// 저장된 인코딩 값을 직독하므로, 소비 도메인이 명확한 측정에는 쓰지 말 것(base 실측이
    /// 이걸 쓰다 ICC 태그된 가져오기 파일에서 감마 값이 새어 들어갔다). 그 외엔 working/output
    /// 모두 해당 색공간으로 설정한다.
    static func context(workingColorSpace cs: CGColorSpace?, fullPrecision: Bool = false) -> CIContext {
        // 이름 없는 ICC 색공간이 nil(색 관리 끔)과 같은 키에 걸리지 않게 ICC 내용으로 키를 만든다.
        // 앞 판은 둘이 "__unmanaged__" 를 공유해, 이름 없는 색공간을 넘기면 색 관리가 꺼진
        // 컨텍스트를 받았다.
        let spaceKey: String
        if let cs {
            spaceKey = (cs.name as String?)
                ?? "icc:" + SHA256.hash(data: (cs.copyICCData() as Data?) ?? Data())
                    .map { String(format: "%02x", $0) }.joined()
        } else {
            spaceKey = "__unmanaged__"
        }
        let key = spaceKey + (fullPrecision ? "_f32" : "")
        state.lock.lock()
        defer { state.lock.unlock() }
        if let ctx = state.contexts[key] {
            return ctx
        }
        var options: [CIContextOption: Any]
        if let cs {
            options = [
                .workingColorSpace: cs,
                .outputColorSpace: cs,
            ]
        } else {
            options = [.workingColorSpace: NSNull()]
        }
        if fullPrecision { options[.workingFormat] = CIFormat.RGBAf.rawValue }
        let ctx = CIContext(options: options)
        state.contexts[key] = ctx
        return ctx
    }

    /// 한 장을 끝냈거나 메모리가 모자랄 때, 다시 쓰지 않을 원본 텍스처와 중간 결과를 놓는다.
    static func releaseCaches() {
        let contexts = state.lock.withLock { Array(state.contexts.values) }
        contexts.forEach { $0.clearCaches() }
    }
}
