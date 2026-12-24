#pragma once

#include "negaflow/imaging/bounded_chroma_scale.h"

#include <algorithm>
#include <cmath>

namespace negaflow::imaging::detail {

/// 비브런스 배율입니다. 채도가 낮은 색을 먼저 바꾸고 붉은 쪽(피부)은 덜 바꿉니다.
/// macOS `vibranceKeepingLuma` 커널, HLSL `VibranceFactor` 와 같은 식입니다.
[[nodiscard]] inline float vibrance_factor(
    const float red,
    const float green,
    const float blue,
    const float amount) noexcept {
    const float high = std::max({red, green, blue});
    const float low = std::min({red, green, blue});
    const float grayness = std::clamp(low / std::max(high, 1.0e-6F), 0.0F, 1.0F);
    const float warmth =
        std::clamp((red - green) / std::max(high - low, 1.0e-6F), 0.0F, 1.0F);
    const float strength = amount > 0.0F
        ? 2.3F * std::sqrt(grayness) * (1.0F - (0.6F * warmth))
        : 0.75F * (1.0F - (0.36F * warmth)) * (1.0F - (0.26F * grayness));
    return 1.0F + (amount * strength);
}

/// Rec.709 휘도를 지키며 채도만 바꿉니다. 키우는 쪽은 채널이 0 또는 1 에 닿기 전에 접습니다.
/// 흐린 장면 보정, 컬러 모델 슬라이더, 스캐너 프로파일이 함께 씁니다.
inline void apply_vibrance_to_channels(
    float& red,
    float& green,
    float& blue,
    const float amount) noexcept {
    const float luma = (0.2126F * red) + (0.7152F * green) + (0.0722F * blue);
    const float chroma_red = red - luma;
    const float chroma_green = green - luma;
    const float chroma_blue = blue - luma;
    const float scale = bounded_chroma_scale(
        vibrance_factor(red, green, blue, amount),
        luma, chroma_red, chroma_green, chroma_blue);
    red = luma + (chroma_red * scale);
    green = luma + (chroma_green * scale);
    blue = luma + (chroma_blue * scale);
}

}  // namespace negaflow::imaging::detail
