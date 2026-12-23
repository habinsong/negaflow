#include "negaflow/pipeline/gpu_accelerator.h"

#include "negaflow/gpu/gpu_cache_budget.h"
#include "negaflow/gpu/gpu_kernel_timing.h"

#include "gpu_accelerator_state.h"
#include "../gpu/gpu_shared_staging.h"

#include "negaflow/gpu/gpu_working_image.h"

#include <algorithm>
#include <cstring>

namespace negaflow::pipeline {

bool GpuAccelerator::flush_unlocked() noexcept {
    if (state_ == nullptr || !state_->resident.host_stale || state_->resident.host == nullptr) {
        return true;
    }
    if (!state_->usable || !state_->device.is_usable()) {
        return false;
    }
    gpu::GpuWorkingImage* const pool = state_->pool.images();
    const int slot = state_->resident.read_slot;
    if (slot < 0 || slot >= gpu::GpuImagePool::size || !pool[slot].is_valid()) {
        return false;
    }
    auto* const host = static_cast<core::Rgba32F*>(const_cast<void*>(state_->resident.host));
    if (pool[slot].download(state_->device, host, state_->resident.stride) !=
        gpu::GpuImageStatus::ok) {
        return false;
    }
    state_->resident.host_stale = false;
    return true;
}

bool GpuAccelerator::begin_resident() noexcept {
    if (!available()) {
        return false;
    }
    state_->lock.lock();
    // 풀은 상한을 넘는 텍스처를 새로 만들지 않을 뿐, 이미 든 것은 놓지 않습니다. 설정 창에서
    // 수동 상한을 낮추거나 다른 앱이 VRAM 을 가져가 자동 상한이 줄면 그대로 넘친 채 남습니다.
    // 사슬을 새로 열 때는 상주 화상이 없으므로 여기서 상한 안으로 되돌립니다.
    if (state_->resident.scope_depth == 0) {
        const std::uint64_t limit = gpu::GpuCacheBudget::effective_bytes(state_->device);
        if (limit > 0ULL && gpu::gpu_pool_resident_bytes() > limit) {
            state_->pool.clear();
            (void)state_->device.flush_released_resources();
        }
    }
    gpu::staging_detail::trim_shared_staging_to_budget(state_->device);
    ++state_->resident.scope_depth;
    return true;
}

void GpuAccelerator::end_resident() noexcept {
    if (state_ == nullptr) {
        return;
    }
    if (state_->resident.scope_depth <= 0) {
        return;
    }
    if (state_->resident.scope_depth == 1) {
        flush_unlocked();
        state_->resident = State::ResidentFrame{};
        gpu::staging_detail::trim_shared_staging_to_budget(state_->device);
    } else {
        --state_->resident.scope_depth;
    }
    state_->lock.unlock();
}

// 곧 사라지는 버퍼를 위한 좁은 문입니다.
//
// 상주 프레임은 **남의 버퍼를 가리키는 생포인터**입니다. 단계가 이미지를 값으로 받아
// 다 쓰고 버리면 그 버퍼는 단계가 끝나며 사라지는데, 묶음은 그대로 남습니다. 그러면
// 스코프가 끝날 때 `flush_unlocked` 가 **해제된 메모리에 memcpy** 합니다 —
// 2026-08-20 크래시가 정확히 그것이었습니다(스택: `~GpuResidentScope` →
// `end_resident` → `flush_unlocked` → `copy_rows` → memcpy, 쓰기 위반).
//
// 그래서 버퍼를 넘기기 **직전에** 이것을 부릅니다. 그 버퍼가 묶여 있으면 지금 내리고
// 묶음을 풉니다. 아니면 아무것도 하지 않으므로 상주 최적화는 그대로입니다.
void GpuAccelerator::flush_resident_if(const void* const host) noexcept {
    if (!available() || host == nullptr) {
        return;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (state_->resident.host != host) {
        return;
    }
    flush_unlocked();
    // 스코프 깊이는 건드리지 않습니다 — 스코프는 아직 살아 있습니다.
    state_->resident.host = nullptr;
    state_->resident.host_stale = false;
}

void GpuAccelerator::flush_resident() noexcept {
    if (!available()) {
        return;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    flush_unlocked();
    // macOS 가 `createCGImage` 로 그래프를 평가한 뒤에야 CPU 가 화소를
    // 만집니다. 여기서 내린 뒤 별칭을 끊지 않으면 톤이 반전만 된 옛
    // 텍스처를 내려 덮어씁니다.
    state_->resident.host = nullptr;
    state_->resident.width = 0U;
    state_->resident.height = 0U;
    state_->resident.stride = 0U;
    state_->resident.read_slot = 0;
    state_->resident.host_stale = false;
}

bool GpuAccelerator::trim_idle() noexcept {
    if (!available()) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    flush_unlocked();
    state_->resident = State::ResidentFrame{};
    return state_->device.trim_idle();
}

void GpuAccelerator::release_transient_resources() noexcept {
    if (!available()) {
        return;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (state_->resident.scope_depth != 0) {
        return;
    }
    flush_unlocked();
    state_->resident = State::ResidentFrame{};
    state_->pool.clear();
    gpu::staging_detail::trim_shared_staging(state_->device, 0);
    state_->local_contrast.release_scratch();
    std::vector<core::Rgba32F>{}.swap(state_->morphology_staging);
    (void)state_->device.trim_idle();
}

bool GpuAccelerator::has_resident_image(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height) noexcept {
    if (!available() || pixels == nullptr) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    return state_->resident_matches(pixels, width, height);
}

bool GpuAccelerator::try_encode_preview_bgra(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    std::uint8_t* const destination,
    const std::uint32_t destination_stride_bytes,
    const float proof_scale[3],
    const float proof_bias[3],
    const imaging::ImageTransformGather* const gather,
    const bool coverage_alpha) noexcept {
    if (!available() || pixels == nullptr || destination == nullptr ||
        proof_scale == nullptr || proof_bias == nullptr) {
        return false;
    }
    // `width`/`height` 는 **상주 이미지**의 크기입니다. 목표 폭은 변환 뒤 크기이므로
    // 스트라이드는 그쪽으로 확인합니다.
    const std::uint32_t destination_width =
        gather != nullptr && gather->output_width != 0U ? gather->output_width : width;
    if (width == 0U || height == 0U ||
        destination_stride_bytes < destination_width * 4U) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->preview_encode_ready ||
        !state_->resident_matches(pixels, width, height)) {
        return false;
    }
    gpu::GpuWorkingImage& source = state_->pool.images()[state_->resident.read_slot];
    if (state_->finite_ready) {
        bool finite = false;
        if (state_->finite.dispatch(state_->device, source, finite) !=
                gpu::GpuKernelStatus::ok ||
            !finite) {
            return false;
        }
    }
    if (state_->preview_encode.encode(
            state_->device,
            source,
            destination,
            destination_stride_bytes,
            proof_scale,
            proof_bias,
            gather,
            coverage_alpha) != gpu::GpuKernelStatus::ok) {
        return false;
    }
    // macOS `createCGImage(.RGBA8)` 가 그래프를 평가한 것과 같습니다. 호스트
    // float 은 낡은 채로 두되, 스코프가 끝나도 다시 내리지 않습니다.
    state_->resident.host_stale = false;
    return true;
}

bool GpuAccelerator::check_resident_finite(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    bool* const all_finite) noexcept {
    if (!available() || pixels == nullptr || all_finite == nullptr) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->finite_ready ||
        !state_->resident_matches(pixels, width, height) ||
        state_->resident.stride != stride_pixels) {
        return false;
    }
    gpu::GpuWorkingImage& image = state_->pool.images()[state_->resident.read_slot];
    bool finite = false;
    if (state_->finite.dispatch(state_->device, image, finite) != gpu::GpuKernelStatus::ok) {
        return false;
    }
    *all_finite = finite;
    return true;
}

bool GpuAccelerator::apply_resident_local_contrast(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const float clarity) noexcept {
    if (!available() || pixels == nullptr) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->resident_matches(pixels, width, height)) {
        return false;
    }
    const int read_slot = state_->resident.read_slot;
    // CPU 질감 단계는 비유한 화소가 있으면 실패를 보고합니다. 같은 판정을 하려면 그때는 CPU 로
    // 넘겨야 합니다 — GPU 에서 걸면 NaN 이 조용히 퍼집니다.
    bool all_finite = false;
    if (state_->local_contrast_ready && state_->finite_ready &&
        (read_slot == 0 || read_slot == 1) &&
        state_->finite.dispatch(
            state_->device, state_->pool.images()[read_slot], all_finite) ==
            gpu::GpuKernelStatus::ok &&
        all_finite && state_->pool.ensure(state_->device, width, height, 2)) {
        gpu::GpuWorkingImage* const resident = state_->pool.images();
        if (state_->local_contrast.dispatch(
                state_->device,
                state_->gaussian,
                resident[read_slot],
                resident[1 - read_slot],
                clarity) == gpu::GpuKernelStatus::ok) {
            state_->bind_resident(
                pixels, width, height, state_->resident.stride, 1 - read_slot);
            return true;
        }
    }
    flush_resident();
    return false;
}

bool GpuAccelerator::apply_resident_bw_toning(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const imaging::BwToningSetup& setup) noexcept {
    if (!available() || pixels == nullptr) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->resident_matches(pixels, width, height)) {
        return false;
    }
    gpu::GpuBwToningSetup parameters{};
    std::copy_n(setup.shadow_tint, 3, parameters.shadow_tint);
    std::copy_n(setup.highlight_tint, 3, parameters.highlight_tint);
    parameters.strength = setup.strength;
    parameters.mode = setup.mode;
    parameters.tone = setup.tone;
    const int read_slot = state_->resident.read_slot;
    const int write_slot = read_slot == 0 ? 1 : 0;
    if (state_->bw_toning_ready && state_->pool.ensure(state_->device, width, height, 2)) {
        gpu::GpuWorkingImage* const pool = state_->pool.images();
        if (state_->bw_toning.dispatch(
                state_->device, pool[read_slot], pool[write_slot], parameters) ==
            gpu::GpuKernelStatus::ok) {
            state_->bind_resident(pixels, width, height, state_->resident.stride, write_slot);
            return true;
        }
    }
    flush_resident();
    return false;
}

bool GpuAccelerator::sample_resident_points(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t origin_x,
    const std::uint32_t origin_y,
    const std::uint32_t extent_width,
    const std::uint32_t extent_height,
    const std::uint32_t sample_width,
    const std::uint32_t sample_height,
    float* const out) noexcept {
    if (!available() || pixels == nullptr || out == nullptr) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    if (!state_->resident_matches(pixels, width, height)) {
        return false;
    }
    if (!state_->point_samples_tried) {
        state_->point_samples_tried = true;
        state_->point_samples_ready =
            gpu::GpuPointSampleGrid::create(state_->device, state_->point_samples) ==
            gpu::GpuKernelStatus::ok;
    }
    gpu::GpuWorkingImage& image = state_->pool.images()[state_->resident.read_slot];
    if (state_->point_samples_ready &&
        state_->point_samples.dispatch(
            state_->device,
            image,
            origin_x,
            origin_y,
            extent_width,
            extent_height,
            sample_width,
            sample_height,
            sample_width,
            std::max(sample_height, 2U),
            state_->point_sample_values) ==
            gpu::GpuKernelStatus::ok) {
        std::memcpy(
            out,
            state_->point_sample_values.data(),
            state_->point_sample_values.size() * sizeof(core::Rgba32F));
        return true;
    }
    // 못 뽑았으면 호출부가 호스트에서 뽑습니다. 그 화소가 최신이어야 합니다.
    flush_resident();
    return false;
}

GpuResidentScope::GpuResidentScope() noexcept {
    held_ = GpuAccelerator::shared().begin_resident();
}

GpuResidentScope::~GpuResidentScope() {
    if (held_) {
        GpuAccelerator::shared().end_resident();
    }
}

void reset_gpu_host_transfer_stats() noexcept {
    gpu::reset_gpu_host_transfer_stats();
}

void dump_gpu_kernel_timings() noexcept {
    gpu::dump_gpu_kernel_timings();
    gpu::reset_gpu_kernel_timings();
}

GpuHostTransferStats gpu_host_transfer_stats() noexcept {
    const gpu::GpuHostTransferStats inner = gpu::gpu_host_transfer_stats();
    GpuHostTransferStats stats{};
    stats.uploads = inner.uploads;
    stats.downloads = inner.downloads;
    stats.uploaded_pixels = inner.uploaded_pixels;
    stats.downloaded_pixels = inner.downloaded_pixels;
    stats.downloaded_bytes = inner.downloaded_bytes;
    return stats;
}

}  // namespace negaflow::pipeline
