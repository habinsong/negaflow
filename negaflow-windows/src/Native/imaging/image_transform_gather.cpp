#include "negaflow/core/float4.h"
#include "negaflow/core/parallel_rows.h"
#include "negaflow/imaging/image_transform.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <new>

namespace negaflow::imaging {
namespace {

using negaflow::core::Float4;
using negaflow::core::Rgba32F;

// 회전·뒤집기를 적용한 좌표로 원본 화소를 읽습니다. 두 축의 걸음만 다르고 화소는 옮기지 않습니다.
class OrientedReader final {
public:
    OrientedReader(const WorkingImage& image, const ImageTransformGather& gather) noexcept
        : pixels_(image.pixels.data()) {
        const auto width = static_cast<std::ptrdiff_t>(image.width);
        const auto height = static_cast<std::ptrdiff_t>(image.height);
        const auto stride = static_cast<std::ptrdiff_t>(image.stride_pixels);
        // 방위 좌표 (0,0) 이 읽는 원본 자리와, 가로·세로 한 칸의 원본 걸음입니다.
        std::ptrdiff_t x = 0, y = 0, across_x = 1, across_y = 0, down_x = 0, down_y = 1;
        switch (gather.rotation) {
            case ImageRotation::degrees_0:
                break;
            case ImageRotation::degrees_90:
                y = height - 1, across_x = 0, across_y = -1, down_x = 1, down_y = 0;
                break;
            case ImageRotation::degrees_180:
                x = width - 1, y = height - 1, across_x = -1, down_y = -1;
                break;
            case ImageRotation::degrees_270:
                x = width - 1, across_x = 0, across_y = 1, down_x = -1, down_y = 0;
                break;
        }
        if (gather.flip_horizontal) {
            x = width - 1 - x, across_x = -across_x, down_x = -down_x;
        }
        if (gather.flip_vertical) {
            y = height - 1 - y, across_y = -across_y, down_y = -down_y;
        }
        origin_ = (y * stride) + x;
        across_ = (across_y * stride) + across_x;
        down_ = (down_y * stride) + down_x;
    }

    [[nodiscard]] const Rgba32F& at(const std::ptrdiff_t x, const std::ptrdiff_t y) const noexcept {
        return pixels_[origin_ + (x * across_) + (y * down_)];
    }

private:
    const Rgba32F* pixels_;
    std::ptrdiff_t origin_{0};
    std::ptrdiff_t across_{0};
    std::ptrdiff_t down_{0};
};

struct CubicWeights final {
    float value[4];
};

[[nodiscard]] CubicWeights catmull_rom(const float t) noexcept {
    const float t2 = t * t;
    const float t3 = t2 * t;
    return {{
        (-0.5F * t3) + t2 - (0.5F * t),
        (1.5F * t3) - (2.5F * t2) + 1.0F,
        (-1.5F * t3) + (2.0F * t2) + (0.5F * t),
        (0.5F * t3) - (0.5F * t2),
    }};
}

// Catmull-Rom 으로 읽고 가장 가까운 네 화소의 범위로 누릅니다. 누르지 않으면 밝은 경계 옆이 음수까지
// 내려가 검은 테가 생깁니다. `x`, `y` 는 원본 화소 좌표(화소 중심이 .5)입니다.
[[nodiscard]] Float4 read_bicubic(
    const OrientedReader& reader,
    const std::ptrdiff_t last_x,
    const std::ptrdiff_t last_y,
    const double x,
    const double y) noexcept {
    const double left = std::floor(x - 0.5);
    const double top = std::floor(y - 0.5);
    const CubicWeights wx = catmull_rom(static_cast<float>(x - 0.5 - left));
    const CubicWeights wy = catmull_rom(static_cast<float>(y - 0.5 - top));
    std::ptrdiff_t columns[4];
    for (std::ptrdiff_t i = 0; i < 4; ++i) {
        columns[i] = std::clamp<std::ptrdiff_t>(static_cast<std::ptrdiff_t>(left) + i - 1, 0, last_x);
    }
    Float4 sum = negaflow::core::zero4();
    Float4 low = negaflow::core::splat4(1.0e30F);
    Float4 high = negaflow::core::splat4(-1.0e30F);
    for (std::ptrdiff_t j = 0; j < 4; ++j) {
        const std::ptrdiff_t row =
            std::clamp<std::ptrdiff_t>(static_cast<std::ptrdiff_t>(top) + j - 1, 0, last_y);
        Float4 line = negaflow::core::zero4();
        for (std::ptrdiff_t i = 0; i < 4; ++i) {
            const Float4 value = negaflow::core::load4(reader.at(columns[i], row));
            line = line + (value * negaflow::core::splat4(wx.value[i]));
            if ((i == 1 || i == 2) && (j == 1 || j == 2)) {
                low = negaflow::core::min4(low, value);
                high = negaflow::core::max4(high, value);
            }
        }
        sum = sum + (line * negaflow::core::splat4(wy.value[j]));
    }
    return negaflow::core::min4(negaflow::core::max4(sum, low), high);
}

[[nodiscard]] double prefilter_width(const double scale) noexcept {
    return scale > 1.0 ? std::sqrt(1.0 - (1.0 / (scale * scale))) : 0.0;
}

// 셰이더 `SampleDestination` 과 같은 식입니다. `ox`, `oy` 는 출력 중심 기준 좌표입니다.
[[nodiscard]] Rgba32F resample_pixel(
    const OrientedReader& reader,
    const ImageTransformGather& gather,
    const double ox,
    const double oy,
    const Rgba32F& empty) noexcept {
    const auto& m = gather.matrix;
    const double z = (m[6] * ox) + (m[7] * oy) + m[8];
    if (!(z > 1.0e-9)) {
        return empty;
    }
    const double u = ((m[0] * ox) + (m[1] * oy) + m[2]) / z;
    const double v = ((m[3] * ox) + (m[4] * oy) + m[5]) / z;
    // 출력 한 화소를 옮겼을 때 원본에서 움직이는 거리입니다.
    const double ux = (m[0] - (u * m[6])) / z;
    const double uy = (m[1] - (u * m[7])) / z;
    const double vx = (m[3] - (v * m[6])) / z;
    const double vy = (m[4] - (v * m[7])) / z;
    const double width = gather.oriented_width;
    const double height = gather.oriented_height;
    const double px = u + (0.5 * width);
    const double py = v + (0.5 * height);
    double coverage = 1.0;
    if (gather.leaves_uncovered) {
        const auto inside = [](const double position, const double extent, const double slope) noexcept {
            return std::clamp(
                0.5 + (std::min(position, extent - position) / std::max(slope, 1.0e-9)), 0.0, 1.0);
        };
        coverage = inside(px, width, std::hypot(ux, uy)) * inside(py, height, std::hypot(vx, vy));
        if (!(coverage > 0.0)) {
            return empty;
        }
    }
    const auto last_x = static_cast<std::ptrdiff_t>(gather.oriented_width) - 1;
    const auto last_y = static_cast<std::ptrdiff_t>(gather.oriented_height) - 1;
    Float4 color{};
    if (gather.subsamples <= 1U) {
        color = read_bicubic(reader, last_x, last_y, px, py);
    } else {
        // 줄어드는 자리는 원본 화소가 이미 적분한 폭을 뺀 만큼만 더 적분합니다.
        const double across = prefilter_width(std::hypot(ux, vx));
        const double down = prefilter_width(std::hypot(uy, vy));
        const double count = gather.subsamples;
        color = negaflow::core::zero4();
        for (std::uint32_t j = 0U; j < gather.subsamples; ++j) {
            const double step_y = (((j + 0.5) / count) - 0.5) * down;
            for (std::uint32_t i = 0U; i < gather.subsamples; ++i) {
                const double step_x = (((i + 0.5) / count) - 0.5) * across;
                color = color + read_bicubic(
                    reader, last_x, last_y,
                    px + (ux * step_x) + (uy * step_y), py + (vx * step_x) + (vy * step_y));
            }
        }
        color = color * negaflow::core::splat4(static_cast<float>(1.0 / (count * count)));
    }
    if (coverage < 1.0) {
        const Float4 backdrop = negaflow::core::load4(empty);
        color = backdrop + ((color - backdrop) * negaflow::core::splat4(static_cast<float>(coverage)));
    }
    Rgba32F output{};
    negaflow::core::store4(output, color);
    return output;
}

} // namespace

ImageTransformResult apply_image_transform_gather(
    const WorkingImage& image,
    const ImageTransformGather& gather) noexcept {
    ImageTransformResult result{};
    const bool swapped = gather.rotation == ImageRotation::degrees_90 ||
        gather.rotation == ImageRotation::degrees_270;
    if (image.width == 0U || image.height == 0U || image.stride_pixels < image.width ||
        image.pixels.size() < static_cast<std::size_t>(image.stride_pixels) * image.height ||
        gather.oriented_width != (swapped ? image.height : image.width) ||
        gather.oriented_height != (swapped ? image.width : image.height) ||
        gather.output_width == 0U || gather.output_height == 0U) {
        result.status = ImageTransformStatus::invalid_image;
        return result;
    }
    WorkingImage output{};
    output.width = gather.output_width;
    output.height = gather.output_height;
    output.stride_pixels = gather.output_width;
    try {
        output.pixels.resize(static_cast<std::size_t>(output.width) * output.height);
    } catch (const std::bad_alloc&) {
        result.status = ImageTransformStatus::allocation_failed;
        return result;
    }
    const OrientedReader reader{image, gather};
    const Rgba32F empty{
        1.0F, 1.0F, 1.0F, gather.uncovered_fill == UncoveredFill::opaque_white ? 1.0F : 0.0F};
    // 행끼리 독립입니다. 일의 양은 읽고 쓰는 바이트입니다(`parallel_rows.h` 경고).
    const std::uint64_t reads = gather.resample
        ? 17ULL * gather.subsamples * gather.subsamples : 2ULL;
    negaflow::core::for_each_row_block(
        output.height,
        static_cast<std::uint64_t>(output.width) * output.height * sizeof(Rgba32F) * reads,
        [&](const std::uint32_t first_row, const std::uint32_t row_count) noexcept {
            for (std::uint32_t y = first_row; y < first_row + row_count; ++y) {
                Rgba32F* const row = output.pixels.data() + (static_cast<std::size_t>(y) * output.width);
                const std::uint32_t base_y = y + gather.crop_top;
                for (std::uint32_t x = 0U; x < output.width; ++x) {
                    const std::uint32_t base_x = x + gather.crop_left;
                    row[x] = gather.resample
                        ? resample_pixel(
                              reader, gather,
                              base_x + 0.5 - (0.5 * gather.base_width),
                              base_y + 0.5 - (0.5 * gather.base_height), empty)
                        : reader.at(base_x, base_y);
                }
            }
        });
    result.status = ImageTransformStatus::ok;
    result.info.applied = true;
    result.info.resampled = gather.resample;
    result.image = std::move(output);
    return result;
}

} // namespace negaflow::imaging
