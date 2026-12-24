#pragma once

// `imaging` 안에서 GPU 커널을 부를 수 있게 하는 이음매입니다.
//
// 왜 함수 표인가 — 의존 방향이 `gpu → imaging` 이라 `imaging` 이 `gpu` 를 링크할 수
// 없습니다. 링크하면 순환입니다. 그래서 `imaging` 은 **표만 알고**, 그 표를
// `pipeline`(둘 다 링크하는 층)이 채웁니다.
//
// **표에 넣어도 되는 것과 아닌 것이 다릅니다.**
//
// · **정확한 것** — 값이 CPU 와 **비트 단위로 같음이 증명되는** 커널.
// 형태학(min/max)이 그렇습니다: 창 안에서 **하나를 고르는** 일이라 부동소수 산술이
// 없고, 창과 가장자리 처리가 같으면 고른 값이 같습니다. 이런 것은 **언제나** 켭니다 —
// 내보내기·골든에서도 값이 안 바뀝니다.
//
// · **근사한 것** — 곱셈·덧셈이 들어가 CPU 와 마지막 비트가 다를 수 있는 커널.
// `ApproximateAcceleratorScope` 안에서만 돕니다. 프리뷰·검출만 그 스코프를 엽니다.
// **내보내기·골든 경로는 절대 열지 마십시오.**

#include <cstdint>

namespace negaflow::imaging {

// 어느 형태학인지. 표의 함수 셋을 한 구현으로 모을 때 씁니다.
enum class MorphologyKind : std::uint8_t {
    // 침식 → 팽창. 밝은 티끌을 지웁니다.
    opening = 0,
    // 팽창 → 침식. 어두운 티끌을 지웁니다.
    closing,
    // `max(max(0, source − opened), max(0, closed − source))`.
    // 반경이 0 이면 CPU 는 **원본이 아니라 전부 0** 을 냅니다. 가속도 같아야 합니다.
    bipolar_top_hat,
};

// 단일 채널 평면 형태학입니다. CPU 판(`grain_mend_morphology.cpp`)과 같은 셈이어야 합니다.
// `source` 와 `destination` 은 `width * height` 개이고 겹치지 않아야 합니다.
// 처리했으면 `true`. `false` 면 호출부가 CPU 로 갑니다.
using MorphologyPlaneFunction = bool (*)(
    const float* source,
    float* destination,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t radius) noexcept;

// 같은 반경의 양극 톱햇을 RGB 세 평면에 한 왕복으로 돌립니다.
using MorphologyRgbFunction = bool (*)(
    const float* red,
    const float* green,
    const float* blue,
    float* out_red,
    float* out_green,
    float* out_blue,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t radius) noexcept;

// 산란·헐레이션입니다. `pixels` 는 `stride_pixels * height` 개의 RGBA float 이고
// 제자리에서 바뀝니다. 재료·세기는 CPU 판과 같은 값이어야 합니다.
using DigitalHalationFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const double* scatter_strength,
    const double* halation_strength,
    double radius_ratio,
    double strength) noexcept;

// 네거티브 반전입니다. CPU 판(`core/negative_inversion.cpp` `apply_negative_inversion`)과
// 같은 셈이어야 합니다. `pixels` 는 `stride_pixels * height` 개의 RGBA float 이고 제자리에서
// 바뀝니다. `dmin`·`dmax_normalized` 는 채널 셋, `response` 는 `{yCeil, amplitude, rate, shape}`
// 넷입니다 — macOS 커널이 받는 것과 같은 넷입니다.
//
// **근사한 것입니다.** 곱셈·초월함수가 들어가 CPU 와 마지막 비트가 다를 수 있습니다
// (실측 1.8e-07). `ApproximateAcceleratorScope` 안에서만 돕니다.
using NegativeInversionFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const float* dmin,
    const float* dmax_normalized,
    const float* response, bool linear_output, float normal_range) noexcept;

// 밀도 의존 그레인입니다. CPU 판(`imaging/digital_film_grain.cpp`
// `apply_digital_film_grain_material`)과 같은 셈이어야 합니다. `pixels` 는
// `stride_pixels * height` 개의 RGBA float 이고 제자리에서 바뀝니다.
// `amplitude` 는 **이미 세기가 곱해진** 값이고, CPU 가 화소 루프 밖에서 만드는 것과 같습니다.
//
// **근사한 것입니다.** 밀도 응답이 `log10`·`sqrt`·`exp`·`pow` 라 CPU 와 마지막 비트가
// 다를 수 있습니다(실측 4.2e-07). 좌표 해시 자체는 uint32 라 **비트 단위로 같습니다.**
using DigitalFilmGrainFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    float amplitude,
    float chroma_ratio,
    float size) noexcept;

// 디지털 원본 전용 스톡 색 프리셋입니다. CPU 판(`imaging/digital_film_color_preset.cpp`)과
// 같은 셈이어야 합니다. `preset` 은 프리셋 표가 준 것을 그대로 넘기고, `strength` 는
// 이미 [0,1] 로 잘린 값입니다.
//
// 전방 선언만 쓰는 이유 — 이 헤더는 `imaging` 전체가 포함하는 자리라 무거운 헤더를
// 끌어오면 재컴파일이 번집니다. 포인터만 넘기므로 정의가 필요 없습니다.
//
// **근사한 것입니다**(감마 왕복의 `pow`, HSL 왕복의 곱셈).
struct DigitalFilmColorPreset;

using DigitalFilmColorPresetFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const DigitalFilmColorPreset* preset,
    float strength) noexcept;

// 필름 스톡 색 큐브(33³ 3D LUT)입니다. CPU 판(`imaging/film_emulation_color.cpp`
// `apply_film_emulation_color_cube`)과 같은 셈이어야 합니다. `cube` 는 CPU 가 만든 표를
// 그대로 넘깁니다 — 만드는 일은 GPU 로 옮기지 않습니다(화소마다 같은 값이라 옮길 이유가
// 없고, 옮기면 두 벌이 됩니다).
//
// **근사한 것입니다**(sRGB 왕복의 `pow`). 표와 삼선형 보간 자체는 CPU 와 같은
// float 연산이라 그 자리에서는 오차가 안 생깁니다.
struct FilmEmulationColorCube;

using FilmEmulationCubeFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const FilmEmulationColorCube* cube) noexcept;

// 필름 스톡 아큐턴스(분리형 11탭 가우시안 언샤프)입니다. `setup` 은 CPU 의
// `prepare_film_emulation_acutance` 가 만든 것을 그대로 넘깁니다 — 가중치를 두 곳에서
// 만들면 그 순간 두 벌이 됩니다.
//
// **근사한 것입니다.** CPU 는 두 패스를 `double` 로 누적하고 GPU 는 float 입니다.
struct FilmEmulationAcutanceSetup;

using FilmEmulationAcutanceFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const FilmEmulationAcutanceSetup* setup) noexcept;

// 디지털 원본 필름 룩 **사슬 전체**입니다. 재료마다 올렸다 내리면 24MP 에서 왕복이
// 다섯 번(277 MB × 10)이고, 실측으로 그 전송이 커널보다 컸습니다. 이 진입점은
// **한 번 올려 한 번 내립니다.**
//
// 게이트는 `plan` 이 이미 담고 있습니다 — GPU 쪽에서 다시 판정하면 두 벌이 됩니다.
// 처리했으면 `applied` 를 채우고 `true`. 실패하면 **이미지를 손대지 않고** `false` 이며,
// 호출부는 그대로 CPU 사슬로 갑니다.
struct DigitalFilmLookPlan;
struct DigitalFilmLookApplied;
struct DigitalBwFilmLookPlan;
struct DigitalBwFilmLookApplied;

using DigitalFilmLookFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const DigitalFilmLookPlan* plan,
    DigitalFilmLookApplied* applied) noexcept;

using DigitalBwFilmLookFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const DigitalBwFilmLookPlan* plan,
    DigitalBwFilmLookApplied* applied) noexcept;

// 흐린 장면 vibrance 입니다. `amount` 는 CPU 가 축소본에서 장면 평균 채도를 재서
// 정한 값입니다 — 여기서 다시 재지 않습니다(축소기가 얽혀 있고 화소마다 같은 값입니다).
//
// GPU 의 부동소수점 결과는 CPU 와 끝자리가 다릅니다.
using MutedSceneVibranceFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    float amount) noexcept;

// 컬러 모델(온도·틴트·색 깊이·vibrance·채도·원색)입니다. CPU 판
// (`imaging/color_model.cpp` `apply_color_model`)과 같은 순서·같은 게이트여야 합니다.
//
// **근사한 것입니다.**
struct ColorModelParameters;

using ColorModelFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const ColorModelParameters* parameters) noexcept;

// 스캐너 타겟 프로파일 그레이드입니다. **엔진에서 가장 비싼 화소별 커널**입니다 —
// 노리츠 프리뷰 실측으로 병렬화 뒤에도 16,201 ms 이고 전체의 90% 를 넘습니다.
// `setup` 은 CPU 가 화소 루프 밖에서 만든 것을 그대로 넘깁니다.
//
// **근사한 것입니다.** CPU 는 Lab 왕복을 `double` 로 돌고 GPU 는 float 입니다.
struct ScannerTargetGradeSetup;

using ScannerTargetGradeFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const ScannerTargetGradeSetup* setup) noexcept;

// 스캐너 렌더링(장면 무관 고정 변환)입니다. `setup` 은 `rendering_setup` 이 만든 것입니다.
//
// **근사한 것입니다.** CPU 는 `double`, GPU 는 float 입니다.
struct ScannerRenderingSetup;

using ScannerRenderingFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const ScannerRenderingSetup* setup) noexcept;

// NORITSU 장치 질감입니다. `setup` 은 `scanner_target_texture_setup(long_edge)` 이 만든 것입니다.
//
// **근사한 것입니다.** CPU 는 두 패스를 `double` 로 누적하고, 하드 게이트가 있어
// 경계 화소는 1ulp 로 결과가 갈립니다.
struct ScannerTargetTextureSetup;

using ScannerTargetTextureFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    const ScannerTargetTextureSetup* setup) noexcept;

// TextureStage `filmGrain`. `amount` 는 이미 `strength * 0.055` 입니다.
//
// **근사입니다.** 좌표 해시는 비트 일치, 루마·smoothstep 은 float.
using TextureGrainFunction = bool (*)(
    float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    float amount) noexcept;

// 프리뷰 전용 클리핑 오버레이. `destination` 에 레이어를 씁니다. 원본은 안 바꿉니다.
using ChannelClippingOverlayFunction = bool (*)(
    const float* source,
    float* destination,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t source_stride_pixels,
    std::uint32_t destination_stride_pixels) noexcept;

// macOS `CIAreaAverage` 대응. `mean` 은 rgba 넷, `count` 는 영역 화소 수입니다.
//
// **근사입니다.** CPU 행 우선 double vs GPU groupshared 트리. 평균 1e-5.
using AreaAverageFunction = bool (*)(
    const float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    std::uint32_t origin_x,
    std::uint32_t origin_y,
    std::uint32_t extent_width,
    std::uint32_t extent_height,
    float mean[4],
    std::uint64_t* count) noexcept;

// `downsample_for_statistics` 의 2x2 `halve` 를 `wanted_levels` 번 반복합니다.
// 마지막 단계를 `destination` 에 폭 간격으로 씁니다. CPU 판과 **비트 단위로 같습니다.**
// 전송이 질 수 있어 제품 경로는 프리뷰 스코프에서만 부릅니다.
// GrainMend 한 각도의 탭. CPU `make_offsets` 가 채웁니다. GPU 는 다시 계산하지 않습니다.
struct ScratchAngleTaps final {
    std::int32_t center[5][2]{};
    std::int32_t positive[5][2]{};
    std::int32_t negative[5][2]{};
    std::int32_t along[25][2]{};
    std::int32_t along_count{0};
    std::int32_t curve[13][2]{};
    std::int32_t curve_count{0};
};

using ScratchAngleMapsFunction = bool (*)(
    const float* bright,
    const std::uint8_t* valid,
    float* ridge,
    float* integrated,
    std::uint32_t width,
    std::uint32_t height,
    const ScratchAngleTaps* taps,
    float balance_limit) noexcept;

using ScratchAngleStackFunction = bool (*)(
    const float* bright,
    const std::uint8_t* valid,
    float* best_ridge,
    float* best_integrated,
    std::uint32_t width,
    std::uint32_t height,
    const ScratchAngleTaps* taps,
    int angle_count,
    float balance_limit) noexcept;

using ResidentFiniteFunction = bool (*)(
    const float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    bool* all_finite) noexcept;

using MipHalveLevelsFunction = bool (*)(
    const float* source,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_pixels,
    int wanted_levels,
    float* destination,
    std::uint32_t destination_capacity,
    std::uint32_t* out_width,
    std::uint32_t* out_height) noexcept;

using CustomColorTargetFunction = bool (*)(float*, std::uint32_t, std::uint32_t,
    std::uint32_t, std::uint32_t) noexcept;

// 화상이 GPU 에 머물러 있으면 거기서 점 표본 격자를 뽑습니다(칸마다 RGBA float 넷).
// 표본은 사각형(`origin`, `extent` — 크롭한 사진 영역, 없으면 화상 전체) 안에서 뽑습니다:
// 칸 (x, y) 는 (origin_x + min(ew-1, x*ew/sample_width), origin_y + min(eh-1, y*eh/sample_height))
// 화소이고, 격자는 `sample_width` x max(`sample_height`, 2) 칸입니다. `width`·`height` 는
// 상주 화상을 알아보는 원본 크기입니다.
// 거짓이면 호스트 화소가 최신이므로 호스트에서 뽑으면 됩니다.
using ResidentPointSamplesFunction = bool (*)(
    const float* pixels,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t origin_x,
    std::uint32_t origin_y,
    std::uint32_t extent_width,
    std::uint32_t extent_height,
    std::uint32_t sample_width,
    std::uint32_t sample_height,
    float* out) noexcept;

// 화상이 GPU 에 머물러 있으면 호스트로 내려 호스트 화소를 최신으로 만듭니다(상주는 끊깁니다).
// 머물러 있지 않으면 아무것도 하지 않습니다. 크롭 사각형처럼 GPU 판이 없는 부분 측정이
// 호스트에서 읽기 전에 부릅니다.
using ResidentFlushFunction = void (*)(const float* pixels) noexcept;

struct KernelAccelerator final {
    // ── 정확한 것 (언제나 켭니다) ────────────────────────────────────────────
    MorphologyPlaneFunction opening{nullptr};
    MorphologyPlaneFunction closing{nullptr};
    MorphologyPlaneFunction bipolar_top_hat{nullptr};
    MorphologyRgbFunction bipolar_top_hat_rgb{nullptr};
    MorphologyRgbFunction opening_rgb{nullptr};
    MorphologyRgbFunction closing_rgb{nullptr};
    MorphologyRgbFunction close_open_rgb{nullptr};
    ScratchAngleMapsFunction scratch_angle_maps{nullptr};
    ScratchAngleStackFunction scratch_angle_stack{nullptr};

    // ── 근사한 것 (`ApproximateAcceleratorScope` 안에서만) ────────────────────
    DigitalHalationFunction digital_halation{nullptr};
    NegativeInversionFunction negative_inversion{nullptr};
    DigitalFilmGrainFunction digital_film_grain{nullptr};
    DigitalFilmColorPresetFunction digital_film_color_preset{nullptr};
    FilmEmulationCubeFunction film_emulation_cube{nullptr};
    FilmEmulationAcutanceFunction film_emulation_acutance{nullptr};
    DigitalFilmLookFunction digital_film_look{nullptr};
    DigitalBwFilmLookFunction digital_bw_film_look{nullptr};
    MutedSceneVibranceFunction muted_scene_vibrance{nullptr};
    ColorModelFunction color_model{nullptr};
    ScannerTargetGradeFunction scanner_target_grade{nullptr};
    ScannerRenderingFunction scanner_rendering{nullptr};
    ScannerTargetTextureFunction noritsu_texture{nullptr};
    TextureGrainFunction texture_grain{nullptr};
    ChannelClippingOverlayFunction channel_clipping_overlay{nullptr};
    AreaAverageFunction area_average{nullptr};
    MipHalveLevelsFunction mip_halve_levels{nullptr};
    ResidentFiniteFunction resident_finite_check{nullptr};
    CustomColorTargetFunction custom_color_target{nullptr};
    ResidentPointSamplesFunction resident_point_samples{nullptr};
    ResidentFlushFunction resident_flush{nullptr};
};

// 프로세스 시작에 한 번 설치합니다. `nullptr` 을 주면 해제합니다.
// 표는 호출부가 소유하고 프로세스 수명 동안 살아 있어야 합니다.
void install_kernel_accelerator(const KernelAccelerator* table) noexcept;

[[nodiscard]] const KernelAccelerator* kernel_accelerator() noexcept;

// CPU 판이 호스트 화소를 읽기 직전에 부릅니다. 화상이 GPU 에 머물러 있으면 내립니다.
void flush_resident_host(const void* pixels) noexcept;

// 이 스코프 안에서만 **근사** 가속이 돕니다. 스레드마다 따로입니다.
// 내보내기·골든 경로는 열지 않으므로 값이 그대로입니다.
class ApproximateAcceleratorScope final {
public:
    ApproximateAcceleratorScope() noexcept;
    ~ApproximateAcceleratorScope();

    ApproximateAcceleratorScope(const ApproximateAcceleratorScope&) = delete;
    ApproximateAcceleratorScope& operator=(const ApproximateAcceleratorScope&) = delete;
};

// 지금 이 스레드에서 근사 가속이 허용되는지.
[[nodiscard]] bool approximate_acceleration_allowed() noexcept;

} // namespace negaflow::imaging
