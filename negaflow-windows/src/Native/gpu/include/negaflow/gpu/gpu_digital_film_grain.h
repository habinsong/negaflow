#pragma once

// 밀도 의존 그레인의 GPU 판입니다.
//
// macOS : `ChromabaseMetalKernels.swift:800` `digitalFilmGrainDensity`
// CPU 판 : `imaging/digital_film_grain.cpp` `apply_digital_film_grain_material`
// 셰이더 : `src/Native/gpu/shaders/digital_film_grain.hlsl`
//
// 난수장은 `imaging/grain_field.h` 이고 세 구현(macOS Metal·CPU·HLSL)이 같은 값을 냅니다. 해시는
// 전부 uint32 정수라 **비트 단위로 같아야** 하고, 시험이 그것을 따로 겁니다.
//
// **근사한 것입니다.** 밀도 응답이 `log10`·`sqrt`·`exp`·`pow` 라 CPU 와 마지막 비트가
// 다를 수 있습니다. `ApproximateAcceleratorScope` 안에서만 도는 자리에 배선하십시오.

#include <cstdint>

#include "negaflow/gpu/gpu_pointwise.h"
#include "negaflow/imaging/digital_film_physics.h"

namespace negaflow::gpu {

class GpuDevice;
class GpuWorkingImage;

class GpuDigitalFilmGrain final {
public:
    // 이미지마다 한 번 정해지는 값입니다. `apply_digital_film_grain_material` 이
    // 화소 루프 **밖에서** 계산하는 것과 같은 자리입니다.
    struct Parameters final {
        // `profile.amplitude * clamp(strength, 0, 1)` 을 float 로 내린 값.
        float amplitude{0.0F};
        float chroma_ratio{0.0F};
        // 긴 변 6000 화소에서 잰 입자 크기입니다. 화소 수로는 `dispatch` 가 그림 크기에 맞춰 바꿉니다.
        float size{1.0F};
        // CPU 의 조기 반환과 같습니다 — 진폭이 0 이거나 세기가 1e-3 이하이면
        // **원본 그대로**입니다. 커널을 돌리면 반올림이 붙습니다.
        bool applied{false};
    };

    [[nodiscard]] static Parameters resolve(
        const imaging::DigitalFilmGrainProfile& profile,
        double strength) noexcept;

    [[nodiscard]] static GpuKernelStatus create(
        const GpuDevice& device,
        GpuDigitalFilmGrain& kernel) noexcept;

    [[nodiscard]] GpuKernelStatus dispatch(
        const GpuDevice& device,
        const GpuWorkingImage& source,
        GpuWorkingImage& destination,
        const Parameters& parameters) const noexcept;

    [[nodiscard]] bool is_valid() const noexcept { return kernel_.is_valid(); }

private:
    GpuPointwiseKernel kernel_{};
};

} // namespace negaflow::gpu
