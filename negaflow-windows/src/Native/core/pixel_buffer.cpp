#include "negaflow/core/pixel_buffer.h"

#include "negaflow/core/parallel_rows.h"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <limits>

namespace negaflow::core {
namespace {

// 한 조각의 화소 수(1 MB)입니다. 조각을 스레드에 고르게 나눕니다.
constexpr std::size_t copy_chunk_pixels = 65'536U;

}  // namespace

PixelBuffer::PixelBuffer(const PixelBuffer& other) { copy_from(other); }

PixelBuffer& PixelBuffer::operator=(const PixelBuffer& other) {
    if (this != &other) {
        copy_from(other);
    }
    return *this;
}

void PixelBuffer::copy_from(const PixelBuffer& other) {
    const std::size_t count = other.size();
    if (capacity() < count) {
        // 늘릴 때 버릴 화소를 새 자리로 옮기지 않게 먼저 놓습니다.
        PixelBuffer{}.swap(*this);
    }
    resize(count);
    if (count == 0U) {
        return;
    }
    const std::size_t chunks = (count + copy_chunk_pixels - 1U) / copy_chunk_pixels;
    if (chunks > std::numeric_limits<std::uint32_t>::max()) {
        std::copy(other.begin(), other.end(), begin());
        return;
    }
    const Rgba32F* const from = other.data();
    Rgba32F* const to = data();
    for_each_row_block(
        static_cast<std::uint32_t>(chunks),
        static_cast<std::uint64_t>(count) * sizeof(Rgba32F),
        [&](const std::uint32_t first, const std::uint32_t used) noexcept {
            const std::size_t start = static_cast<std::size_t>(first) * copy_chunk_pixels;
            const std::size_t stop =
                std::min(count, static_cast<std::size_t>(first + used) * copy_chunk_pixels);
            std::memcpy(to + start, from + start, (stop - start) * sizeof(Rgba32F));
        });
}

}  // namespace negaflow::core
