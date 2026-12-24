#pragma once

// `GpuAccelerator` 의 내부 상태입니다. **공개 헤더가 아닙니다** — `pipeline` 안에서만 씁니다.
//
// 왜 헤더로 뗐나 — 가속기의 진입점이 열 개를 넘어가면서 한 파일이 500줄을 넘었습니다.
// 장치·톤·디노이즈·형태학·반전은 `gpu_accelerator.cpp`, 디지털 필름 룩의 재료 다섯은
// `gpu_accelerator_film_look.cpp` 가 맡습니다. 둘이 **같은 상태 하나**를 봐야 하므로
// 정의를 여기 둡니다.

#include "negaflow/gpu/gpu_camera_matrix.h"
#include "negaflow/gpu/gpu_color_kernels.h"
#include "negaflow/gpu/gpu_custom_color_target.h"
#include <array>
#include <mutex>
#include <vector>

#include "negaflow/gpu/gpu_device.h"
#include "negaflow/gpu/gpu_digital_film_color_preset.h"
#include "negaflow/gpu/gpu_digital_film_grain.h"
#include "negaflow/gpu/gpu_digital_halation.h"
#include "negaflow/gpu/gpu_film_emulation_acutance.h"
#include "negaflow/gpu/gpu_film_emulation_cube.h"
#include "negaflow/gpu/gpu_film_look_stage.h"
#include "negaflow/gpu/gpu_point_sample.h"
#include "negaflow/gpu/gpu_image_pool.h"
#include "negaflow/gpu/gpu_film_scan_stage.h"
#include "negaflow/gpu/gpu_local_contrast.h"
#include "negaflow/gpu/gpu_morphology.h"
#include "negaflow/gpu/gpu_negative_invert.h"
#include "negaflow/gpu/gpu_tone_stage.h"
#include "negaflow/gpu/gpu_area_average.h"
#include "negaflow/gpu/gpu_scene_correction.h"
#include "negaflow/gpu/gpu_scratch_angle.h"
#include "negaflow/gpu/gpu_channel_clipping_overlay.h"
#include "negaflow/gpu/gpu_neighborhood.h"
#include "negaflow/gpu/gpu_noritsu_texture.h"
#include "negaflow/gpu/gpu_scanner_rendering.h"
#include "negaflow/gpu/gpu_scanner_target_grade.h"
#include "negaflow/gpu/gpu_texture_grain.h"
#include "negaflow/gpu/gpu_vibrance.h"
#include "negaflow/gpu/gpu_preview_display_encode.h"
#include "negaflow/gpu/gpu_working_image.h"
#include "negaflow/pipeline/gpu_accelerator.h"

namespace negaflow::pipeline {

struct GpuAccelerator::State final {
    // D3D11 즉시 컨텍스트는 스레드 안전하지 않습니다. 모든 GPU 호출이 이 자물쇠
    // 안에서 돕니다 — 빼면 두 현상이 겹칠 때 조용히 깨집니다.
    // `recursive` 인 이유: `GpuResidentScope` 가 사슬 동안 자물쇠를 들고,
    // 그 안의 invert/tone 이 같은 스레드에서 다시 잡습니다.
    std::recursive_mutex lock{};
    gpu::GpuDevice device{};
    gpu::GpuToneStage tone{};
    gpu::GpuCustomColorTarget custom_color_target{};
    bool custom_color_target_ready{false};
    gpu::GpuCameraMatrix camera_matrix{};
    bool camera_matrix_ready{false};
    gpu::GpuBwToning bw_toning{};
    bool bw_toning_ready{false};
    gpu::GpuFilmScanDenoiseStage denoise{};
    gpu::GpuMorphology morphology{};
    bool morphology_ready{false};
    gpu::GpuNegativeInvert invert{};
    bool invert_ready{false};
    // 디지털 필름 룩의 재료 커널 둘입니다. 둘 다 이 사슬에서만 불리므로 따로 만들고,
    // 이것만 실패해도 톤·디노이즈·반전은 그대로 돕니다.
    gpu::GpuGaussianBlur gaussian{};
    gpu::GpuDigitalHalation halation{};
    bool halation_ready{false};
    gpu::GpuDigitalFilmGrain grain{};
    bool grain_ready{false};
    gpu::GpuDigitalFilmColorPreset preset{};
    bool preset_ready{false};
    gpu::GpuFilmEmulationCube cube{};
    bool cube_ready{false};
    gpu::GpuFilmEmulationAcutance acutance{};
    bool acutance_ready{false};
    // 사슬 전체를 GPU 에 머무르게 하는 오케스트레이터. 재료별 진입점은 흑백 룩처럼
    // 사슬 밖에서 부르는 자리를 위해 그대로 둡니다.
    gpu::GpuFilmLookStage film_look{};
    bool film_look_ready{false};
    gpu::GpuMutedSceneVibrance muted_vibrance{};
    gpu::GpuColorModel color_model{};
    bool vibrance_ready{false};
    // 엔진에서 가장 비싼 화소별 커널입니다. 따로 만들어 이것만 실패해도 나머지가 돕니다.
    gpu::GpuScannerTargetGrade target_grade{};
    bool target_grade_ready{false};
    gpu::GpuScannerRendering scanner_rendering{};
    bool scanner_rendering_ready{false};
    gpu::GpuNoritsuTexture noritsu_texture{};
    bool noritsu_texture_ready{false};
    gpu::GpuTextureGrain texture_grain{};
    bool texture_grain_ready{false};
    // 부분 대비(SP 기본 부분 대비 포함). 축소 평면의 가우시안은 위 `gaussian` 을 씁니다.
    gpu::GpuLocalContrast local_contrast{};
    bool local_contrast_ready{false};
    gpu::GpuChannelClippingOverlay clipping_overlay{};
    bool clipping_overlay_ready{false};
    gpu::GpuAreaAverage area_average{};
    bool area_average_ready{false};
    // 자동 레벨·중성 균형. 이것이 GPU 에서 돌아야 반전 뒤 사슬이 호스트로 안 내려옵니다.
    gpu::GpuSceneCorrection scene_correction{};
    bool scene_correction_ready{false};
    gpu::GpuMipHalve mip_halve{};
    bool mip_halve_ready{false};
    gpu::GpuScratchAngle scratch_angle{};
    bool scratch_angle_ready{false};
    // 밉 축소는 단계마다 한 장입니다. 두 장을 번갈아 쓰면 홀수 단계(절반·1/8)가 같은 칸을
    // 써서 렌더마다 다시 만들었고, 놓은 텍스처가 쌓여 7.8MP 에서 렌더마다 33 MB 씩 늘었습니다.
    std::array<gpu::GpuWorkingImage, 16> mip_levels{};
    // **작업 텍스처는 하나의 묶음을 나눠 씁니다.** 진입점마다 자기 것을 만들면
    // 24MP 에서 264 MB 텍스처를 호출마다 할당·해제하고, 실측으로 그 할당이
    // 다운로드 시간의 큰 몫이었습니다. 필름 룩 오케스트레이터도 이 묶음을 받습니다.
    gpu::GpuImagePool pool{};
    // 작업 텍스처를 모두 놓습니다. 상주 화상이 없을 때만 부릅니다.
    void release_textures() noexcept {
        pool.clear();
        tone.release_scratch();
        local_contrast.release_scratch();
        denoise.release_scratch();
        mip_levels = {};
    }
    gpu::GpuFiniteCheck finite{};
    // 타깃 그레이드 장면 기준값의 점 표본. 처음 쓸 때 만듭니다.
    gpu::GpuPointSampleGrid point_samples{};
    std::vector<core::Rgba32F> point_sample_values{};
    bool point_samples_tried{false};
    bool point_samples_ready{false};
    bool finite_ready{false};
    gpu::GpuPreviewDisplayEncode preview_encode{};
    bool preview_encode_ready{false};

    // 프리뷰 사슬이 GPU 에 머무는 동안의 호스트 별칭.
    // macOS `CIImage` 가 마지막에 한 번 평가되는 것과 같은 자리입니다
    // (`DevelopFrameRenderer.sharedRenderContext`).
    struct ResidentFrame final {
        int scope_depth{0};
        const void* host{nullptr};
        std::uint32_t width{0U};
        std::uint32_t height{0U};
        std::uint32_t stride{0U};
        int read_slot{0};
        bool host_stale{false};
    };
    ResidentFrame resident{};

    [[nodiscard]] bool resident_matches(
        const void* const pixels,
        const std::uint32_t width,
        const std::uint32_t height) const noexcept {
        return resident.scope_depth > 0 && resident.host == pixels &&
            resident.width == width && resident.height == height &&
            pool.images()[resident.read_slot].is_valid();
    }

    void bind_resident(
        const void* const pixels,
        const std::uint32_t width,
        const std::uint32_t height,
        const std::uint32_t stride,
        const int slot) noexcept {
        resident.host = pixels;
        resident.width = width;
        resident.height = height;
        resident.stride = stride;
        resident.read_slot = slot;
        resident.host_stale = true;
    }

    // 평면 ↔ RGBA 변환용. 매 호출 할당하지 않으려고 들고 있습니다.
    std::vector<core::Rgba32F> morphology_staging{};
    bool usable{false};
    // `GpuAdapterInfo::description` 은 고정 배열이라 수명이 장치와 같습니다.
    const char* adapter{""};
};

} // namespace negaflow::pipeline
