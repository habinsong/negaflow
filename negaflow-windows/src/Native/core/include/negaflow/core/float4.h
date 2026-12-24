#pragma once

#include "negaflow/core/pixel.h"

#include <cstdint>

#if defined(_M_X64)
#include <emmintrin.h>
#endif

namespace negaflow::core {

// 화소 한 개(4 채널)를 한 번에 셈합니다. 채널마다 `float` 로 더하고 곱한 것과 같은 순서의 IEEE
// 연산이라 결과가 비트까지 같습니다 — 곱셈과 덧셈을 하나로 합치는 FMA 는 쓰지 않습니다.
#if defined(_M_X64)

struct Float4 final {
    __m128 value;
};

[[nodiscard]] inline Float4 load4(const Rgba32F& pixel) noexcept {
    return {_mm_loadu_ps(&pixel.red)};
}
inline void store4(Rgba32F& pixel, const Float4 value) noexcept {
    _mm_storeu_ps(&pixel.red, value.value);
}
[[nodiscard]] inline Float4 splat4(const float value) noexcept { return {_mm_set1_ps(value)}; }
[[nodiscard]] inline Float4 zero4() noexcept { return {_mm_setzero_ps()}; }
[[nodiscard]] inline Float4 operator+(const Float4 a, const Float4 b) noexcept {
    return {_mm_add_ps(a.value, b.value)};
}
[[nodiscard]] inline Float4 operator-(const Float4 a, const Float4 b) noexcept {
    return {_mm_sub_ps(a.value, b.value)};
}
[[nodiscard]] inline Float4 operator*(const Float4 a, const Float4 b) noexcept {
    return {_mm_mul_ps(a.value, b.value)};
}
[[nodiscard]] inline Float4 operator/(const Float4 a, const Float4 b) noexcept {
    return {_mm_div_ps(a.value, b.value)};
}
[[nodiscard]] inline Float4 min4(const Float4 a, const Float4 b) noexcept {
    return {_mm_min_ps(a.value, b.value)};
}
[[nodiscard]] inline Float4 max4(const Float4 a, const Float4 b) noexcept {
    return {_mm_max_ps(a.value, b.value)};
}
// 0…1 로 자릅니다. 숫자가 아닌 값은 0 입니다.
[[nodiscard]] inline Float4 clamp_unit4(const Float4 a) noexcept {
    return {_mm_min_ps(_mm_max_ps(a.value, _mm_setzero_ps()), _mm_set1_ps(1.0F))};
}

#else

struct Float4 final {
    float red;
    float green;
    float blue;
    float alpha;
};

[[nodiscard]] inline Float4 load4(const Rgba32F& pixel) noexcept {
    return {pixel.red, pixel.green, pixel.blue, pixel.alpha};
}
inline void store4(Rgba32F& pixel, const Float4 value) noexcept {
    pixel = {value.red, value.green, value.blue, value.alpha};
}
[[nodiscard]] inline Float4 splat4(const float value) noexcept {
    return {value, value, value, value};
}
[[nodiscard]] inline Float4 zero4() noexcept { return splat4(0.0F); }
[[nodiscard]] inline Float4 operator+(const Float4 a, const Float4 b) noexcept {
    return {a.red + b.red, a.green + b.green, a.blue + b.blue, a.alpha + b.alpha};
}
[[nodiscard]] inline Float4 operator-(const Float4 a, const Float4 b) noexcept {
    return {a.red - b.red, a.green - b.green, a.blue - b.blue, a.alpha - b.alpha};
}
[[nodiscard]] inline Float4 operator*(const Float4 a, const Float4 b) noexcept {
    return {a.red * b.red, a.green * b.green, a.blue * b.blue, a.alpha * b.alpha};
}
[[nodiscard]] inline Float4 operator/(const Float4 a, const Float4 b) noexcept {
    return {a.red / b.red, a.green / b.green, a.blue / b.blue, a.alpha / b.alpha};
}
[[nodiscard]] inline Float4 min4(const Float4 a, const Float4 b) noexcept {
    const auto least = [](const float x, const float y) noexcept { return x < y ? x : y; };
    return {least(a.red, b.red), least(a.green, b.green), least(a.blue, b.blue), least(a.alpha, b.alpha)};
}
[[nodiscard]] inline Float4 max4(const Float4 a, const Float4 b) noexcept {
    const auto most = [](const float x, const float y) noexcept { return x > y ? x : y; };
    return {most(a.red, b.red), most(a.green, b.green), most(a.blue, b.blue), most(a.alpha, b.alpha)};
}
[[nodiscard]] inline Float4 clamp_unit4(const Float4 a) noexcept {
    const auto unit = [](const float value) noexcept {
        return value > 0.0F ? (value < 1.0F ? value : 1.0F) : 0.0F;
    };
    return {unit(a.red), unit(a.green), unit(a.blue), unit(a.alpha)};
}

#endif

// 알파는 그대로 두고 색 세 채널만 씁니다.
inline void store_rgb4(Rgba32F& pixel, const Float4 value) noexcept {
    const float alpha = pixel.alpha;
    store4(pixel, value);
    pixel.alpha = alpha;
}

}  // namespace negaflow::core
