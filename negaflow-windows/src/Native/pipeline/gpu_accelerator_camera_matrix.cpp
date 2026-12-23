#include "gpu_accelerator_state.h"

namespace negaflow::pipeline {

bool GpuAccelerator::apply_resident_camera_matrix(
    const float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const std::array<float, 9>& matrix) noexcept {
    if (!available() || pixels == nullptr) {
        return false;
    }
    const std::lock_guard<std::recursive_mutex> guard{state_->lock};
    // 화상이 호스트에 있으면 CPU 판이 3~5 ms 라 올리지 않습니다.
    if (!state_->camera_matrix_ready || !state_->resident_matches(pixels, width, height)) {
        return false;
    }
    const int read_slot = state_->resident.read_slot;
    if ((read_slot != 0 && read_slot != 1) || !state_->pool.ensure(state_->device, width, height, 2)) {
        return false;
    }
    gpu::GpuWorkingImage* const pool = state_->pool.images();
    const int write_slot = 1 - read_slot;
    if (state_->camera_matrix.dispatch(state_->device, pool[read_slot], pool[write_slot], matrix) !=
        gpu::GpuKernelStatus::ok) {
        return false;
    }
    state_->bind_resident(pixels, width, height, stride_pixels, write_slot);
    return true;
}

}  // namespace negaflow::pipeline
