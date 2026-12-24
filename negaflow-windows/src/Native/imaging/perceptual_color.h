#pragma once

#include "negaflow/color/srgb_transfer.h"
#include "negaflow/imaging/bounded_chroma_scale.h"

#include <algorithm>
#include <cmath>

// 컬러 믹서와 캘리브레이션이 함께 쓰는 색 계산입니다. macOS 는
// `ChromabaseMetalKernels+Prelude.swift`, HLSL 은 `perceptual_color.hlsli` 가 같은 식입니다.
namespace negaflow::imaging::perceptual_color {

inline constexpr float chroma_epsilon = 1.0e-5F;
// 이보다 작은 조절은 그 단계를 건너뜁니다.
inline constexpr float control_epsilon = 1.0e-6F;

struct Rgb final {
    float red;
    float green;
    float blue;
};

struct Hsl final {
    float hue;
    float saturation;
    float lightness;
};

[[nodiscard]] inline float smoothstep(
    const float lower,
    const float upper,
    const float value) noexcept {
    const float t = std::clamp((value - lower) / (upper - lower), 0.0F, 1.0F);
    return t * t * (3.0F - (2.0F * t));
}

[[nodiscard]] inline float mix(const float from, const float to, const float along) noexcept {
    return from + (to - from) * along;
}

[[nodiscard]] inline float luma(const Rgb color) noexcept {
    return (color.red * 0.2126F) + (color.green * 0.7152F) + (color.blue * 0.0722F);
}

[[nodiscard]] inline Rgb unit(const Rgb color) noexcept {
    return {
        std::clamp(color.red, 0.0F, 1.0F),
        std::clamp(color.green, 0.0F, 1.0F),
        std::clamp(color.blue, 0.0F, 1.0F),
    };
}

[[nodiscard]] inline Rgb encode(const Rgb color) noexcept {
    return {
        negaflow::color::linear_to_srgb_encoded(color.red),
        negaflow::color::linear_to_srgb_encoded(color.green),
        negaflow::color::linear_to_srgb_encoded(color.blue),
    };
}

[[nodiscard]] inline Rgb decode(const Rgb color) noexcept {
    return {
        negaflow::color::srgb_encoded_to_linear(color.red),
        negaflow::color::srgb_encoded_to_linear(color.green),
        negaflow::color::srgb_encoded_to_linear(color.blue),
    };
}

// 보정한 색에 [0,1] 밖으로 나가 있던 몫(광색역 음수, 1.0 넘는 하이라이트)을 다시 더합니다.
[[nodiscard]] inline Rgb restore_outside(
    const Rgb adjusted,
    const Rgb source,
    const Rgb bounded) noexcept {
    return {
        adjusted.red + (source.red - bounded.red),
        adjusted.green + (source.green - bounded.green),
        adjusted.blue + (source.blue - bounded.blue),
    };
}

[[nodiscard]] inline Hsl rgb_to_hsl(const Rgb color) noexcept {
    const float maximum = std::max(color.red, std::max(color.green, color.blue));
    const float minimum = std::min(color.red, std::min(color.green, color.blue));
    const float lightness = (maximum + minimum) * 0.5F;
    const float difference = maximum - minimum;

    Hsl result{0.0F, 0.0F, lightness};
    if (difference <= chroma_epsilon) {
        return result;
    }

    result.saturation = lightness > 0.5F
        ? difference / (2.0F - maximum - minimum)
        : difference / (maximum + minimum);
    if (maximum == color.red) {
        result.hue = (color.green - color.blue) / difference;
        if (color.green < color.blue) {
            result.hue += 6.0F;
        }
    } else if (maximum == color.green) {
        result.hue = ((color.blue - color.red) / difference) + 2.0F;
    } else {
        result.hue = ((color.red - color.green) / difference) + 4.0F;
    }
    result.hue /= 6.0F;
    return result;
}

[[nodiscard]] inline float hue_to_rgb(
    const float lower,
    const float upper,
    float hue) noexcept {
    if (hue < 0.0F) {
        hue += 1.0F;
    }
    if (hue > 1.0F) {
        hue -= 1.0F;
    }
    if (hue < (1.0F / 6.0F)) {
        return lower + ((upper - lower) * 6.0F * hue);
    }
    if (hue < 0.5F) {
        return upper;
    }
    if (hue < (2.0F / 3.0F)) {
        return lower + ((upper - lower) * ((2.0F / 3.0F) - hue) * 6.0F);
    }
    return lower;
}

[[nodiscard]] inline Rgb hsl_to_rgb(const Hsl color) noexcept {
    if (color.saturation < chroma_epsilon) {
        return {color.lightness, color.lightness, color.lightness};
    }
    const float upper = color.lightness < 0.5F
        ? color.lightness * (1.0F + color.saturation)
        : color.lightness + color.saturation -
              (color.lightness * color.saturation);
    const float lower = (2.0F * color.lightness) - upper;
    return {
        hue_to_rgb(lower, upper, color.hue + (1.0F / 3.0F)),
        hue_to_rgb(lower, upper, color.hue),
        hue_to_rgb(lower, upper, color.hue - (1.0F / 3.0F)),
    };
}

struct Oklab final {
    float lightness;
    float a;
    float b;
};

[[nodiscard]] inline Oklab linear_to_oklab(const Rgb color) noexcept {
    const auto root = [](const float value) noexcept {
        return std::cbrt(std::max(value, 1.0e-12F));
    };
    const float l = root(
        0.4122214708F * color.red + 0.5363325363F * color.green + 0.0514459929F * color.blue);
    const float m = root(
        0.2119034982F * color.red + 0.6806995451F * color.green + 0.1073969566F * color.blue);
    const float s = root(
        0.0883024619F * color.red + 0.2817188376F * color.green + 0.6299787005F * color.blue);
    return {
        0.2104542553F * l + 0.7936177850F * m - 0.0040720468F * s,
        1.9779984951F * l - 2.4285922050F * m + 0.4505937099F * s,
        0.0259040371F * l + 0.7827717662F * m - 0.8086757660F * s,
    };
}

[[nodiscard]] inline Rgb oklab_to_linear(const Oklab color) noexcept {
    const auto cube = [](const float value) noexcept { return value * value * value; };
    const float l = cube(color.lightness + 0.3963377774F * color.a + 0.2158037573F * color.b);
    const float m = cube(color.lightness - 0.1055613458F * color.a - 0.0638541728F * color.b);
    const float s = cube(color.lightness - 0.0894841775F * color.a - 1.2914855480F * color.b);
    return {
        4.0767416621F * l - 3.3077115913F * m + 0.2309699292F * s,
        -1.2684380046F * l + 2.6097574011F * m - 0.3413193965F * s,
        -0.0041960863F * l - 0.7034186147F * m + 1.7076147010F * s,
    };
}

// 색조만 `target` 의 것으로 바꾸고 밝기(Oklab L)와 채도(C)는 `source` 의 것을 지킵니다. HSL 에서
// 색조를 돌리면 순노랑이 주황이 되며 L* 가 97 → 75 로 떨어집니다. 그 색조에서 낼 수 없는 채도면 회색
// 축의 한 점을 향해 줄입니다. RGB 입방체는 볼록해서 안쪽 점에서 쏜 선은 경계를 한 번만 지나므로
// 화소가 조금 바뀌면 결과도 조금 바뀝니다. 회색 점은 밝기를 지키는 쪽과 채도를 지키는 쪽 사이입니다
// (Ottosson "Gamut clipping", adaptive L0, alpha = 0.5). 입력은 [0,1] 안입니다.
[[nodiscard]] inline Rgb rotate_hue_keeping_lightness(
    const Rgb source,
    const Rgb target) noexcept {
    const Oklab lab = linear_to_oklab(source);
    const Oklab aim = linear_to_oklab(target);
    const float chroma = std::sqrt(lab.a * lab.a + lab.b * lab.b);
    const float scale = chroma / std::max(std::sqrt(aim.a * aim.a + aim.b * aim.b), 1.0e-6F);
    const Rgb wanted = oklab_to_linear({lab.lightness, aim.a * scale, aim.b * scale});
    const float distance = lab.lightness - 0.5F;
    const float edge = 0.5F + std::abs(distance) + 0.5F * chroma;
    const float fold =
        edge - std::sqrt(std::max(edge * edge - 2.0F * std::abs(distance), 0.0F));
    const float anchor = 0.5F * (1.0F + (distance < 0.0F ? -fold : fold));
    const float gray = std::clamp(anchor * anchor * anchor, 0.0F, 1.0F);
    float reach = 1.0F;
    for (const float channel : {wanted.red, wanted.green, wanted.blue}) {
        const float ray = channel - gray;
        if (ray > 1.0e-7F) {
            reach = std::min(reach, (1.0F - gray) / ray);
        } else if (ray < -1.0e-7F) {
            reach = std::min(reach, -gray / ray);
        }
    }
    return unit({
        gray + (wanted.red - gray) * reach,
        gray + (wanted.green - gray) * reach,
        gray + (wanted.blue - gray) * reach,
    });
}

// 휘도를 지키며 chroma 를 `factor` 배 합니다. −1 슬라이더(factor 0)는 같은 휘도의 회색입니다.
[[nodiscard]] inline Rgb scale_chroma(const Rgb color, const float factor) noexcept {
    const float y = luma(color);
    const Rgb chroma{color.red - y, color.green - y, color.blue - y};
    const float scale =
        bounded_chroma_scale(factor, y, chroma.red, chroma.green, chroma.blue);
    return {
        y + chroma.red * scale,
        y + chroma.green * scale,
        y + chroma.blue * scale,
    };
}

// 색조를 믿을 수 있는 정도입니다. sRGB 인코딩 채널 차이로 잽니다 — HSL 채도로 재면 순백·순흑
// 근처에서 분모가 0 에 가까워져 코드값 4 짜리 차이도 "채도 높음" 이 됩니다.
[[nodiscard]] inline float hue_confidence(const Rgb encoded) noexcept {
    const float spread =
        std::max(encoded.red, std::max(encoded.green, encoded.blue)) -
        std::min(encoded.red, std::min(encoded.green, encoded.blue));
    return smoothstep(0.02F, 0.12F, spread);
}

[[nodiscard]] inline float wrap_hue(const float hue) noexcept {
    const float shifted = hue + 1.0F;
    return shifted - std::floor(shifted);
}

}  // namespace negaflow::imaging::perceptual_color
