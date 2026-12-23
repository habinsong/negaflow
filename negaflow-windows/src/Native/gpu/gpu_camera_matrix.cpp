#include "negaflow/gpu/gpu_camera_matrix.h"

#include <windows.h>

#include "negaflow/gpu/shaders/camera_matrix_CameraMatrixMain.h"

#include <cmath>
#include <cstddef>

namespace negaflow::gpu {
namespace {

// HLSL `CameraMatrixConstants` 와 같은 배치입니다.
struct alignas(16) CameraMatrixConstants final {
    GpuPointwiseExtent extent{};
    float rows[3][4]{};
};

static_assert(sizeof(CameraMatrixConstants) == 64U, "extent + three rows");

}  // namespace

GpuKernelStatus GpuCameraMatrix::create(const GpuDevice& device, GpuCameraMatrix& kernel) noexcept {
    return GpuPointwiseKernel::create(device, negaflow_camera_matrix_cs,
        sizeof(negaflow_camera_matrix_cs), sizeof(CameraMatrixConstants), kernel.kernel_);
}

GpuKernelStatus GpuCameraMatrix::dispatch(
    const GpuDevice& device,
    const GpuWorkingImage& source,
    GpuWorkingImage& destination,
    const std::array<float, 9>& matrix) const noexcept {
    CameraMatrixConstants payload{};
    for (std::size_t row = 0U; row < 3U; ++row) {
        for (std::size_t column = 0U; column < 3U; ++column) {
            const float value = matrix[(row * 3U) + column];
            if (!std::isfinite(value)) {
                return GpuKernelStatus::non_finite_parameter;
            }
            payload.rows[row][column] = value;
        }
    }
    return kernel_.dispatch(device, source, destination, &payload, sizeof(payload));
}

}  // namespace negaflow::gpu
