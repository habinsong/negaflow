#include "negaflow/imaging/working_image_resample.h"

#include "negaflow/core/float4.h"
#include "negaflow/core/parallel_rows.h"
#include "negaflow/core/pixel_buffer.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <iterator>
#include <limits>
#include <new>
#include <utility>
#include <vector>

namespace negaflow::imaging {
namespace {

constexpr double lanczos_radius = 3.0;
constexpr double pi = 3.141592653589793238462643383279502884;

struct AxisSpan final {
    std::size_t first{0U};
    std::size_t count{0U};
};

struct AxisKernel final {
    std::vector<AxisSpan> spans{};
    std::vector<std::uint32_t> sources{};
    std::vector<float> weights{};
};

struct CachedRow final {
    std::uint32_t source_y{0U};
    negaflow::core::PixelBuffer pixels{};
};

[[nodiscard]] bool checked_pixel_count(
    const std::uint32_t width,
    const std::uint32_t height,
    std::size_t& count) noexcept {
    const std::uint64_t value = static_cast<std::uint64_t>(width) * height;
    if (value == 0U || value > static_cast<std::uint64_t>(
            std::numeric_limits<std::size_t>::max())) {
        return false;
    }
    count = static_cast<std::size_t>(value);
    return true;
}

[[nodiscard]] double sinc(const double value) noexcept {
    if (std::abs(value) <= std::numeric_limits<double>::epsilon()) {
        return 1.0;
    }
    const double angle = pi * value;
    return std::sin(angle) / angle;
}

[[nodiscard]] double lanczos(const double value) noexcept {
    if (std::abs(value) >= lanczos_radius) {
        return 0.0;
    }
    return sinc(value) * sinc(value / lanczos_radius);
}

[[nodiscard]] AxisKernel make_axis_kernel(
    const std::uint32_t source_size,
    const std::uint32_t output_size,
    const double scale) {
    AxisKernel result{};
    result.spans.reserve(output_size);
    const double filter_scale = std::min(1.0, scale);
    const double support = lanczos_radius / filter_scale;
    for (std::uint32_t output = 0U; output < output_size; ++output) {
        const double center = (static_cast<double>(output) + 0.5) / scale - 0.5;
        const std::int64_t first = static_cast<std::int64_t>(std::ceil(center - support));
        const std::int64_t last = static_cast<std::int64_t>(std::floor(center + support));
        const std::size_t offset = result.sources.size();
        double weight_sum = 0.0;
        for (std::int64_t source = first; source <= last; ++source) {
            const double weight = lanczos((center - static_cast<double>(source)) * filter_scale);
            if (weight == 0.0) {
                continue;
            }
            const std::int64_t clamped = std::clamp<std::int64_t>(
                source, 0, static_cast<std::int64_t>(source_size) - 1);
            result.sources.push_back(static_cast<std::uint32_t>(clamped));
            result.weights.push_back(static_cast<float>(weight));
            weight_sum += weight;
        }
        const std::size_t count = result.sources.size() - offset;
        if (count == 0U || std::abs(weight_sum) <= std::numeric_limits<double>::epsilon()) {
            const std::uint32_t nearest = static_cast<std::uint32_t>(
                std::clamp<std::int64_t>(
                    static_cast<std::int64_t>(std::llround(center)),
                    0, static_cast<std::int64_t>(source_size) - 1));
            result.sources.resize(offset);
            result.weights.resize(offset);
            result.sources.push_back(nearest);
            result.weights.push_back(1.0F);
            result.spans.push_back({offset, 1U});
            continue;
        }
        const double inverse = 1.0 / weight_sum;
        for (std::size_t index = offset; index < offset + count; ++index) {
            result.weights[index] = static_cast<float>(
                static_cast<double>(result.weights[index]) * inverse);
        }
        result.spans.push_back({offset, count});
    }
    return result;
}

void make_horizontal_row(
    const WorkingImage& source,
    const std::uint32_t source_y,
    const AxisKernel& horizontal,
    const std::uint32_t output_width,
    CachedRow& result) {
    result.source_y = source_y;
    result.pixels.resize(output_width);
    negaflow::core::Rgba32F* const output = result.pixels.data();
    const auto* const row = source.pixels.data() +
        static_cast<std::size_t>(source_y) * source.stride_pixels;
    for (std::uint32_t output_x = 0U; output_x < output_width; ++output_x) {
        const AxisSpan span = horizontal.spans[output_x];
        const std::uint32_t* const sources = horizontal.sources.data() + span.first;
        const float* const weights = horizontal.weights.data() + span.first;
        negaflow::core::Float4 sum = negaflow::core::zero4();
        for (std::size_t tap = 0U; tap < span.count; ++tap) {
            sum = sum + negaflow::core::load4(row[sources[tap]]) *
                negaflow::core::splat4(weights[tap]);
        }
        negaflow::core::store4(output[output_x], sum);
        // The develop/export working contract is opaque. Preserve that exact value
        // rather than letting two floating-point filter passes introduce a tiny drift.
        output[output_x].alpha = 1.0F;
    }
}

[[nodiscard]] const CachedRow& cached_horizontal_row(
    std::vector<CachedRow>& cache,
    std::vector<CachedRow>& spare,
    const WorkingImage& source,
    const std::uint32_t source_y,
    const AxisKernel& horizontal,
    const std::uint32_t output_width) {
    const auto found = std::find_if(
        cache.begin(), cache.end(),
        [&](const CachedRow& row) { return row.source_y == source_y; });
    if (found != cache.end()) {
        return *found;
    }
    if (spare.empty()) {
        cache.emplace_back();
    } else {
        cache.push_back(std::move(spare.back()));
        spare.pop_back();
    }
    make_horizontal_row(source, source_y, horizontal, output_width, cache.back());
    return cache.back();
}

void resample_output_row(
    const WorkingImage& source,
    const AxisKernel& horizontal,
    const AxisKernel& vertical,
    const std::uint32_t output_y,
    const std::uint32_t output_width,
    std::vector<CachedRow>& cache,
    std::vector<CachedRow>& spare,
    std::vector<const negaflow::core::Rgba32F*>& rows,
    negaflow::core::Rgba32F* const destination) {
    const AxisSpan vertical_span = vertical.spans[output_y];
    std::uint32_t minimum_source_y = source.height - 1U;
    for (std::size_t tap = 0U; tap < vertical_span.count; ++tap) {
        minimum_source_y = std::min(
            minimum_source_y,
            vertical.sources[vertical_span.first + tap]);
    }
    // 다 쓴 행의 버퍼는 다음 행이 이어 씁니다. 행마다 새로 잡으면 할당이 원본 행 수만큼 납니다.
    const auto used = std::partition(
        cache.begin(), cache.end(),
        [&](const CachedRow& row) { return row.source_y >= minimum_source_y; });
    std::move(used, cache.end(), std::back_inserter(spare));
    cache.erase(used, cache.end());
    rows.clear();
    for (std::size_t tap = 0U; tap < vertical_span.count; ++tap) {
        const std::uint32_t source_y = vertical.sources[vertical_span.first + tap];
        rows.push_back(cached_horizontal_row(
            cache, spare, source, source_y, horizontal, output_width).pixels.data());
    }
    const float* const weights = vertical.weights.data() + vertical_span.first;
    for (std::uint32_t output_x = 0U; output_x < output_width; ++output_x) {
        negaflow::core::Float4 sum = negaflow::core::zero4();
        for (std::size_t tap = 0U; tap < vertical_span.count; ++tap) {
            sum = sum + negaflow::core::load4(rows[tap][output_x]) *
                negaflow::core::splat4(weights[tap]);
        }
        negaflow::core::store4(destination[output_x], sum);
        destination[output_x].alpha = 1.0F;
    }
}

}  // namespace

WorkingImageResampleResult resample_working_image_lanczos3(
    const WorkingImage& source,
    const std::uint32_t output_width,
    const std::uint32_t output_height) noexcept {
    WorkingImageResampleResult result{};
    std::size_t source_count = 0U;
    std::size_t source_buffer_count = 0U;
    std::size_t output_count = 0U;
    if (!checked_pixel_count(source.width, source.height, source_count) ||
        !checked_pixel_count(source.stride_pixels, source.height, source_buffer_count) ||
        source.stride_pixels < source.width || source.pixels.size() < source_buffer_count) {
        result.status = WorkingImageResampleStatus::invalid_source;
        return result;
    }
    if (!checked_pixel_count(output_width, output_height, output_count)) {
        result.status = WorkingImageResampleStatus::invalid_dimensions;
        return result;
    }
    if (output_width > source.width || output_height > source.height) {
        result.status = WorkingImageResampleStatus::invalid_dimensions;
        return result;
    }
    if (output_width == source.width && output_height == source.height) {
        result.image = source;
        result.status = WorkingImageResampleStatus::ok;
        return result;
    }
    try {
        const double uniform_scale = source.width >= source.height
            ? static_cast<double>(output_width) / source.width
            : static_cast<double>(output_height) / source.height;
        const AxisKernel horizontal = make_axis_kernel(
            source.width, output_width, uniform_scale);
        const AxisKernel vertical = make_axis_kernel(
            source.height, output_height, uniform_scale);
        result.image.camera_to_working = source.camera_to_working;
        result.image.width = output_width;
        result.image.height = output_height;
        result.image.stride_pixels = output_width;
        result.image.pixels.resize(output_count);
        std::size_t maximum_vertical_taps = 0U;
        for (const AxisSpan span : vertical.spans) {
            maximum_vertical_taps = std::max(maximum_vertical_taps, span.count);
        }
        // 출력 행은 서로 독립이라 행 블록으로 나눕니다. 블록마다 자기 가로 행 캐시를 두고,
        // 화소마다 더하는 순서는 한 스레드일 때와 같아 결과가 같습니다. 5088x3401 을 3600 으로
        // 줄이는 데 한 스레드로 240 ms 였습니다.
        std::atomic<bool> allocation_failed{false};
        negaflow::core::for_each_row_block(
            output_height,
            static_cast<std::uint64_t>(source_count) +
                static_cast<std::uint64_t>(output_count) * maximum_vertical_taps,
            [&](const std::uint32_t first_row, const std::uint32_t row_count) noexcept {
                try {
                    std::vector<CachedRow> cache{};
                    cache.reserve(maximum_vertical_taps);
                    std::vector<CachedRow> spare{};
                    spare.reserve(maximum_vertical_taps);
                    std::vector<const negaflow::core::Rgba32F*> rows{};
                    rows.reserve(maximum_vertical_taps);
                    for (std::uint32_t output_y = first_row; output_y < first_row + row_count;
                         ++output_y) {
                        resample_output_row(
                            source, horizontal, vertical, output_y, output_width, cache, spare, rows,
                            result.image.pixels.data() +
                                static_cast<std::size_t>(output_y) * output_width);
                    }
                } catch (...) {
                    allocation_failed.store(true, std::memory_order_relaxed);
                }
            });
        if (allocation_failed.load(std::memory_order_relaxed)) {
            throw std::bad_alloc{};
        }
        result.status = WorkingImageResampleStatus::ok;
        return result;
    } catch (const std::bad_alloc&) {
        result.image = {};
        result.status = WorkingImageResampleStatus::allocation_failed;
        return result;
    } catch (...) {
        result.image = {};
        result.status = WorkingImageResampleStatus::size_overflow;
        return result;
    }
}

const char* working_image_resample_status_name(const WorkingImageResampleStatus status) noexcept {
    switch (status) {
        case WorkingImageResampleStatus::ok: return "ok";
        case WorkingImageResampleStatus::invalid_source: return "invalid_source";
        case WorkingImageResampleStatus::invalid_dimensions: return "invalid_dimensions";
        case WorkingImageResampleStatus::size_overflow: return "size_overflow";
        case WorkingImageResampleStatus::allocation_failed: return "allocation_failed";
    }
    return "unknown";
}

}  // namespace negaflow::imaging
