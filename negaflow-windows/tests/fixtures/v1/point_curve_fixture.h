#pragma once

#include "negaflow/core/pixel.h"
#include "negaflow/imaging/point_curve.h"

#include <array>
#include <cstddef>
#include <string_view>

namespace negaflow::fixtures {

inline constexpr std::string_view point_curve_fixture_id =
    "point-curve-scalar-v4";
inline constexpr float point_curve_absolute_tolerance = 1.0e-5F;
inline constexpr float point_curve_relative_tolerance = 1.0e-5F;

template <std::size_t PointCount>
[[nodiscard]] constexpr negaflow::imaging::PointCurve make_point_curve(
    const std::array<negaflow::imaging::CurvePoint, PointCount>& points) noexcept {
    static_assert(PointCount <= negaflow::imaging::point_curve_max_points);
    negaflow::imaging::PointCurve curve{};
    for (std::size_t index = 0U; index < PointCount; ++index) {
        curve.points[index] = points[index];
    }
    curve.point_count = PointCount;
    return curve;
}

// Repository-owned synthetic fixture calculated independently from the macOS
// CurveLUT/PointCurveStage formulas. This is not yet an actual Core Image render golden.
inline constexpr negaflow::imaging::PointCurves point_curve_parameters{
    make_point_curve(std::array{
        negaflow::imaging::CurvePoint{0.0, 0.0},
        negaflow::imaging::CurvePoint{0.25, 0.18},
        negaflow::imaging::CurvePoint{0.5, 0.72},
        negaflow::imaging::CurvePoint{0.75, 0.86},
        negaflow::imaging::CurvePoint{1.0, 1.0},
    }),
    make_point_curve(std::array{
        negaflow::imaging::CurvePoint{0.0, 0.02},
        negaflow::imaging::CurvePoint{0.5, 0.55},
        negaflow::imaging::CurvePoint{1.0, 0.98},
    }),
    {},
    make_point_curve(std::array{
        negaflow::imaging::CurvePoint{0.0, 0.0},
        negaflow::imaging::CurvePoint{0.4, 0.3},
        negaflow::imaging::CurvePoint{1.0, 1.0},
    }),
};

inline constexpr std::array<negaflow::core::Rgba32F, 6> point_curve_input{{
    {-0.1F, 0.18F, 1.1F, 0.25F},
    {0.0F, 0.0F, 0.0F, 1.0F},
    {0.0031308F, 0.21404114F, 1.0F, 0.5F},
    {0.18F, 0.18F, 0.18F, 1.0F},
    {0.4F, 0.2F, 0.1F, 1.0F},
    {1.2F, 0.9F, 0.6F, 0.75F},
}};

// v4: 표가 1024칸입니다. 값은 이 파일의 커브를 배정밀도로 따로 계산한 것입니다. 표가 잘라 낸 [0,1] 밖
// 몫은 다시 더합니다(첫 줄의 −0.1·1.1, 마지막 줄의 1.2).
inline constexpr std::array<negaflow::core::Rgba32F, 6> point_curve_expected{{
    {-0.0984520124F, 0.386543601F, 1.1F, 0.25F},
    {0.00154798762F, 0.0F, 0.0F, 1.0F},
    {0.0036545704F, 0.47699702F, 1.0F, 0.5F},
    {0.434816992F, 0.386543601F, 0.295613552F, 1.0F},
    {0.666159659F, 0.443483033F, 0.0674154466F, 1.0F},
    {1.1551046F, 0.943243238F, 0.718497564F, 0.75F},
}};

struct PointCurveLutFixtureSample final {
    std::size_t index;
    float red;
    float green;
    float blue;
};

inline constexpr std::array<PointCurveLutFixtureSample, 11>
    point_curve_lut_samples{{
        {0U, 0.02F, 0.0F, 0.0F},
        {1U, 0.0207432722F, 0.000701071123F, 0.000525447283F},
        {16U, 0.0312586268F, 0.0106005711F, 0.00789339191F},
        {114U, 0.0846785855F, 0.0604121077F, 0.0436952773F},
        {243U, 0.196279736F, 0.162925212F, 0.113999843F},
        {256U, 0.215332454F, 0.180352441F, 0.12596167F},
        {503U, 0.736035808F, 0.708073183F, 0.644225237F},
        {520U, 0.755233334F, 0.730865599F, 0.672140853F},
        {763U, 0.860542294F, 0.857727822F, 0.828654056F},
        {1006U, 0.972013915F, 0.990694037F, 0.989113361F},
        {1023U, 0.98F, 1.0F, 1.0F},
    }};

}  // namespace negaflow::fixtures
