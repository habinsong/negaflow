#pragma once

// 비브런스 식(`shaders/vibrance_shared.hlsli`)을 쓰는 커널들입니다.
//
// | | macOS | Windows CPU | 셰이더 |
// |---|---|---|---|
// | 흐린 장면 vibrance | `ColorModel.swift` | `imaging/muted_scene_vibrance.cpp` | `shaders/muted_scene_vibrance.hlsl` |
// | 컬러 모델(우측 슬라이더) | 〃 + 온도·틴트·채도·원색 | `imaging/color_model.cpp` `apply_color_model` | `shaders/color_model.hlsl` |

#include "negaflow/gpu/gpu_pointwise.h"
#include "negaflow/imaging/color_model.h"

namespace negaflow::gpu {

class GpuDevice;
class GpuWorkingImage;

class GpuMutedSceneVibrance final {
public:
    [[nodiscard]] static GpuKernelStatus create(
        const GpuDevice& device,
        GpuMutedSceneVibrance& kernel) noexcept;

    // `amount` 는 CPU 가 장면 평균 채도에서 정한 값입니다 — 여기서 다시 재지 않습니다.
    [[nodiscard]] GpuKernelStatus dispatch(
        const GpuDevice& device,
        const GpuWorkingImage& source,
        GpuWorkingImage& destination,
        float amount) const noexcept;

    [[nodiscard]] bool is_valid() const noexcept { return kernel_.is_valid(); }

private:
    GpuPointwiseKernel kernel_{};
};

class GpuColorModel final {
public:
    [[nodiscard]] static GpuKernelStatus create(
        const GpuDevice& device,
        GpuColorModel& kernel) noexcept;

    [[nodiscard]] GpuKernelStatus dispatch(
        const GpuDevice& device,
        const GpuWorkingImage& source,
        GpuWorkingImage& destination,
        const imaging::ColorModelParameters& parameters) const noexcept;

    [[nodiscard]] bool is_valid() const noexcept { return kernel_.is_valid(); }

private:
    GpuPointwiseKernel kernel_{};
};

} // namespace negaflow::gpu
