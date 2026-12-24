#include "texture_stage_effects.h"

#include "texture_stage_gaussian.h"

#include "negaflow/core/parallel_rows.h"
#include "negaflow/imaging/coreimage_gaussian.h"
#include "negaflow/imaging/grain_field.h"
#include "negaflow/imaging/kernel_accelerator.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <new>
#include <vector>

namespace negaflow::imaging::texture_stage_detail {

void apply_unsharp(
    WorkingImage& image,
    const float radius,
    const float intensity,
    std::size_t& scratch_peak_bytes) {
    gaussian_transform(
        image,
        radius,
        GaussianEdgeMode::mirror,
        [](const negaflow::core::Rgba32F source) noexcept {
            return FilterSample{rgb(source), source.alpha};
        },
        [intensity](const negaflow::core::Rgba32F source,
                    const FilterSample blurred) noexcept {
            const Rgb original = rgb(source);
            return FilterSample{
                original + (original - blurred.color) * intensity,
                source.alpha,
            };
        },
        scratch_peak_bytes);
}

void apply_grain(WorkingImage& image, const float strength) noexcept {
    const float amount = strength * 0.055F;
    // **근사입니다**(루마·smoothstep). 해시는 uint32 이라 GPU 와 비트 일치합니다.
    // `ApproximateAcceleratorScope` 안에서만 돕니다 — 내보내기·골든은 CPU 그대로입니다.
    if (approximate_acceleration_allowed()) {
        if (const KernelAccelerator* const table = kernel_accelerator();
            table != nullptr && table->texture_grain != nullptr) {
            if (table->texture_grain(
                    reinterpret_cast<float*>(image.pixels.data()),
                    image.width,
                    image.height,
                    image.stride_pixels,
                    amount)) {
                return;
            }
        }
    }
    const float cell = grain_cell_pixels(1.0F, image.width, image.height);
    const std::uint64_t work_units =
        static_cast<std::uint64_t>(image.width) * static_cast<std::uint64_t>(image.height);
    negaflow::core::for_each_row_block(
        image.height,
        work_units,
        [&](const std::uint32_t first_row, const std::uint32_t row_count) noexcept {
      for (std::uint32_t y = first_row; y < first_row + row_count; ++y) {
        auto* const row = image.pixels.data() +
            static_cast<std::size_t>(y) * image.stride_pixels;
        const GrainAxis vertical = grain_axis(y, cell);
        for (std::uint32_t x = 0U; x < image.width; ++x) {
            const float luma = luminance(rgb(row[x]));
            const float tone_weight =
                smoothstep(0.02F, 0.16F, luma) *
                (1.0F - smoothstep(0.82F, 1.0F, luma));
            const float grain =
                grain_field(grain_axis(x, cell), vertical, cell, texture_grain_channel) *
                amount * tone_weight;
            row[x].red += grain;
            row[x].green += grain;
            row[x].blue += grain;
        }
      }
        });
}

void apply_halation(
    WorkingImage& image,
    const float strength,
    std::size_t& scratch_peak_bytes) {
    gaussian_transform(
        image,
        (5.0F + strength * 12.0F) *
            static_cast<float>(std::max(image.width, image.height)) / texture_reference_long_side,
        GaussianEdgeMode::clamp,
        [](const negaflow::core::Rgba32F source) noexcept {
            const Rgb color = rgb(source);
            const float highlight_mask = clamp_unit(
                (luminance(color) - 0.5F) * 4.0F + 0.5F - 0.42F);
            return FilterSample{color * highlight_mask, source.alpha * highlight_mask};
        },
        [strength](const negaflow::core::Rgba32F source,
                   const FilterSample glow) noexcept {
            const Rgb original = rgb(source);
            // 1 을 넘는 명부는 스크린 식에서 어두워지므로 여백을 0 으로 봅니다.
            const auto screen = [strength](const float value, const float light, const float tint) noexcept {
                return value + std::max(light, 0.0F) * tint * strength * (1.0F - clamp_unit(value));
            };
            return FilterSample{Rgb{
                screen(original.red, glow.color.red, 0.85F),
                screen(original.green, glow.color.green, 0.40F),
                screen(original.blue, glow.color.blue, 0.18F),
            }, source.alpha};
        },
        scratch_peak_bytes);
}

void apply_vignette(
    WorkingImage& image,
    const float vignette,
    const std::optional<AnalysisRegion>& region) noexcept {
    const AnalysisRegion visible = region.value_or(AnalysisRegion{});
    const float width = static_cast<float>(image.width);
    const float height = static_cast<float>(image.height);
    const float center_x = static_cast<float>(visible.left + visible.width * 0.5) * width;
    const float center_y = static_cast<float>(visible.top + visible.height * 0.5) * height;
    const float shorter = std::min(
        static_cast<float>(visible.width) * width,
        static_cast<float>(visible.height) * height);
    const std::uint64_t work_units =
        static_cast<std::uint64_t>(image.width) * static_cast<std::uint64_t>(image.height);
    negaflow::core::for_each_row_block(
        image.height,
        work_units,
        [&](const std::uint32_t first_row, const std::uint32_t row_count) noexcept {
      for (std::uint32_t y = first_row; y < first_row + row_count; ++y) {
        auto* const row = image.pixels.data() +
            static_cast<std::size_t>(y) * image.stride_pixels;
        for (std::uint32_t x = 0U; x < image.width; ++x) {
            const float dx = static_cast<float>(x) + 0.5F - center_x;
            const float dy = static_cast<float>(y) + 0.5F - center_y;
            const float amount = 0.42F * std::abs(vignette) *
                smoothstep(0.34F, 0.72F, std::sqrt(dx * dx + dy * dy) / shorter);
            // 어둡게 하는 쪽은 배율을 그대로 곱하고, 밝게 하는 쪽은 휘도 1 에서 배율이 1 이 되게 해
            // 흰색을 넘기지 않습니다. 두 쪽 모두 검정은 검정으로 남습니다. 예전에는 0.16 을 더해
            // 모서리의 검정이 회색으로 떴습니다.
            const float scale = vignette > 0.0F
                ? 1.0F - amount
                : 1.0F / (1.0F - amount * (1.0F - clamp_unit(luminance(rgb(row[x])))));
            row[x].red *= scale;
            row[x].green *= scale;
            row[x].blue *= scale;
        }
      }
        });
}

} // namespace negaflow::imaging::texture_stage_detail
