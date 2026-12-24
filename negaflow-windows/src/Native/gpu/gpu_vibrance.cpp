#include "negaflow/gpu/gpu_vibrance.h"

// fxc 가 만든 헤더는 `const BYTE ...[]` 로 나오므로 Windows 타입이 먼저 보여야 합니다.
#include <windows.h>

#include <cmath>
#include <cstdint>

#include "negaflow/gpu/gpu_device.h"
#include "negaflow/gpu/gpu_working_image.h"
#include "negaflow/gpu/shaders/color_model_ColorModelMain.h"
#include "negaflow/gpu/shaders/muted_scene_vibrance_MutedSceneVibranceMain.h"
#include "negaflow/imaging/white_balance.h"

namespace negaflow::gpu {
namespace {

// CPU 판의 `identity_threshold`(`color_model.cpp:16`)와 같은 값이어야 합니다.
constexpr float identity_threshold = 1.0e-3F;

// HLSL `cbuffer MutedSceneVibranceConstants` 와 같은 배치여야 합니다.
struct alignas(16) MutedSceneVibranceConstants final {
    GpuPointwiseExtent extent{};
    float amount{0.0F};
    float padding[3]{0.0F, 0.0F, 0.0F};
};

static_assert(sizeof(MutedSceneVibranceConstants) == 32U, "two constant registers");

// HLSL `cbuffer ColorModelConstants` 와 같은 배치여야 합니다.
struct alignas(16) ColorModelConstants final {
    GpuPointwiseExtent extent{};
    float white_balance_red{1.0F};
    float white_balance_green{1.0F};
    float white_balance_blue{1.0F};
    float color_depth{0.0F};
    float vibrance{0.0F};
    float saturation{0.0F};
    float red_primary{0.0F};
    float green_primary{0.0F};
    float blue_primary{0.0F};
    std::uint32_t gates{0U};
    float padding[2]{0.0F, 0.0F};
};

static_assert(sizeof(ColorModelConstants) == 64U, "four constant registers");

} // namespace

GpuKernelStatus GpuMutedSceneVibrance::create(
    const GpuDevice& device,
    GpuMutedSceneVibrance& kernel) noexcept {
    return GpuPointwiseKernel::create(
        device,
        negaflow_muted_scene_vibrance_cs,
        sizeof(negaflow_muted_scene_vibrance_cs),
        sizeof(MutedSceneVibranceConstants),
        kernel.kernel_);
}

GpuKernelStatus GpuMutedSceneVibrance::dispatch(
    const GpuDevice& device,
    const GpuWorkingImage& source,
    GpuWorkingImage& destination,
    const float amount) const noexcept {
    if (!std::isfinite(amount)) {
        return GpuKernelStatus::non_finite_parameter;
    }
    MutedSceneVibranceConstants payload{};
    payload.amount = amount;
    return kernel_.dispatch(device, source, destination, &payload, sizeof(payload));
}

GpuKernelStatus GpuColorModel::create(
    const GpuDevice& device,
    GpuColorModel& kernel) noexcept {
    return GpuPointwiseKernel::create(
        device,
        negaflow_color_model_cs,
        sizeof(negaflow_color_model_cs),
        sizeof(ColorModelConstants),
        kernel.kernel_);
}

GpuKernelStatus GpuColorModel::dispatch(
    const GpuDevice& device,
    const GpuWorkingImage& source,
    GpuWorkingImage& destination,
    const imaging::ColorModelParameters& parameters) const noexcept {
    if (!imaging::valid_color_model_parameters(parameters)) {
        return GpuKernelStatus::non_finite_parameter;
    }

    ColorModelConstants payload{};
    // 온도·틴트는 CPU 판(`white_balance_gains`)과 같은 게인 셋을 호스트가 한 번 계산해 넘깁니다.
    const imaging::WhiteBalanceGains white_balance =
        imaging::white_balance_gains(parameters.warmth, parameters.tint);
    payload.white_balance_red = white_balance.red;
    payload.white_balance_green = white_balance.green;
    payload.white_balance_blue = white_balance.blue;
    payload.color_depth = parameters.color_depth;
    // `color_model.cpp` 와 같이 슬라이더의 0.8배가 비브런스 식의 amount 입니다.
    payload.vibrance = parameters.vibrance * 0.8F;
    payload.saturation = parameters.saturation;
    payload.red_primary = parameters.red_primary;
    payload.green_primary = parameters.green_primary;
    payload.blue_primary = parameters.blue_primary;

    // 게이트는 **호스트가** 판정합니다. CPU 판(`apply_pixel`)의 조건과 같아야 합니다 —
    // 임계 이하이면 그 항목을 아예 건너뜁니다. 돌리면 `1 + 0` 곱셈의 반올림이 붙습니다.
    std::uint32_t gates = 0U;
    if (white_balance.active) gates |= 1U;
    if (std::abs(parameters.color_depth) > identity_threshold) gates |= 4U;
    if (std::abs(parameters.vibrance) > identity_threshold) gates |= 8U;
    if (std::abs(parameters.saturation) > identity_threshold) gates |= 16U;
    if (std::abs(parameters.red_primary) > identity_threshold ||
        std::abs(parameters.green_primary) > identity_threshold ||
        std::abs(parameters.blue_primary) > identity_threshold) {
        gates |= 32U;
    }
    payload.gates = gates;

    return kernel_.dispatch(device, source, destination, &payload, sizeof(payload));
}

} // namespace negaflow::gpu
