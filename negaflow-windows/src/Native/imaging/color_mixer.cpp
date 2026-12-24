#include "negaflow/imaging/color_mixer.h"

#include "perceptual_color.h"

#include "negaflow/core/pointwise.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>

namespace negaflow::imaging {
namespace {

using namespace perceptual_color;

constexpr float identity_epsilon = 1.0e-4F;
constexpr float band_width = 0.14F;
constexpr float hue_shift_scale = 0.0833F;
constexpr float luminance_shift_scale = 0.16F;
constexpr float gate_low = 0.04F;
constexpr float gate_high = 0.18F;
// 사용자 슬라이더의 밴드 중심입니다. 끝의 1 은 다시 빨강입니다.
constexpr std::array<float, color_mixer_band_count + 1U> slider_centers{
    0.0F, 1.0F / 12.0F, 1.0F / 6.0F, 1.0F / 3.0F, 0.5F,
    2.0F / 3.0F, 0.75F, 5.0F / 6.0F, 1.0F,
};
// 아래는 필름 룩 프리셋의 값입니다.
constexpr std::array<float, color_mixer_band_count> band_centers{
    0.0F,
    0.083333F,
    0.166667F,
    0.333333F,
    0.5F,
    0.666667F,
    0.75F,
    0.833333F,
};

[[nodiscard]] negaflow::core::KernelStatus validate_parameters(
    const ColorMixerParameters& parameters) noexcept {
    for (const auto* const controls : {
             &parameters.hue,
             &parameters.saturation,
             &parameters.luminance,
         }) {
        for (const float value : *controls) {
            if (!std::isfinite(value)) {
                return negaflow::core::KernelStatus::non_finite_parameter;
            }
            if (value < -1.0F || value > 1.0F) {
                return negaflow::core::KernelStatus::invalid_parameter;
            }
        }
    }
    return negaflow::core::KernelStatus::ok;
}

// 필름 룩 프리셋의 믹서입니다(macOS `colorMixerHSL`). 프리셋 값은 이 식에 맞춰 설계돼 있습니다.
[[nodiscard]] Rgb apply_preset_pixel(
    const Rgb source,
    const ColorMixerParameters& parameters) noexcept {
    Hsl hsl = rgb_to_hsl(unit(source));

    float weight_sum = 0.0F;
    float hue_shift = 0.0F;
    float saturation_factor = 0.0F;
    float luminance_factor = 0.0F;
    for (std::size_t index = 0U; index < band_centers.size(); ++index) {
        float distance = std::abs(hsl.hue - band_centers[index]);
        distance = std::min(distance, 1.0F - distance);
        const float weight = std::max(0.0F, 1.0F - (distance / band_width));
        weight_sum += weight;
        hue_shift += weight * parameters.hue[index];
        saturation_factor += weight * parameters.saturation[index];
        luminance_factor += weight * parameters.luminance[index];
    }
    if (weight_sum > identity_epsilon) {
        hue_shift /= weight_sum;
        saturation_factor /= weight_sum;
        luminance_factor /= weight_sum;
    }

    const float gate = smoothstep(gate_low, gate_high, hsl.saturation);
    hsl.hue = wrap_hue(hsl.hue + (hue_shift * hue_shift_scale * gate));
    hsl.saturation = std::clamp(
        hsl.saturation * (1.0F + (saturation_factor * gate)),
        0.0F,
        1.0F);
    hsl.lightness = std::clamp(
        hsl.lightness + (luminance_factor * luminance_shift_scale * gate),
        0.0F,
        1.0F);
    return unit(hsl_to_rgb(hsl));
}

// 사용자 슬라이더입니다(macOS `colorMixerPerceptual`). 색을 고르는 기준은 sRGB 인코딩 값의 HSL
// 색조입니다 — 선형 값의 색상환은 sRGB 주황(30°)을 13° 에 둡니다.
//   밴드 : 이웃한 두 색 중심 사이의 선형 보간. 중심 색에는 그 슬라이더가 100% 걸립니다.
//   색조 : ±30°. 밝기와 채도는 그대로입니다.
//   채도 : 휘도를 지키는 chroma 배율. −1 이면 같은 휘도의 회색입니다.
//   광도 : 인코딩 HSL 밝기를 남은 거리의 32% 까지 옮깁니다. 거리에 비례하므로 어두운 색이 검정으로
//          뭉개지지 않습니다.
[[nodiscard]] Rgb apply_slider_pixel(
    const Rgb source,
    const ColorMixerParameters& parameters) noexcept {
    const Rgb bounded = unit(source);
    const Rgb encoded = encode(bounded);
    const float gate = hue_confidence(encoded);
    if (gate <= 0.0F) {
        return source;
    }
    const Hsl hsl = rgb_to_hsl(encoded);
    std::size_t low = 0U;
    while (low + 1U < color_mixer_band_count && hsl.hue >= slider_centers[low + 1U]) {
        ++low;
    }
    const std::size_t high = (low + 1U) % color_mixer_band_count;
    const float along = std::clamp(
        (hsl.hue - slider_centers[low]) / (slider_centers[low + 1U] - slider_centers[low]),
        0.0F,
        1.0F);
    const float turn = mix(parameters.hue[low], parameters.hue[high], along) * gate / 12.0F;
    const float depth = mix(parameters.saturation[low], parameters.saturation[high], along) * gate;
    const float light =
        mix(parameters.luminance[low], parameters.luminance[high], along) * gate * 0.32F;

    Rgb result = bounded;
    if (std::abs(turn) > control_epsilon) {
        result = rotate_hue_keeping_lightness(
            result,
            decode(hsl_to_rgb({wrap_hue(hsl.hue + turn), hsl.saturation, hsl.lightness})));
    }
    if (std::abs(depth) > control_epsilon) {
        result = scale_chroma(result, 1.0F + depth);
    }
    if (std::abs(light) > control_epsilon) {
        Hsl moved = rgb_to_hsl(encode(unit(result)));
        moved.lightness +=
            light * (light < 0.0F ? moved.lightness : 1.0F - moved.lightness);
        result = decode(unit(hsl_to_rgb(moved)));
    }
    return restore_outside(result, source, bounded);
}

}  // namespace

bool has_color_mixer_change(const ColorMixerParameters& parameters) noexcept {
    for (const auto* const controls : {
             &parameters.hue,
             &parameters.saturation,
             &parameters.luminance,
         }) {
        for (const float value : *controls) {
            if (std::abs(value) >= identity_epsilon) {
                return true;
            }
        }
    }
    return false;
}

bool valid_color_mixer_parameters(
    const ColorMixerParameters& parameters) noexcept {
    return validate_parameters(parameters) == negaflow::core::KernelStatus::ok;
}

negaflow::core::KernelStatus apply_color_mixer(
    const negaflow::core::ConstImageView input,
    const negaflow::core::ImageView output,
    const ColorMixerParameters& parameters) noexcept {
    const negaflow::core::KernelStatus parameter_status =
        validate_parameters(parameters);
    if (parameter_status != negaflow::core::KernelStatus::ok) {
        return parameter_status;
    }
    const negaflow::core::KernelStatus compatibility_status =
        negaflow::core::validate_compatible_views(input, output);
    if (compatibility_status != negaflow::core::KernelStatus::ok) {
        return compatibility_status;
    }
    const negaflow::core::KernelStatus input_status =
        negaflow::core::validate_finite_pixels(input);
    if (input_status != negaflow::core::KernelStatus::ok) {
        return input_status;
    }

    if (!has_color_mixer_change(parameters)) {
        negaflow::core::copy_validated_rows(input, output);
        return negaflow::core::KernelStatus::ok;
    }

    return negaflow::core::transform_validated_pointwise(
        input,
        output,
        [&parameters](const negaflow::core::Rgba32F source) noexcept {
            const Rgb color{source.red, source.green, source.blue};
            const Rgb result = parameters.perceptual ? apply_slider_pixel(color, parameters)
                                                     : apply_preset_pixel(color, parameters);
            return negaflow::core::Rgba32F{
                result.red,
                result.green,
                result.blue,
                source.alpha,
            };
        },
        12);
}

}  // namespace negaflow::imaging
