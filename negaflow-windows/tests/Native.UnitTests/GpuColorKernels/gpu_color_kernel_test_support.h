#pragma once

// CPU/GPU 동치 시험 — 색 커널이 함께 쓰는 것들입니다.
//
// 허용 오차 `1e-5` 는 float32 반올림 범위입니다. 이보다 벌어지면 반올림이 아니라 이식
// 실수입니다 — **오차를 늘리지 말고 커널을 고치십시오.**

#include <cstddef>
#include <cstdint>
#include <vector>

#include "negaflow/core/pixel.h"
#include "negaflow/core/pixel_buffer.h"

namespace negaflow::gpu {
class GpuDevice;
}

namespace gpu_color_kernel_tests {

using negaflow::core::Rgba32F;

extern int failures;
void expect(bool condition, const char* message);

inline constexpr float tolerance = 1.0e-5F;
// 색조를 돌리고 색역 안으로 접고 밝기까지 옮기는 믹서·캘리브레이션 슬라이더는 단정밀도 오차가 쌓입니다.
// 같은 식을 배정밀도로 계산한 값과 최대 9.4e-5 까지 벌어지므로(무작위 색 400만 개, 1e-5 를 넘는 색은
// 0.1%) 두 구현의 차이는 이 폭으로 봅니다. sRGB 8비트 코드값으로 0.02 안쪽입니다.
inline constexpr float slider_tolerance = 2.0e-4F;
inline constexpr std::uint32_t width = 64U;
inline constexpr std::uint32_t height = 48U;

// 세 채널이 서로 다르게 움직이는 경사입니다. 한 채널만 보는 실수를 잡습니다.
[[nodiscard]] negaflow::core::PixelBuffer make_ramp();

void grade_matches_cpu(const negaflow::gpu::GpuDevice& device, const char* label);
void mixer_matches_cpu(const negaflow::gpu::GpuDevice& device, const char* label);
void primary_matches_cpu(const negaflow::gpu::GpuDevice& device, const char* label);
void bw_matches_cpu(const negaflow::gpu::GpuDevice& device, const char* label);
void digital_bw_matches_cpu(const negaflow::gpu::GpuDevice& device, const char* label);

}  // namespace gpu_color_kernel_tests
