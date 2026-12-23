#pragma once

// 미뤄 둔 카메라 색 변환 하나입니다. CPU 판은 `imaging/scanner_to_working.cpp`
// `apply_deferred_camera_transform`, 셰이더는 `shaders/camera_matrix.hlsl` 입니다.

#include "negaflow/gpu/gpu_pointwise.h"

#include <array>

namespace negaflow::gpu {

class GpuCameraMatrix final {
public:
    [[nodiscard]] static GpuKernelStatus create(const GpuDevice& device, GpuCameraMatrix& kernel) noexcept;

    // `matrix` 는 행 우선 3x3 입니다.
    [[nodiscard]] GpuKernelStatus dispatch(
        const GpuDevice& device,
        const GpuWorkingImage& source,
        GpuWorkingImage& destination,
        const std::array<float, 9>& matrix) const noexcept;

private:
    GpuPointwiseKernel kernel_{};
};

}  // namespace negaflow::gpu
