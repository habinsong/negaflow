// 컬러 믹서·캘리브레이션·컬러 그레이딩 사용자 슬라이더의 맥 공통 기준값입니다.
// 같은 표가 macOS `ColorAdjustStagesTests.testSliderStagesMatchTheSharedReferenceValues` 에
// 있습니다. 한쪽 식을 바꾸면 두 표를 함께 고치십시오.

#include "negaflow/imaging/color_grading.h"
#include "negaflow/imaging/color_mixer.h"
#include "negaflow/imaging/primary_calibration.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <iostream>
#include <string>

namespace {

using negaflow::core::Rgba32F;

int failures = 0;

void expect(const bool condition, const std::string& message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        ++failures;
    }
}

template <typename Apply, typename Parameters>
[[nodiscard]] Rgba32F render(
    Apply apply,
    const Rgba32F source,
    const Parameters& parameters) {
    Rgba32F output{};
    expect(
        apply({&source, 1U, 1U, 1U, 1U}, {&output, 1U, 1U, 1U, 1U}, parameters) ==
            negaflow::core::KernelStatus::ok,
        "the stage applies");
    return output;
}

[[nodiscard]] float luma(const Rgba32F pixel) {
    return pixel.red * 0.2126F + pixel.green * 0.7152F + pixel.blue * 0.0722F;
}

void test_shared_reference_values() {
    negaflow::imaging::ColorMixerParameters mixer{};
    mixer.hue = {0.6F, -1.0F, 0.8F, -0.5F, 0.4F, -0.7F, 0.3F, -0.2F};
    mixer.saturation = {-0.4F, 0.7F, -1.0F, 0.5F, -0.6F, 0.9F, 0.2F, -0.8F};
    mixer.luminance = {0.5F, -0.3F, 0.6F, -0.8F, 0.4F, -0.6F, 0.2F, -0.5F};
    negaflow::imaging::PrimaryCalibrationParameters calibration{};
    calibration.red_hue = 0.8F;
    calibration.green_hue = -0.6F;
    calibration.blue_hue = 0.5F;
    calibration.red_saturation = -0.5F;
    calibration.green_saturation = 0.7F;
    calibration.blue_saturation = -0.9F;
    negaflow::imaging::ColorGradingParameters grading{};
    grading.shadows = {240.0F, 0.7F, 0.4F};
    grading.midtones = {120.0F, 0.3F, -0.5F};
    grading.highlights = {40.0F, 0.6F, -0.3F};
    grading.blending = 0.35F;
    grading.balance = 0.2F;

    struct Row final {
        Rgba32F input;
        Rgba32F mixer;
        Rgba32F calibration;
        Rgba32F grading;
    };
    const std::array<Row, 8> rows{{
        {{1.0F, 1.0F, 0.0F, 1.0F}, {0.870386F, 0.870386F, 0.870386F, 1.0F},
         {0.897751F, 1.0F, 0.044562F, 1.0F}, {1.0F, 0.797636F, 0.022312F, 1.0F}},
        {{1.0F, 0.214041F, 0.0F, 1.0F}, {1.0F, 0.096111F, 0.059414F, 1.0F},
         {0.450388F, 0.379463F, 0.190447F, 1.0F}, {0.462786F, 0.211024F, 0.033097F, 1.0F}},
        {{0.1022F, 0.2232F, 0.0319F, 1.0F}, {0.108226F, 0.200996F, 0.068636F, 1.0F},
         {0.145967F, 0.209703F, 0.0F, 1.0F}, {0.034027F, 0.168815F, 0.135755F, 1.0F}},
        {{0.1559F, 0.3515F, 0.6795F, 1.0F}, {0.066286F, 0.34673F, 0.702004F, 1.0F},
         {0.318059F, 0.326959F, 0.364517F, 1.0F}, {0.065926F, 0.278108F, 0.256501F, 1.0F}},
        {{0.7454F, 0.4125F, 0.2623F, 1.0F}, {0.915859F, 0.292936F, 0.253782F, 1.0F},
         {0.53453F, 0.482136F, 0.35172F, 1.0F}, {0.622774F, 0.296253F, 0.027724F, 1.0F}},
        {{0.004F, 0.006F, 0.05F, 1.0F}, {0.0F, 0.006217F, 0.035024F, 1.0F},
         {0.00843F, 0.008182F, 0.012528F, 1.0F}, {0.004747F, 0.006111F, 0.276235F, 1.0F}},
        {{0.6F, 0.3F, -0.05F, 1.0F}, {0.656724F, 0.294009F, -0.000242F, 1.0F},
         {0.349811F, 0.380151F, 0.10712F, 1.0F}, {0.285147F, 0.244956F, -0.041893F, 1.0F}},
        {{1.4F, 1.1F, 0.9F, 1.0F}, {1.393375F, 1.098678F, 0.917979F, 1.0F},
         {1.399211F, 1.1F, 0.900107F, 1.0F}, {1.394297F, 0.940795F, 0.513096F, 1.0F}},
    }};
    const auto near = [](const std::string& name, const Rgba32F actual, const Rgba32F expected) {
        const float worst = std::max(
            {std::abs(actual.red - expected.red),
             std::abs(actual.green - expected.green),
             std::abs(actual.blue - expected.blue)});
        expect(worst <= 5.0e-5F,
               name + " differs from macOS by " + std::to_string(worst));
    };
    for (std::size_t index = 0U; index < rows.size(); ++index) {
        const Row& row = rows[index];
        const std::string suffix = " row " + std::to_string(index);
        near("mixer" + suffix,
             render(negaflow::imaging::apply_color_mixer, row.input, mixer), row.mixer);
        near("calibration" + suffix,
             render(negaflow::imaging::apply_primary_calibration, row.input, calibration),
             row.calibration);
        near("grading" + suffix,
             render(negaflow::imaging::apply_color_grading, row.input, grading), row.grading);
    }
}

// 색만 고를 때 휘도는 그대로이고, 검정과 흰색에는 색이 들지 않습니다.
void test_colour_controls_keep_luminance() {
    negaflow::imaging::ColorMixerParameters gray{};
    gray.saturation.fill(-1.0F);
    negaflow::imaging::ColorGradingParameters tint{};
    tint.shadows = {230.0F, 1.0F, 0.0F};
    tint.midtones = {30.0F, 1.0F, 0.0F};
    tint.highlights = {60.0F, 1.0F, 0.0F};
    for (const Rgba32F source : {
             Rgba32F{0.9F, 0.7F, 0.05F, 1.0F},
             Rgba32F{0.05F, 0.12F, 0.4F, 1.0F},
             Rgba32F{0.3F, 0.3F, 0.3F, 1.0F},
             Rgba32F{0.02F, 0.03F, 0.02F, 1.0F}}) {
        const Rgba32F graded =
            render(negaflow::imaging::apply_color_grading, source, tint);
        expect(std::abs(luma(graded) - luma(source)) < 1.0e-4F,
               "a grading tint keeps luminance");
    }
    const Rgba32F yellow{0.9F, 0.7F, 0.05F, 1.0F};
    const Rgba32F desaturated = render(negaflow::imaging::apply_color_mixer, yellow, gray);
    expect(std::abs(desaturated.red - luma(yellow)) < 1.0e-4F &&
               std::abs(desaturated.blue - luma(yellow)) < 1.0e-4F,
           "mixer saturation -1 is the grey of the same luminance");
    for (const float edge : {0.0F, 1.0F}) {
        const Rgba32F flat{edge, edge, edge, 1.0F};
        const Rgba32F graded = render(negaflow::imaging::apply_color_grading, flat, tint);
        expect(std::abs(graded.red - edge) < 1.0e-4F && std::abs(graded.green - edge) < 1.0e-4F &&
                   std::abs(graded.blue - edge) < 1.0e-4F,
               "a grading tint leaves black and white neutral");
    }
}

// 세 영역의 광도를 어떻게 섞어도 밝은 회색이 어두운 회색보다 어두워지지 않습니다.
void test_grading_luminance_is_monotone() {
    for (const float shadows : {-1.0F, 0.0F, 1.0F}) {
        for (const float midtones : {-1.0F, 0.0F, 1.0F}) {
            for (const float highlights : {-1.0F, 0.0F, 1.0F}) {
                for (const float blending : {0.0F, 1.0F}) {
                    for (const float balance : {-1.0F, 0.0F, 1.0F}) {
                        negaflow::imaging::ColorGradingParameters parameters{};
                        parameters.shadows.luminance = shadows;
                        parameters.midtones.luminance = midtones;
                        parameters.highlights.luminance = highlights;
                        parameters.blending = blending;
                        parameters.balance = balance;
                        std::array<Rgba32F, 257U> ramp{};
                        for (std::size_t index = 0U; index < ramp.size(); ++index) {
                            const float encoded = static_cast<float>(index) / 256.0F;
                            const float value = std::pow(encoded, 2.2F);
                            ramp[index] = {value, value, value, 1.0F};
                        }
                        expect(
                            negaflow::imaging::apply_color_grading(
                                {ramp.data(), ramp.size(), 257U, 1U, 257U},
                                {ramp.data(), ramp.size(), 257U, 1U, 257U},
                                parameters) == negaflow::core::KernelStatus::ok,
                            "the ramp grades");
                        for (std::size_t index = 1U; index < ramp.size(); ++index) {
                            if (ramp[index].green < ramp[index - 1U].green - 1.0e-6F) {
                                expect(false, "grading luminance inverts the tone scale");
                                break;
                            }
                        }
                    }
                }
            }
        }
    }
}

}  // namespace

int main() {
    test_shared_reference_values();
    test_colour_controls_keep_luminance();
    test_grading_luminance_is_monotone();
    if (failures != 0) {
        std::cerr << failures << " colour slider parity test(s) failed\n";
        return 1;
    }
    std::cout << "colour slider parity tests passed\n";
    return 0;
}
