#pragma once

// GPU 가속 진입점입니다. 파이프라인이 GPU 커널을 부르는 **유일한 문**입니다.
//
// 왜 여기인가 — 의존 방향이 `gpu → imaging` 이라 `imaging` 안에서는 GPU 를 부를 수 없습니다.
// `pipeline` 은 둘 다 링크하므로 여기가 이음매입니다.
//
// **정책: GPU 는 값이 CPU 와 다를 수 있으므로 골든이 걸린 경로에 쓰지 않습니다.**
//
// | 커널 | CPU 와의 최대 오차(실측) |
// |---|---:|
// | 톤 7단계 | 6.0e-07 ~ 1.4e-06 |
// | `film_scan_denoise` 사슬 | 2.1e-05 ~ 6.2e-05 (감마 리프트 `pow` 때문) |
//
// 바이트 일치가 아닙니다. 내보내기·골든 시험은 **CPU 그대로** 두고, 사용자가 기다리는
// **프리뷰와 검출**에서만 켭니다. 켜고 끄는 것은 호출부가 `GpuUsePolicy` 로 정합니다.
// 자세한 근거는 `docs/audit/04-gpu-plan.md` 0.5·0.6절.
//
// **D3D11 즉시 컨텍스트는 스레드 안전하지 않습니다.** 이 클래스가 자물쇠를 하나 들고
// 있고, 모든 GPU 호출이 그 안에서 돕니다. 자물쇠를 빼지 마십시오.

#include <array>
#include <cstdint>

#include "negaflow/imaging/digital_film_color_preset.h"
#include "negaflow/imaging/bw_toning.h"
#include "negaflow/imaging/color_model.h"
#include "negaflow/imaging/film_emulation_acutance.h"
#include "negaflow/imaging/film_emulation_color.h"
#include "negaflow/imaging/film_scan_denoise.h"
#include "negaflow/imaging/image_transform.h"
#include "negaflow/imaging/scanner_target_grade.h"
#include "negaflow/imaging/scene_correction.h"
#include "negaflow/imaging/working_film_look.h"
#include "negaflow/imaging/kernel_accelerator.h"
#include "negaflow/imaging/working_tone_adjuster.h"

namespace negaflow::gpu {
class GpuDevice;
struct GpuNegativeInvertParameters;
}  // namespace negaflow::gpu

namespace negaflow::pipeline {

// 어느 경로에서 부르는지. 값이 바이트까지 같아야 하는 경로는 `cpu_only` 입니다.
enum class GpuUsePolicy : std::uint8_t {
    // 내보내기·골든. GPU 를 쓰지 않습니다.
    cpu_only = 0,
    // 프리뷰·검출. 사용자가 기다리는 경로입니다.
    allowed,
};

// GPU 가 실제로 처리했는지, 처리했다면 CPU 판과 같은 모양의 결과가 무엇인지.
struct GpuToneOutcome final {
    bool handled{false};
    imaging::WorkingToneAdjustInfo info{};
};

struct GpuDenoiseOutcome final {
    bool handled{false};
    imaging::FilmScanDenoiseInfo info{};
};

// 프로세스 수명 동안 하나입니다. 첫 사용 때 장치를 열고, 열지 못하면 영구히 비활성입니다.
// macOS `DevelopFrameRenderer.sharedRenderContext` 와 같은 자리 — 큐를 하나로 두는
// 이유도 같습니다(빠른 반복 렌더의 동기화 버블 제거).
class GpuAccelerator final {
public:
    [[nodiscard]] static GpuAccelerator& shared() noexcept;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] bool apply_custom_color_target(float* pixels, std::uint32_t width,
        std::uint32_t height, std::uint32_t stride_pixels, std::uint32_t target) noexcept;
    // 프리뷰 사슬을 GPU 에 묶습니다. 스코프가 살아 있는 동안 D3D11 자물쇠를 들고,
    // 끝에서 호스트가 낡았으면 한 번 내립니다. macOS `CIImage` 지연 평가.
    // `DevelopFrameRenderer.sharedRenderContext`.
    [[nodiscard]] bool begin_resident() noexcept;
    void end_resident() noexcept;
    void flush_resident() noexcept;
    // `host` 가 지금 상주로 묶여 있으면 **그것만** 내리고 묶음을 풉니다.
    // 곧 사라질 버퍼를 넘겨받은 자리에서 부릅니다 — 그대로 두면 상주 스코프가
    // 나중에 **해제된 메모리에 씁니다**(2026-08-20 크래시).
    void flush_resident_if(const void* host) noexcept;
    /// background preview가 유휴로 들어갈 때 driver 내부 임시 버퍼를 반환합니다.
    [[nodiscard]] bool trim_idle() noexcept;
    /// 대형 일회 검출 전후에 공유 texture pool과 morphology staging까지 반환합니다.
    void release_transient_resources() noexcept;
    [[nodiscard]] bool has_resident_image(
        const float* pixels,
        std::uint32_t width,
        std::uint32_t height) noexcept;
    [[nodiscard]] bool check_resident_finite(
        const float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        bool* all_finite) noexcept;
    // 상주 화상에 미뤄 둔 카메라 색 변환(행 우선 3x3, `gpu_camera_matrix.h`)을 겁니다. 상주가
    // 아니거나 걸지 못하면 거짓이고 화상은 그대로입니다 — 호출부가 내려서 CPU 판을 부릅니다.
    [[nodiscard]] bool apply_resident_camera_matrix(
        const float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const std::array<float, 9>& matrix) noexcept;
    // 상주 화상에 부분 대비(`gpu_local_contrast.h`)를 겁니다. 상주가 아니면 거짓이고 호스트가
    // 최신입니다. 상주인데 걸지 못하면(비유한 화소 포함 — CPU 질감 단계가 그때 실패를 보고합니다)
    // 화상을 내려 호스트를 최신으로 만든 뒤 거짓을 돌려줍니다. 참이면 결과가 상주 화상입니다.
    [[nodiscard]] bool apply_resident_local_contrast(
        const float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        float clarity) noexcept;
    // 상주 화상에 흑백 중성화·조색을 겁니다(`imaging/bw_toning.cpp` 와 같은 식). 약속은 위 부분
    // 대비와 같습니다 — 거짓이면 호스트가 최신입니다.
    [[nodiscard]] bool apply_resident_bw_toning(
        const float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        const imaging::BwToningSetup& setup) noexcept;
    // 상주 화상에서 점 표본 격자(칸마다 원본 화소 하나, `gpu_point_sample.h`)를 뽑아
    // `out` 에 칸마다 RGBA float 넷으로 씁니다. 격자는 `sample_width` x
    // max(`sample_height`, 2) 칸입니다. 상주가 아니면 거짓이고 호스트가 최신입니다.
    // 상주인데 뽑지 못하면 화상을 내려 호스트를 최신으로 만든 뒤 거짓을 돌려줍니다.
    // `origin`·`extent` 는 표본할 사각형입니다(크롭한 사진 영역, 없으면 화상 전체).
    [[nodiscard]] bool sample_resident_points(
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
    // 상주 작업 화상을 표시용 BGRA8 로 내립니다. macOS
    // `createCGImage(..., format: .RGBA8)`. 상자 평균·클리핑 오버레이가 없을 때만
    // 호출부가 부릅니다. 성공하면 호스트 float 을 다시 내리지 않습니다.
    // `gather` 가 있으면 회전·뒤집기·자르기를 이 커널이 함께 처리합니다. 그래야 자르기가
    // 걸린 사진도 사슬이 GPU 에 머뭅니다 — 예전에는 `image_transform` 이 호스트 버퍼를
    // 새로 만들어 그 자리에서 사슬이 끊겼습니다.
    [[nodiscard]] bool try_encode_preview_bgra(
        const float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint8_t* destination,
        std::uint32_t destination_stride_bytes,
        const float proof_scale[3],
        const float proof_bias[3],
        const imaging::ImageTransformGather* gather = nullptr,
        bool coverage_alpha = false) noexcept;
    // 어떤 장치를 잡았는지. 없으면 빈 문자열입니다. 진단·로그용입니다.
    [[nodiscard]] const char* adapter_description() const noexcept;

    /// <summary>이 가속기가 실제로 쓰는 장치입니다. 설정 창과 메모리 보고가 봅니다.</summary>
    /// <remarks>
    /// <b>`GpuDevice::shared()` 를 쓰지 마십시오.</b> 가속기는 자기 장치를 따로 만들므로
    /// (`GpuDevice::create`), 보고 쪽에서 `shared()` 를 부르면 D3D11 장치가 **하나 더**
    /// 생깁니다. 예산을 재는 자리가 일하는 자리와 달라지고, 장치 하나 값의 메모리도 그냥
    /// 늘어납니다.
    /// </remarks>
    [[nodiscard]] const gpu::GpuDevice& device() const noexcept;

    // 실패하거나 정책이 막으면 `handled == false` 이고 **이미지는 손대지 않습니다.**
    // 호출부는 그대로 CPU 경로로 가면 됩니다.
    [[nodiscard]] GpuToneOutcome apply_working_tone_adjustments(
        GpuUsePolicy policy,
        imaging::WorkingImage& image,
        const imaging::WorkingToneAdjustParameters& parameters,
        const imaging::ToneCurveMeasurementLimits& measurement_limits) noexcept;

    [[nodiscard]] GpuDenoiseOutcome apply_film_scan_denoise(
        GpuUsePolicy policy,
        imaging::WorkingImage& image,
        const imaging::FilmScanDenoiseParameters& parameters) noexcept;

    // 단일 채널 평면 형태학입니다. GrainMend 검출 안쪽에서 불립니다.
    //
    // 여기에는 `GpuUsePolicy` 가 **없습니다.** 형태학은 창 안에서 하나를 고르는 일이라
    // 부동소수 산술이 없고 CPU 와 **비트 단위로 같습니다**(시험이 전 반경에서 고정).
    // 그래서 내보내기·골든 경로에서도 켭니다 — 값이 안 바뀌므로 막을 이유가 없습니다.
    // 곱셈·덧셈이 들어가는 커널을 이 방식으로 붙이지 마십시오.
    //
    // `source` 와 `destination` 은 `width * height` 개이고 겹치지 않아야 합니다.
    // 처리했으면 `true`. `false` 면 호출부가 CPU 로 갑니다.
    // 네거티브 반전입니다. 현상에서 가장 비싼 단계입니다(실측 프리뷰 856ms 중 353ms).
    //
    // **근사입니다**(곱셈·초월함수). 호출부가
    // `ApproximateAcceleratorScope` 안에서만 부릅니다 — 내보내기·골든은 CPU 그대로입니다.
    // `response` 는 `{yCeil, amplitude, rate, shape}` 넷입니다.
    [[nodiscard]] bool apply_negative_inversion(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const float* dmin,
        const float* dmax_normalized,
        const float* response, bool linear_output = false, float normal_range = 1.55F) noexcept;

    [[nodiscard]] bool apply_negative_output_tone(
        float* pixels, std::uint32_t width, std::uint32_t height,
        std::uint32_t stride_pixels, float stops, bool monochrome) noexcept;

    // 디지털 필름 룩의 재료 커널 둘입니다. 필름 스캔이 아니라 **디지털 원본** 경로에서만
    // 돕니다 — 스캔본에는 이미 유제를 통과한 신호가 있어 같은 물리를 두 번 얹지 않습니다.
    //
    // 둘 다 **근사**입니다. 호출부(`imaging/digital_halation.cpp`·`digital_film_grain.cpp`)가
    // `ApproximateAcceleratorScope` 안에서만 부릅니다.
    // `amplitude` 는 **이미 세기가 곱해진** 값입니다 — 여기서 다시 곱하지 마십시오.
    [[nodiscard]] bool apply_digital_halation(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const double* scatter_strength,
        const double* halation_strength,
        double radius_ratio,
        double strength) noexcept;

    [[nodiscard]] bool apply_digital_film_grain(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        float amplitude,
        float chroma_ratio,
        float size) noexcept;

    [[nodiscard]] bool apply_digital_film_color_preset(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::DigitalFilmColorPreset* preset,
        float strength) noexcept;

    [[nodiscard]] bool apply_film_emulation_cube(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::FilmEmulationColorCube* cube) noexcept;

    [[nodiscard]] bool apply_film_emulation_acutance(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::FilmEmulationAcutanceSetup* setup) noexcept;

    // 디지털 필름 룩 **사슬 전체**입니다. 재료별 진입점과 달리 왕복이 **한 번**입니다 —
    // 24MP 에서 재료마다 올렸다 내리면 277 MB × 10 이 오갑니다.
    [[nodiscard]] bool apply_digital_film_look(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::DigitalFilmLookPlan* plan,
        imaging::DigitalFilmLookApplied* applied) noexcept;

    [[nodiscard]] bool apply_digital_bw_film_look(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::DigitalBwFilmLookPlan* plan,
        imaging::DigitalBwFilmLookApplied* applied) noexcept;

    // 크로스플랫폼 Vibrance 3D 룩업 테이블을 쓰는 둘입니다. 표는 프로세스에 **한 벌**만 올라갑니다.
    [[nodiscard]] bool apply_muted_scene_vibrance(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        float amount) noexcept;

    [[nodiscard]] bool apply_color_model(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::ColorModelParameters* parameters) noexcept;

    // 자동 레벨 · 자동 중성 균형입니다(`gpu_accelerator_scene.cpp`).
    //
    // **이 진입점이 실패하면 반전 뒤 사슬이 통째로 호스트로 내려옵니다.** 예전에는
    // `grade.cpp` 가 무조건 `flush_resident()` 를 불렀고, 그 한 번 때문에 톤·필름룩·
    // 마무리·발행이 전부 CPU 였습니다(실측 8틱 드래그에 다운로드 1,374 MB).
    //
    // **근사입니다** — 표본 누적이 CPU 는 double, GPU 는 float 입니다. 판정 규칙은
    // `imaging::plan_scene_*` 한 벌을 그대로 씁니다.
    //
    // `false` 면 **화소를 손대지 않았거나**(대개) 자동 레벨만 걸린 채 균형을 포기한
    // 상태가 아닙니다 — 후자는 `true` 로 답합니다. 호출부는 `false` 일 때만 CPU 판을
    // 부르십시오.
    [[nodiscard]] bool apply_scene_correction(
        GpuUsePolicy policy,
        imaging::WorkingImage& image,
        const imaging::SceneCorrectionParameters& parameters,
        imaging::SceneCorrectionInfo& info) noexcept;

    // 엔진에서 가장 비싼 화소별 커널입니다 — 노리츠 프리뷰 실측으로 병렬화 뒤에도
    // 16,201 ms 이고 전체의 90% 를 넘습니다.
    [[nodiscard]] bool apply_scanner_target_grade(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::ScannerTargetGradeSetup* setup) noexcept;

    // 스캐너 렌더링(장면 무관 고정 변환). 상주 화상이면 내려받지 않습니다.
    [[nodiscard]] bool apply_scanner_rendering(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::ScannerRenderingSetup* setup) noexcept;

    // NORITSU 장치 질감. 그레이드 뒤에 붙고, 왕복이 한 번입니다.
    [[nodiscard]] bool apply_noritsu_texture(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        const imaging::ScannerTargetTextureSetup* setup) noexcept;

    // TextureStage `filmGrain`. `amount` 는 이미 `strength * 0.055` 입니다.
    [[nodiscard]] bool apply_texture_grain(
        float* pixels,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        float amount) noexcept;

    // 프리뷰 전용 클리핑 오버레이. `destination` 에 레이어를 씁니다.
    [[nodiscard]] bool apply_channel_clipping_overlay(
        const float* source,
        float* destination,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t source_stride_pixels,
        std::uint32_t destination_stride_pixels) noexcept;

    [[nodiscard]] bool apply_area_average(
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

    // `halve` 를 `wanted_levels` 번. 마지막 밉을 `destination` 에 씁니다.
    [[nodiscard]] bool apply_scratch_angle_maps(
        const float* bright,
        const std::uint8_t* valid,
        float* ridge,
        float* integrated,
        std::uint32_t width,
        std::uint32_t height,
        const imaging::ScratchAngleTaps* taps,
        float balance_limit) noexcept;

    [[nodiscard]] bool apply_scratch_angle_stack(
        const float* bright,
        const std::uint8_t* valid,
        float* best_ridge,
        float* best_integrated,
        std::uint32_t width,
        std::uint32_t height,
        const imaging::ScratchAngleTaps* taps,
        int angle_count,
        float balance_limit) noexcept;

    [[nodiscard]] bool apply_mip_halve_levels(
        const float* source,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t stride_pixels,
        int wanted_levels,
        float* destination,
        std::uint32_t destination_capacity,
        std::uint32_t* out_width,
        std::uint32_t* out_height) noexcept;

    [[nodiscard]] bool apply_morphology_plane(
        const float* source,
        float* destination,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t radius,
        imaging::MorphologyKind kind) noexcept;

    // 같은 반경의 형태학을 채널 셋에 한 번 올립니다. 셰이더는 채널마다 독립입니다.
    [[nodiscard]] bool apply_morphology_rgb(
        const float* red,
        const float* green,
        const float* blue,
        float* out_red,
        float* out_green,
        float* out_blue,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t radius,
        imaging::MorphologyKind kind) noexcept;

    // RGB closing 결과를 호스트로 내리지 않고 같은 반경의 opening까지 이어서 실행합니다.
    [[nodiscard]] bool apply_morphology_close_open_rgb(
        const float* red,
        const float* green,
        const float* blue,
        float* out_red,
        float* out_green,
        float* out_blue,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t radius) noexcept;

    // 같은 반경의 양극 톱햇을 채널 셋에 한 번 올립니다. 셰이더는 채널마다 독립입니다.
    [[nodiscard]] bool apply_morphology_bipolar_top_hat_rgb(
        const float* red,
        const float* green,
        const float* blue,
        float* out_red,
        float* out_green,
        float* out_blue,
        std::uint32_t width,
        std::uint32_t height,
        std::uint32_t radius) noexcept;

private:
    [[nodiscard]] bool dispatch_negative_kernel(
        float* pixels, std::uint32_t width, std::uint32_t height,
        std::uint32_t stride_pixels, const gpu::GpuNegativeInvertParameters& parameters) noexcept;

    [[nodiscard]] bool keep_resident_look(
        const float* pixels, std::uint32_t width, std::uint32_t height,
        std::uint32_t stride_pixels, int slot) noexcept;

    GpuAccelerator() noexcept;
    ~GpuAccelerator();
    bool flush_unlocked() noexcept;

    GpuAccelerator(const GpuAccelerator&) = delete;
    GpuAccelerator& operator=(const GpuAccelerator&) = delete;

    struct State;
    State* state_{nullptr};
};

// `imaging` 안쪽 커널이 GPU 를 쓰게 표를 겁니다. 프로세스 시작에 한 번 부르십시오.
// 장치가 없으면 아무것도 하지 않습니다.
void install_gpu_kernel_accelerator() noexcept;

// 프리뷰 invert→tone 사슬을 GPU 에 묶습니다. 생성 실패(장치 없음)면 아무 일도 없습니다.
class GpuResidentScope final {
public:
    GpuResidentScope() noexcept;
    ~GpuResidentScope();

    GpuResidentScope(const GpuResidentScope&) = delete;
    GpuResidentScope& operator=(const GpuResidentScope&) = delete;

private:
    bool held_{false};
};

struct GpuHostTransferStats final {
    std::uint64_t uploads{0};
    std::uint64_t downloads{0};
    std::uint64_t uploaded_pixels{0};
    std::uint64_t downloaded_pixels{0};
    std::uint64_t downloaded_bytes{0};
};

void reset_gpu_host_transfer_stats() noexcept;
[[nodiscard]] GpuHostTransferStats gpu_host_transfer_stats() noexcept;

/// `NEGA_GPU_TIMING=1` 일 때 커널 구간의 **GPU 시간** 표를 stderr 로 찍고 지웁니다.
/// 꺼져 있으면 아무 일도 하지 않습니다. `stage_timing.h` 는 CPU 벽시계라 GPU 디스패치가
/// 실제로 GPU 에서 쓴 시간을 못 보여 줍니다 — 커널을 고치고도 좋아졌는지 말할 수 없어서
/// 따로 둡니다(체크포인트 §18.3).
void dump_gpu_kernel_timings() noexcept;

bool accelerate_scratch_angle_maps(
    const float* bright,
    const std::uint8_t* valid,
    float* ridge,
    float* integrated,
    std::uint32_t width,
    std::uint32_t height,
    const imaging::ScratchAngleTaps* taps,
    float balance_limit) noexcept;

bool accelerate_scratch_angle_stack(
    const float* bright,
    const std::uint8_t* valid,
    float* best_ridge,
    float* best_integrated,
    std::uint32_t width,
    std::uint32_t height,
    const imaging::ScratchAngleTaps* taps,
    int angle_count,
    float balance_limit) noexcept;

} // namespace negaflow::pipeline
