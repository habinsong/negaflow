#include "scanner_to_working_detail.h"

#include "negaflow/core/parallel_rows.h"

#include <algorithm>
#include <cstddef>
#include <cstdint>

namespace negaflow::imaging::detail {
namespace {

constexpr float u16_scale = 1.0F / 65'535.0F;

[[nodiscard]] float unassociated_component(
    const std::uint16_t component,
    const std::uint16_t alpha) noexcept {
    if (alpha == 0U) {
        return 0.0F;
    }
    const std::uint64_t restored =
        (static_cast<std::uint64_t>(component) * 65'535U + alpha / 2U) / alpha;
    return static_cast<float>(std::min<std::uint64_t>(restored, 65'535U)) / 65'535.0F;
}

}  // namespace

ScannerToWorkingStatus convert_linear_scanner_raw(
    const negaflow::imageio::DecodedImage& decoded,
    WorkingImage& output) {
    const std::size_t channels = negaflow::imageio::channel_count(decoded.layout);
    const negaflow::imageio::RgbSampleOffsets rgb =
        negaflow::imageio::rgb_sample_offsets(decoded.layout);
    const std::size_t source_stride = decoded.stride_bytes / sizeof(std::uint16_t);
    const bool has_alpha = decoded.layout == negaflow::imageio::DecodedPixelLayout::rgba16;
    const bool associated = decoded.alpha_mode == negaflow::imageio::AlphaMode::associated;

    output.width = decoded.width;
    output.height = decoded.height;
    output.stride_pixels = decoded.width;
    output.pixels.resize(
        static_cast<std::size_t>(decoded.width) * static_cast<std::size_t>(decoded.height));

    // 카메라 RAW 와 프로파일 없는 선형 TIFF 가 모두 이 길을 지납니다. 한 스레드로 돌 때 8.7 MP 정착
    // 입력 하나에 45~60 ms 였습니다.
    negaflow::core::for_each_row_block(
        decoded.height,
        static_cast<std::uint64_t>(decoded.width) * decoded.height * channels,
        [&](const std::uint32_t first_row, const std::uint32_t row_count) noexcept {
            for (std::uint32_t row = first_row; row < first_row + row_count; ++row) {
                const std::uint16_t* source =
                    decoded.samples.data() + static_cast<std::size_t>(row) * source_stride;
                negaflow::core::Rgba32F* const destination =
                    output.pixels.data() + static_cast<std::size_t>(row) * output.stride_pixels;
                for (std::uint32_t column = 0U; column < decoded.width; ++column, source += channels) {
                    const std::uint16_t alpha16 = has_alpha ? source[3U] : 65'535U;
                    if (associated) {
                        destination[column] = {
                            unassociated_component(source[rgb.red], alpha16),
                            unassociated_component(source[rgb.green], alpha16),
                            unassociated_component(source[rgb.blue], alpha16),
                            static_cast<float>(alpha16) * u16_scale,
                        };
                    } else {
                        destination[column] = {
                            static_cast<float>(source[rgb.red]) * u16_scale,
                            static_cast<float>(source[rgb.green]) * u16_scale,
                            static_cast<float>(source[rgb.blue]) * u16_scale,
                            static_cast<float>(alpha16) * u16_scale,
                        };
                    }
                }
            }
        });
    return ScannerToWorkingStatus::ok;
}

}  // namespace negaflow::imaging::detail
