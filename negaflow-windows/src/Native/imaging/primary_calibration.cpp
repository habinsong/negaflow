#include "negaflow/imaging/primary_calibration.h"

#include "perceptual_color.h"

#include "negaflow/core/pointwise.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>

namespace negaflow::imaging {
namespace {

using namespace perceptual_color;

constexpr float identity_epsilon = 1.0e-4F;
constexpr float band_width = 0.22F;
constexpr float hue_shift_scale = 0.08F;
constexpr float gate_low = 0.03F;
constexpr float gate_high = 0.16F;
constexpr std::array<float, 3> primary_centers{
    0.0F,
    0.333333F,
    0.666667F,
};

struct PreparedControls final {
    std::array<float, 3> hue;
    std::array<float, 3> saturation;
    bool perceptual;
};

[[nodiscard]] PreparedControls prepare_controls(
    const PrimaryCalibrationParameters& parameters) noexcept {
    return {
        {parameters.red_hue, parameters.green_hue, parameters.blue_hue},
        {
            parameters.red_saturation,
            parameters.green_saturation,
            parameters.blue_saturation,
        },
        parameters.perceptual,
    };
}

[[nodiscard]] negaflow::core::KernelStatus validate_parameters(
    const PrimaryCalibrationParameters& parameters) noexcept {
    for (const float value : {
             parameters.red_hue,
             parameters.red_saturation,
             parameters.green_hue,
             parameters.green_saturation,
             parameters.blue_hue,
             parameters.blue_saturation,
         }) {
        if (!std::isfinite(value)) {
            return negaflow::core::KernelStatus::non_finite_parameter;
        }
        if (value < -1.0F || value > 1.0F) {
            return negaflow::core::KernelStatus::invalid_parameter;
        }
    }
    return negaflow::core::KernelStatus::ok;
}

struct PrimaryShift final {
    float hue;
    float saturation;
};

// 세 원색(0/120/240°) 슬라이더를 한 색조에서 섞은 값입니다.
[[nodiscard]] PrimaryShift primary_shift(
    const float hue,
    const PreparedControls& controls) noexcept {
    float weight_sum = 0.0F;
    PrimaryShift shift{0.0F, 0.0F};
    for (std::size_t index = 0U; index < primary_centers.size(); ++index) {
        float distance = std::abs(hue - primary_centers[index]);
        distance = std::min(distance, 1.0F - distance);
        const float weight = std::max(0.0F, 1.0F - (distance / band_width));
        weight_sum += weight;
        shift.hue += weight * controls.hue[index];
        shift.saturation += weight * controls.saturation[index];
    }
    if (weight_sum > identity_epsilon) {
        shift.hue /= weight_sum;
        shift.saturation /= weight_sum;
    }
    return shift;
}

// 필름 룩 프리셋의 캘리브레이션입니다(macOS `calibrationPrimaries`). 프리셋은 감마로 바꾼 값을
// 넘깁니다.
[[nodiscard]] Rgb apply_preset_pixel(
    const Rgb source,
    const PreparedControls& controls) noexcept {
    Hsl hsl = rgb_to_hsl(unit(source));
    const PrimaryShift shift = primary_shift(hsl.hue, controls);
    const float gate = smoothstep(gate_low, gate_high, hsl.saturation);
    hsl.hue = wrap_hue(hsl.hue + (shift.hue * hue_shift_scale * gate));
    hsl.saturation = std::clamp(
        hsl.saturation * (1.0F + (shift.saturation * gate)),
        0.0F,
        1.0F);
    return unit(hsl_to_rgb(hsl));
}

// 사용자 슬라이더입니다(macOS `calibrationPerceptual`). 색조와 채도의 식은 컬러 믹서와 같고 밴드만
// 넓습니다.
[[nodiscard]] Rgb apply_slider_pixel(
    const Rgb source,
    const PreparedControls& controls) noexcept {
    const Rgb bounded = unit(source);
    const Rgb encoded = encode(bounded);
    const float gate = hue_confidence(encoded);
    if (gate <= 0.0F) {
        return source;
    }
    const Hsl hsl = rgb_to_hsl(encoded);
    PrimaryShift shift = primary_shift(hsl.hue, controls);
    shift.hue *= gate;
    shift.saturation *= gate;
    Rgb result = bounded;
    if (std::abs(shift.hue) > control_epsilon) {
        result = rotate_hue_keeping_lightness(
            result,
            decode(hsl_to_rgb({
                wrap_hue(hsl.hue + shift.hue * hue_shift_scale),
                hsl.saturation,
                hsl.lightness,
            })));
    }
    if (std::abs(shift.saturation) > control_epsilon) {
        result = scale_chroma(result, 1.0F + shift.saturation);
    }
    return restore_outside(result, source, bounded);
}

}  // namespace

bool has_primary_calibration_change(
    const PrimaryCalibrationParameters& parameters) noexcept {
    for (const float value : {
             parameters.red_hue,
             parameters.red_saturation,
             parameters.green_hue,
             parameters.green_saturation,
             parameters.blue_hue,
             parameters.blue_saturation,
         }) {
        if (std::abs(value) >= identity_epsilon) {
            return true;
        }
    }
    return false;
}

bool valid_primary_calibration_parameters(
    const PrimaryCalibrationParameters& parameters) noexcept {
    return validate_parameters(parameters) == negaflow::core::KernelStatus::ok;
}

negaflow::core::KernelStatus apply_primary_calibration(
    const negaflow::core::ConstImageView input,
    const negaflow::core::ImageView output,
    const PrimaryCalibrationParameters& parameters) noexcept {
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

    if (!has_primary_calibration_change(parameters)) {
        negaflow::core::copy_validated_rows(input, output);
        return negaflow::core::KernelStatus::ok;
    }

    const PreparedControls controls = prepare_controls(parameters);
    return negaflow::core::transform_validated_pointwise(
        input,
        output,
        [&controls](const negaflow::core::Rgba32F source) noexcept {
            const Rgb color{source.red, source.green, source.blue};
            const Rgb result = controls.perceptual ? apply_slider_pixel(color, controls)
                                                   : apply_preset_pixel(color, controls);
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
