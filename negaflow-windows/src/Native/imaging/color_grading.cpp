#include "negaflow/imaging/color_grading.h"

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
constexpr float tint_scale = 0.75F;
constexpr float luminance_scale = 0.22F;

struct PreparedRegion final {
    Rgb offset;
};

[[nodiscard]] Rgb hsv_tint(
    const float hue_degrees,
    const float saturation) noexcept {
    const double hue = static_cast<double>(hue_degrees) / 360.0;
    const double wrapped = std::fmod(std::fmod(hue, 1.0) + 1.0, 1.0) * 6.0;
    const int sector = static_cast<int>(wrapped);
    const double fraction = wrapped - static_cast<double>(sector);
    const double p = 0.0;
    const double q = 1.0 - fraction;
    const double t = fraction;

    std::array<double, 3> rgb{};
    switch (sector % 6) {
        case 0:
            rgb = {1.0, t, p};
            break;
        case 1:
            rgb = {q, 1.0, p};
            break;
        case 2:
            rgb = {p, 1.0, t};
            break;
        case 3:
            rgb = {p, q, 1.0};
            break;
        case 4:
            rgb = {t, p, 1.0};
            break;
        default:
            rgb = {1.0, p, q};
            break;
    }

    const double amount = static_cast<double>(saturation);
    return {
        static_cast<float>(rgb[0] * amount),
        static_cast<float>(rgb[1] * amount),
        static_cast<float>(rgb[2] * amount),
    };
}

// `luminance` 는 프리셋에서만 색과 합쳐집니다. 사용자 슬라이더는 광도를 따로 겁니다.
[[nodiscard]] PreparedRegion prepare_region(
    const ColorGradeRegion& region,
    const float luminance) noexcept {
    const Rgb tint = hsv_tint(region.hue_degrees, region.saturation);
    const float tint_luma = luma(tint);
    const float luminance_offset = luminance * luminance_scale;
    return {
        {
            ((tint.red - tint_luma) * tint_scale) + luminance_offset,
            ((tint.green - tint_luma) * tint_scale) + luminance_offset,
            ((tint.blue - tint_luma) * tint_scale) + luminance_offset,
        },
    };
}

[[nodiscard]] float apply_region_channel(
    const float source,
    const float weight,
    const float offset) noexcept {
    return source + (weight * offset);
}

// 필름 룩 프리셋의 그레이딩입니다(macOS `colorGrade`). 프리셋은 감마로 바꾼 값을 넘깁니다.
[[nodiscard]] Rgb apply_preset_pixel(
    const Rgb source,
    const PreparedRegion& shadows,
    const PreparedRegion& midtones,
    const PreparedRegion& highlights,
    const float pivot,
    const float width) noexcept {
    const float source_luma = luma(source);
    const float transition = smoothstep(
        pivot - width,
        pivot + width,
        source_luma);
    const float shadow_weight = 1.0F - transition;
    const float highlight_weight = transition;
    const float midtone_weight = std::clamp(
        1.0F - (std::abs(source_luma - pivot) / width),
        0.0F,
        1.0F);

    Rgb result = source;
    result.red = apply_region_channel(
        result.red,
        shadow_weight,
        shadows.offset.red);
    result.green = apply_region_channel(
        result.green,
        shadow_weight,
        shadows.offset.green);
    result.blue = apply_region_channel(
        result.blue,
        shadow_weight,
        shadows.offset.blue);

    result.red = apply_region_channel(
        result.red,
        midtone_weight,
        midtones.offset.red);
    result.green = apply_region_channel(
        result.green,
        midtone_weight,
        midtones.offset.green);
    result.blue = apply_region_channel(
        result.blue,
        midtone_weight,
        midtones.offset.blue);

    result.red = apply_region_channel(
        result.red,
        highlight_weight,
        highlights.offset.red);
    result.green = apply_region_channel(
        result.green,
        highlight_weight,
        highlights.offset.green);
    result.blue = apply_region_channel(
        result.blue,
        highlight_weight,
        highlights.offset.blue);
    return unit(result);
}

[[nodiscard]] float grade_bump(
    const float tone,
    const float pivot,
    const float width) noexcept {
    const float reach =
        tone < pivot ? std::min(width, pivot) : std::min(width, 1.0F - pivot);
    const float u = std::clamp((tone - pivot) / reach, -1.0F, 1.0F);
    const float s = 1.5F * u - 0.5F * u * u * u;
    return 1.0F - s * s;
}

// 사용자 슬라이더입니다(macOS `colorGradePerceptual`). 영역은 sRGB 인코딩 휘도로 가릅니다 — 선형
// 휘도로 가르면 중간 회색이 Shadows 100% 입니다. 광도를 먼저 옮기고 그 위에 색을 입힙니다.
//
// 광도: 어두운 영역 → 중간 → 밝은 영역 순서로 앞 단계의 결과에 차례로 겁니다. 단계마다 기울기가
// 0 보다 크므로 어떤 조합에서도 톤이 뒤집히지 않습니다. 영역 폭의 하한 0.36 과 중간 봉우리의 높이는
// 그 조건에서 나옵니다(높이 × 1.552 / 폭 < 1). 어두운 영역을 내리는 쪽은 검정에, 밝은 영역을 올리는
// 쪽은 흰색에 다가갈수록 줄어 끝에서 뭉개지지 않습니다.
//
// 색: 휘도를 바꾸지 않습니다. 회색 축에서 낼 수 있는 만큼으로 접으므로 검정과 흰색은 그대로입니다.
[[nodiscard]] Rgb apply_slider_pixel(
    const Rgb source,
    const ColorGradingSetup& setup) noexcept {
    const Rgb bounded = unit(source);
    const Rgb encoded = encode(bounded);
    const float y = luma(encoded);
    const float pivot = setup.pivot;

    const float tone_width = std::max(setup.width, 0.36F);
    const float shadow_light = setup.zone_luminance[0];
    const float midtone_light = setup.zone_luminance[1];
    const float highlight_light = setup.zone_luminance[2];
    float t = y;
    t += luminance_scale * shadow_light *
         (1.0F - smoothstep(pivot - tone_width, pivot + tone_width, t)) *
         (shadow_light < 0.0F ? std::min(1.0F, t / 0.4F) : 1.0F);
    t += std::min(luminance_scale, std::min(pivot, 1.0F - pivot) / 1.6F) * midtone_light *
         grade_bump(t, pivot, tone_width);
    t += luminance_scale * highlight_light *
         smoothstep(pivot - tone_width, pivot + tone_width, t) *
         (highlight_light > 0.0F ? std::min(1.0F, (1.0F - t) / 0.4F) : 1.0F);
    t = std::clamp(t, 0.0F, 1.0F);
    const bool lifted = t >= y;
    const float ratio =
        lifted ? (1.0F - t) / std::max(1.0F - y, 1.0e-6F) : t / std::max(y, 1.0e-6F);
    const auto relight = [lifted, ratio](const float value) noexcept {
        return lifted ? 1.0F - (1.0F - value) * ratio : value * ratio;
    };
    const Rgb lit{relight(encoded.red), relight(encoded.green), relight(encoded.blue)};

    const float bright = smoothstep(pivot - setup.width, pivot + setup.width, y);
    const float dark = 1.0F - bright;
    const float middle = 4.0F * bright * dark;
    const auto tint_channel = [&](const int channel) noexcept {
        return dark * setup.shadow_offset[channel] + middle * setup.midtone_offset[channel] +
               bright * setup.highlight_offset[channel];
    };
    const Rgb tint{tint_channel(0), tint_channel(1), tint_channel(2)};
    const float room =
        std::min(chroma_scale_headroom(t, tint.red, tint.green, tint.blue), 1.0e4F);
    const float knee = bounded_chroma_knee_fraction * room;
    const float rest = room - knee;
    const float amount = knee >= 1.0F ? 1.0F
        : rest > 1.0e-6F ? knee + rest * (1.0F - std::exp(-(1.0F - knee) / rest))
                         : knee;
    const Rgb chroma{
        lit.red + tint.red * amount - t,
        lit.green + tint.green * amount - t,
        lit.blue + tint.blue * amount - t,
    };
    const float fold =
        std::min(1.0F, chroma_scale_headroom(t, chroma.red, chroma.green, chroma.blue));
    const Rgb tinted = decode(unit({
        t + chroma.red * fold,
        t + chroma.green * fold,
        t + chroma.blue * fold,
    }));
    // 색을 입히기 전의 선형 휘도로 되돌립니다.
    const float before = luma(decode(unit(lit)));
    const float after = luma(tinted);
    const bool brighter = after > before;
    const float back = brighter ? before / std::max(after, 1.0e-9F)
                                : (1.0F - before) / std::max(1.0F - after, 1.0e-9F);
    const auto settle = [brighter, back](const float value) noexcept {
        return brighter ? value * back : 1.0F - (1.0F - value) * back;
    };
    return restore_outside(
        {settle(tinted.red), settle(tinted.green), settle(tinted.blue)}, source, bounded);
}

[[nodiscard]] negaflow::core::KernelStatus validate_parameters(
    const ColorGradingParameters& parameters) noexcept {
    for (const auto* const region : {
             &parameters.shadows,
             &parameters.midtones,
             &parameters.highlights,
         }) {
        if (!std::isfinite(region->hue_degrees) ||
            !std::isfinite(region->saturation) ||
            !std::isfinite(region->luminance)) {
            return negaflow::core::KernelStatus::non_finite_parameter;
        }
        if (region->hue_degrees < 0.0F || region->hue_degrees > 360.0F ||
            region->saturation < 0.0F || region->saturation > 1.0F ||
            region->luminance < -1.0F || region->luminance > 1.0F) {
            return negaflow::core::KernelStatus::invalid_parameter;
        }
    }
    if (!std::isfinite(parameters.blending) ||
        !std::isfinite(parameters.balance)) {
        return negaflow::core::KernelStatus::non_finite_parameter;
    }
    if (parameters.blending < 0.0F || parameters.blending > 1.0F ||
        parameters.balance < -1.0F || parameters.balance > 1.0F) {
        return negaflow::core::KernelStatus::invalid_parameter;
    }
    return negaflow::core::KernelStatus::ok;
}

[[nodiscard]] bool region_has_change(const ColorGradeRegion& region) noexcept {
    return region.saturation > identity_epsilon ||
           std::abs(region.luminance) > identity_epsilon;
}

}  // namespace

ColorGradingSetup prepare_color_grading(
    const ColorGradingParameters& parameters) noexcept {
    const auto region = [&parameters](const ColorGradeRegion& zone) noexcept {
        return prepare_region(zone, parameters.perceptual ? 0.0F : zone.luminance);
    };
    const PreparedRegion shadows = region(parameters.shadows);
    const PreparedRegion midtones = region(parameters.midtones);
    const PreparedRegion highlights = region(parameters.highlights);
    ColorGradingSetup setup{};
    setup.shadow_offset[0] = shadows.offset.red;
    setup.shadow_offset[1] = shadows.offset.green;
    setup.shadow_offset[2] = shadows.offset.blue;
    setup.midtone_offset[0] = midtones.offset.red;
    setup.midtone_offset[1] = midtones.offset.green;
    setup.midtone_offset[2] = midtones.offset.blue;
    setup.highlight_offset[0] = highlights.offset.red;
    setup.highlight_offset[1] = highlights.offset.green;
    setup.highlight_offset[2] = highlights.offset.blue;
    setup.pivot = std::clamp(0.5F + (parameters.balance * 0.30F), 0.15F, 0.85F);
    setup.width =
        (0.10F * (1.0F - parameters.blending)) + (0.50F * parameters.blending);
    if (parameters.perceptual) {
        setup.zone_luminance[0] = parameters.shadows.luminance;
        setup.zone_luminance[1] = parameters.midtones.luminance;
        setup.zone_luminance[2] = parameters.highlights.luminance;
    }
    setup.perceptual = parameters.perceptual;
    return setup;
}

bool has_color_grading_change(
    const ColorGradingParameters& parameters) noexcept {
    return region_has_change(parameters.shadows) ||
           region_has_change(parameters.midtones) ||
           region_has_change(parameters.highlights);
}

bool valid_color_grading_parameters(
    const ColorGradingParameters& parameters) noexcept {
    return validate_parameters(parameters) == negaflow::core::KernelStatus::ok;
}

negaflow::core::KernelStatus apply_color_grading(
    const negaflow::core::ConstImageView input,
    const negaflow::core::ImageView output,
    const ColorGradingParameters& parameters) noexcept {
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

    if (!has_color_grading_change(parameters)) {
        negaflow::core::copy_validated_rows(input, output);
        return negaflow::core::KernelStatus::ok;
    }

    // 준비 계산은 `prepare_color_grading` 한 곳에만 둡니다 — GPU 경로도 같은 것을 씁니다.
    const ColorGradingSetup setup = prepare_color_grading(parameters);
    const PreparedRegion shadows{
        {setup.shadow_offset[0], setup.shadow_offset[1], setup.shadow_offset[2]}};
    const PreparedRegion midtones{
        {setup.midtone_offset[0], setup.midtone_offset[1], setup.midtone_offset[2]}};
    const PreparedRegion highlights{
        {setup.highlight_offset[0], setup.highlight_offset[1], setup.highlight_offset[2]}};
    return negaflow::core::transform_validated_pointwise(
        input,
        output,
        [shadows, midtones, highlights, setup](
            const negaflow::core::Rgba32F source) noexcept {
            const Rgb color{source.red, source.green, source.blue};
            const Rgb result = setup.perceptual
                ? apply_slider_pixel(color, setup)
                : apply_preset_pixel(
                      color, shadows, midtones, highlights, setup.pivot, setup.width);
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
