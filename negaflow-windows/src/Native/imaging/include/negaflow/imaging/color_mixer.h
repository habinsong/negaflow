#pragma once

#include "negaflow/core/pixel.h"

#include <array>
#include <cstddef>
#include <cstdint>

namespace negaflow::imaging {

inline constexpr char color_mixer_algorithm_version[] =
    "chromabase-color-mixer-v2";
inline constexpr std::size_t color_mixer_band_count = 8U;

enum class ColorMixerBand : std::uint8_t {
    red = 0,
    orange,
    yellow,
    green,
    aqua,
    blue,
    purple,
    magenta,
};

struct ColorMixerParameters final {
    std::array<float, color_mixer_band_count> hue{};
    std::array<float, color_mixer_band_count> saturation{};
    std::array<float, color_mixer_band_count> luminance{};
    // 사용자 슬라이더는 true(macOS `colorMixerPerceptual`), 디지털 필름 룩 프리셋은 그 값이
    // 설계된 식을 쓰는 false(`colorMixerHSL`)입니다.
    bool perceptual{true};
};

[[nodiscard]] bool has_color_mixer_change(
    const ColorMixerParameters& parameters) noexcept;
[[nodiscard]] bool valid_color_mixer_parameters(
    const ColorMixerParameters& parameters) noexcept;

// Input/output is extended-linear sRGB. An active mixer follows the macOS
// bounded HSL boundary by clamping RGB to [0, 1] before its transform; alpha is
// preserved. Input and output may alias.
[[nodiscard]] negaflow::core::KernelStatus apply_color_mixer(
    negaflow::core::ConstImageView input,
    negaflow::core::ImageView output,
    const ColorMixerParameters& parameters) noexcept;

}  // namespace negaflow::imaging
