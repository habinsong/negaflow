#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace negaflow::imaging {

// 그레인 난수장입니다(macOS `grainField`, HLSL `grain_field.hlsli` 와 같은 식·같은 값).
//
// 화소가 아니라 필름면에 붙은 난수장입니다. `cell` 은 입자 한 칸의 화소 수이고, 칸 값은 좌표
// 해시라 다시 그려도, 타일로 나눠도 같습니다. 칸 사이는 2차 B-스플라인으로 잇습니다 — 쌍선형은
// 칸 한가운데에서 분산이 4분의 1로 떨어져 바둑판 무늬가 남았습니다. 한 칸이 1화소보다 작으면 여러
// 입자의 평균이 되므로 진폭이 칸 크기만큼 줍니다. 그래서 화면용 축소본과 내보낸 파일을 같은 크기로
// 볼 때 거칠기가 같습니다.
// 질감의 반경과 입자 크기를 잰 긴 변(24MP 급 스캔)입니다. 그림 크기에 맞춰 줄이거나 키웁니다.
inline constexpr float texture_reference_long_side = 6000.0F;

// 컬러 필름 그레인의 세 층이 0·1·2 를, 사용자 그레인 슬라이더가 3 을 씁니다.
inline constexpr std::uint32_t texture_grain_channel = 3U;

[[nodiscard]] inline float grain_cell_pixels(
    const float size,
    const std::uint32_t width,
    const std::uint32_t height) noexcept {
    return std::max(size, 0.01F) * static_cast<float>(std::max(width, height)) /
           texture_reference_long_side;
}

[[nodiscard]] constexpr std::uint32_t grain_hash(
    const std::uint32_t x,
    const std::uint32_t y,
    const std::uint32_t channel) noexcept {
    std::uint32_t value = x * 0x9e3779b9U ^ y * 0x85ebca6bU ^
                          channel * 0xc2b2ae35U ^ 0x27d4eb2fU;
    value ^= value >> 16U;
    value *= 0x7feb352dU;
    value ^= value >> 15U;
    value *= 0x846ca68bU;
    value ^= value >> 16U;
    return value;
}

// −0.5…0.5
[[nodiscard]] constexpr float grain_node(
    const std::uint32_t x,
    const std::uint32_t y,
    const std::uint32_t channel) noexcept {
    return static_cast<float>(grain_hash(x, y, channel) >> 8U) / 16777215.0F - 0.5F;
}

struct GrainAxis final {
    std::uint32_t node{0U};
    float near_weight{0.0F};
    float middle_weight{1.0F};
    float far_weight{0.0F};
};

[[nodiscard]] inline GrainAxis grain_axis(
    const std::uint32_t pixel,
    const float cell) noexcept {
    const float u = static_cast<float>(pixel) / std::max(cell, 1.0F) + 0.5F;
    const float base = std::floor(u);
    const float t = u - base;
    const float near_weight = 0.5F * (1.0F - t) * (1.0F - t);
    const float far_weight = 0.5F * t * t;
    return {static_cast<std::uint32_t>(base), near_weight,
            1.0F - near_weight - far_weight, far_weight};
}

[[nodiscard]] inline float grain_field(
    const GrainAxis& x,
    const GrainAxis& y,
    const float cell,
    const std::uint32_t channel) noexcept {
    const auto row = [&](const std::uint32_t node_y) noexcept {
        return x.near_weight * grain_node(x.node, node_y, channel) +
               x.middle_weight * grain_node(x.node + 1U, node_y, channel) +
               x.far_weight * grain_node(x.node + 2U, node_y, channel);
    };
    return (y.near_weight * row(y.node) + y.middle_weight * row(y.node + 1U) +
            y.far_weight * row(y.node + 2U)) *
           std::min(cell, 1.0F);
}

}  // namespace negaflow::imaging
