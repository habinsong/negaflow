#include "negaflow/pipeline/gpu_accelerator.h"

// 디지털 원본 전용 필름 룩의 재료 다섯입니다 — 헐레이션 · 색 큐브 · 아큐턴스 ·
// 색 프리셋 · 그레인. **필름 스캔 경로는 이 사슬을 지나지 않습니다**
// (`imaging/working_film_look.cpp`) — 스캔본에는 이미 유제를 통과한 신호가 들어 있어
// 같은 물리를 두 번 얹지 않기 때문입니다.
//
// 다섯 다 **근사**입니다. 호출부가 `ApproximateAcceleratorScope` 안에서만 부릅니다.
//
// 사슬 전체는 `GpuFilmLookStage` 가 한 번에 돌립니다. 화상이 이미 GPU 에 머물러 있으면 왕복 없이
// 거기서 이어 돌리고 결과도 머문 채로 둡니다. 재료별 진입점은 사슬 밖에서 부르는 자리용입니다.

#include "gpu_accelerator_state.h"

#include <cstddef>
#include <mutex>

namespace negaflow::pipeline {

bool GpuAccelerator::apply_digital_halation(
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const double* const scatter_strength,
    const double* const halation_strength,
    const double radius_ratio,
    const double strength) noexcept {
    if (!available() || pixels == nullptr || scatter_strength == nullptr ||
        halation_strength == nullptr) {
        return false;
    }
    if (width == 0U || height == 0U || stride_pixels < width) {
        return false;
    }
    imaging::DigitalHalationMaterial material{};
    for (std::size_t channel = 0U; channel < 3U; ++channel) {
        material.scatter_strength[channel] = scatter_strength[channel];
        material.halation_strength[channel] = halation_strength[channel];
    }
    material.radius_ratio = radius_ratio;
    const gpu::GpuDigitalHalation::Parameters parameters =
        gpu::GpuDigitalHalation::resolve(material, strength, width, height);
    if (!parameters.applied) {
        // CPU 도 같은 자리에서 원본 그대로 돌려줍니다. 여기서 `false` 를 내면 CPU 가
        // 같은 판정을 한 번 더 하고 역시 원본을 냅니다 — 값은 같고 일만 두 번입니다.
        return true;
    }

    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->halation_ready) {
        return false;
    }
    if (!state_->pool.ensure(state_->device, width, height, gpu::GpuImagePool::size)) {
        return false;
    }
    gpu::GpuWorkingImage* const pool = state_->pool.images();
    auto* const rgba = reinterpret_cast<core::Rgba32F*>(pixels);
    if (pool[0].upload_into(state_->device, rgba, stride_pixels) != gpu::GpuImageStatus::ok) {
        return false;
    }
    if (state_->halation.dispatch(
            state_->device,
            state_->gaussian,
            pool[0],
            &pool[gpu::GpuImagePool::scratch_first],
            pool[1],
            parameters) != gpu::GpuKernelStatus::ok) {
        return false;
    }
    return pool[1].download(state_->device, rgba, stride_pixels) == gpu::GpuImageStatus::ok;
}

bool GpuAccelerator::apply_digital_film_grain(
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const float amplitude,
    const float chroma_ratio,
    const float size) noexcept {
    if (!available() || pixels == nullptr) {
        return false;
    }
    if (width == 0U || height == 0U || stride_pixels < width) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->grain_ready) {
        return false;
    }
    // 호출부(`digital_film_grain.cpp`)가 이미 조기 반환을 지나왔으므로 여기서는 적용이
    // 확정입니다. `resolve` 를 다시 부르면 세기가 두 번 곱해집니다 — 호출부가 준
    // `amplitude` 는 **이미 세기가 곱해진** 값입니다.
    gpu::GpuDigitalFilmGrain::Parameters parameters{};
    parameters.amplitude = amplitude;
    parameters.chroma_ratio = chroma_ratio;
    parameters.size = size;
    parameters.applied = true;

    if (!state_->pool.ensure(state_->device, width, height, 2)) {
        return false;
    }
    gpu::GpuWorkingImage* const pool = state_->pool.images();
    auto* const rgba = reinterpret_cast<core::Rgba32F*>(pixels);
    if (pool[0].upload_into(state_->device, rgba, stride_pixels) != gpu::GpuImageStatus::ok) {
        return false;
    }
    if (state_->grain.dispatch(state_->device, pool[0], pool[1], parameters) !=
        gpu::GpuKernelStatus::ok) {
        return false;
    }
    return pool[1].download(state_->device, rgba, stride_pixels) == gpu::GpuImageStatus::ok;
}

bool GpuAccelerator::apply_digital_film_color_preset(
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const imaging::DigitalFilmColorPreset* const preset,
    const float strength) noexcept {
    if (!available() || pixels == nullptr || preset == nullptr) {
        return false;
    }
    if (width == 0U || height == 0U || stride_pixels < width) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->preset_ready) {
        return false;
    }
    if (!state_->pool.ensure(state_->device, width, height, 4)) {
        return false;
    }
    gpu::GpuWorkingImage* const pool = state_->pool.images();
    auto* const rgba = reinterpret_cast<core::Rgba32F*>(pixels);
    if (pool[0].upload_into(state_->device, rgba, stride_pixels) != gpu::GpuImageStatus::ok) {
        return false;
    }
    const gpu::GpuWorkingImage* result = nullptr;
    if (state_->preset.dispatch(
            state_->device,
            pool[0],
            &pool[gpu::GpuImagePool::scratch_first],
            result,
            *preset,
            strength) != gpu::GpuKernelStatus::ok ||
        result == nullptr) {
        return false;
    }
    return result->download(state_->device, rgba, stride_pixels) == gpu::GpuImageStatus::ok;
}

bool GpuAccelerator::apply_film_emulation_cube(
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const imaging::FilmEmulationColorCube* const cube) noexcept {
    if (!available() || pixels == nullptr || cube == nullptr) {
        return false;
    }
    if (width == 0U || height == 0U || stride_pixels < width) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->cube_ready) {
        return false;
    }
    if (!state_->pool.ensure(state_->device, width, height, 2)) {
        return false;
    }
    gpu::GpuWorkingImage* const pool = state_->pool.images();
    auto* const rgba = reinterpret_cast<core::Rgba32F*>(pixels);
    if (pool[0].upload_into(state_->device, rgba, stride_pixels) != gpu::GpuImageStatus::ok) {
        return false;
    }
    if (state_->cube.dispatch(state_->device, pool[0], pool[1], *cube) !=
        gpu::GpuKernelStatus::ok) {
        return false;
    }
    return pool[1].download(state_->device, rgba, stride_pixels) == gpu::GpuImageStatus::ok;
}

bool GpuAccelerator::apply_film_emulation_acutance(
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const imaging::FilmEmulationAcutanceSetup* const setup) noexcept {
    if (!available() || pixels == nullptr || setup == nullptr || !setup->applied) {
        return false;
    }
    if (width == 0U || height == 0U || stride_pixels < width) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->acutance_ready) {
        return false;
    }
    if (!state_->pool.ensure(state_->device, width, height, 3)) {
        return false;
    }
    gpu::GpuWorkingImage* const pool = state_->pool.images();
    auto* const rgba = reinterpret_cast<core::Rgba32F*>(pixels);
    if (pool[0].upload_into(state_->device, rgba, stride_pixels) != gpu::GpuImageStatus::ok) {
        return false;
    }
    if (state_->acutance.dispatch(
            state_->device,
            pool[0],
            &pool[gpu::GpuImagePool::scratch_first],
            pool[1],
            *setup) != gpu::GpuKernelStatus::ok) {
        return false;
    }
    return pool[1].download(state_->device, rgba, stride_pixels) == gpu::GpuImageStatus::ok;
}

// 룩을 건 결과를 상주 화상으로 삼습니다. CPU 판은 끝에 비유한 화소를 검사해 실패로 끝내므로 같은
// 판정을 여기서 합니다 — 비유한이면 원본 칸을 남겨 두고 CPU 로 넘깁니다.
bool GpuAccelerator::keep_resident_look(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const int slot) noexcept {
    bool finite = false;
    if (!state_->finite_ready ||
        state_->finite.dispatch(state_->device, state_->pool.images()[slot], finite) !=
            gpu::GpuKernelStatus::ok ||
        !finite) {
        return false;
    }
    state_->bind_resident(pixels, width, height, stride_pixels, slot);
    return true;
}

bool GpuAccelerator::apply_digital_film_look(
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const imaging::DigitalFilmLookPlan* const plan,
    imaging::DigitalFilmLookApplied* const applied) noexcept {
    if (!available() || pixels == nullptr || plan == nullptr || applied == nullptr) {
        return false;
    }
    if (width == 0U || height == 0U || stride_pixels < width) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->film_look_ready) {
        return false;
    }
    if (state_->resident_matches(pixels, width, height)) {
        const gpu::GpuFilmLookResult resident = state_->film_look.apply_resident(
            state_->device, state_->pool, width, height, state_->resident.read_slot, *plan);
        if (!resident.handled || !keep_resident_look(pixels, width, height, stride_pixels, resident.slot)) {
            return false;
        }
        *applied = resident.applied;
        applied->resident = true;
        return true;
    }
    const gpu::GpuFilmLookResult result = state_->film_look.apply(
        state_->device, state_->pool, pixels, width, height, stride_pixels, *plan);
    if (!result.handled) {
        return false;
    }
    *applied = result.applied;
    return true;
}

bool GpuAccelerator::apply_digital_bw_film_look(
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const imaging::DigitalBwFilmLookPlan* const plan,
    imaging::DigitalBwFilmLookApplied* const applied) noexcept {
    if (!available() || pixels == nullptr || plan == nullptr || applied == nullptr) {
        return false;
    }
    if (width == 0U || height == 0U || stride_pixels < width) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->film_look_ready) {
        return false;
    }
    if (state_->resident_matches(pixels, width, height)) {
        const gpu::GpuFilmLookStage::BwResult resident = state_->film_look.apply_bw_resident(
            state_->device, state_->pool, width, height, state_->resident.read_slot, *plan);
        if (!resident.handled || !keep_resident_look(pixels, width, height, stride_pixels, resident.slot)) {
            return false;
        }
        *applied = resident.applied;
        applied->resident = true;
        return true;
    }
    const gpu::GpuFilmLookStage::BwResult result = state_->film_look.apply_bw(
        state_->device, state_->pool, pixels, width, height, stride_pixels, *plan);
    if (!result.handled) {
        return false;
    }
    *applied = result.applied;
    return true;
}

} // namespace negaflow::pipeline
