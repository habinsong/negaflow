#include "defect_component_encoded_plane.h"

#include "negaflow/color/srgb_transfer.h"
#include "negaflow/core/parallel_rows.h"

#include <algorithm>

namespace negaflow::imaging::defect_component_repair_detail {
namespace {

// 작은 결함이 읽는 둘레입니다. 질감 후보가 두께의 네 배쯤(가는 결함은 10~24 화소)까지 떨어진 자리를
// 봅니다. 이보다 먼 자리는 읽을 때 부호화합니다.
constexpr std::size_t prepared_margin = 26U;

}  // namespace

EncodedPlane::EncodedPlane(
    const negaflow::core::Rgba32F* const linear,
    const std::size_t stride_pixels,
    const int width,
    const int height)
    : linear_(linear),
      stride_pixels_(stride_pixels),
      width_(static_cast<std::size_t>(width)),
      height_(static_cast<std::size_t>(height)) {
    const std::size_t count = width_ * height_;
    values_.resize(count);
    ready_.assign((count + run_pixels - 1U) / run_pixels, 0U);
}

void EncodedPlane::encode_run(const std::size_t run) const noexcept {
    const std::size_t first = run * run_pixels;
    const std::size_t last = std::min(values_.size(), first + run_pixels);
    std::size_t row = first / width_;
    std::size_t column = first - row * width_;
    for (std::size_t index = first; index < last; ++index) {
        const negaflow::core::Rgba32F& source = linear_[row * stride_pixels_ + column];
        values_[index] = {
            negaflow::color::linear_to_srgb_encoded(source.red),
            negaflow::color::linear_to_srgb_encoded(source.green),
            negaflow::color::linear_to_srgb_encoded(source.blue),
            source.alpha,
        };
        if (++column == width_) {
            column = 0U;
            ++row;
        }
    }
    ready_[run] = 1U;
}

void EncodedPlane::prepare(const std::vector<std::uint8_t>& weights) {
    // 칸(가로 32 화소)마다 위아래로 가장 가까운 결함 행을 훑어, 둘레 안에 있는 칸을 고릅니다.
    const std::size_t cells = (width_ + run_pixels - 1U) / run_pixels;
    const std::size_t none = height_ + prepared_margin + 1U;
    std::vector<std::uint8_t> marked(cells * height_, 0U);
    for (std::size_t y = 0U; y < height_; ++y) {
        const std::uint8_t* const row = weights.data() + y * width_;
        std::uint8_t* const cell_row = marked.data() + y * cells;
        for (std::size_t x = 0U; x < width_; ++x) {
            if (row[x] == 0U) {
                continue;
            }
            const std::size_t left = x > prepared_margin ? x - prepared_margin : 0U;
            const std::size_t right = std::min(width_ - 1U, x + prepared_margin);
            for (std::size_t cell = left / run_pixels; cell <= right / run_pixels; ++cell) {
                cell_row[cell] = 1U;
            }
        }
    }
    std::vector<std::uint8_t> wanted(ready_.size(), 0U);
    std::vector<std::size_t> distance(cells, none);
    const auto visit = [&](const std::size_t y) {
        const std::uint8_t* const cell_row = marked.data() + y * cells;
        for (std::size_t cell = 0U; cell < cells; ++cell) {
            distance[cell] = cell_row[cell] != 0U ? 0U : std::min(none, distance[cell] + 1U);
            if (distance[cell] > prepared_margin) {
                continue;
            }
            const std::size_t first = y * width_ + cell * run_pixels;
            const std::size_t last = y * width_ + std::min(width_, (cell + 1U) * run_pixels) - 1U;
            wanted[first / run_pixels] = 1U;
            wanted[last / run_pixels] = 1U;
        }
    };
    for (std::size_t y = 0U; y < height_; ++y) {
        visit(y);
    }
    std::fill(distance.begin(), distance.end(), none);
    for (std::size_t y = height_; y-- > 0U;) {
        visit(y);
    }

    std::vector<std::uint32_t> runs{};
    for (std::size_t run = 0U; run < wanted.size(); ++run) {
        if (wanted[run] != 0U && ready_[run] == 0U) {
            runs.push_back(static_cast<std::uint32_t>(run));
        }
    }
    negaflow::core::for_each_row_block(
        static_cast<std::uint32_t>(runs.size()),
        static_cast<std::uint64_t>(runs.size()) * run_pixels * sizeof(negaflow::core::Rgba32F) * 2U,
        [&](const std::uint32_t first, const std::uint32_t count) noexcept {
            for (std::uint32_t index = first; index < first + count; ++index) {
                encode_run(runs[index]);
            }
        });
}

}  // namespace negaflow::imaging::defect_component_repair_detail
