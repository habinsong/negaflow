#include "negaflow/core/pixel_buffer.h"

#include <cstddef>
#include <cstring>
#include <iostream>
#include <utility>

namespace {

using negaflow::core::PixelBuffer;
using negaflow::core::Rgba32F;

int failures = 0;

void expect(const bool condition, const char* const message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        ++failures;
    }
}

// 자리마다 값이 달라, 조각이 하나라도 빠지거나 밀리면 드러납니다.
[[nodiscard]] PixelBuffer numbered(const std::size_t count, const float offset) {
    PixelBuffer pixels{};
    pixels.resize(count);
    for (std::size_t index = 0U; index < count; ++index) {
        const float value = static_cast<float>(index) + offset;
        pixels[index] = {value, value + 0.25F, value + 0.5F, 1.0F};
    }
    return pixels;
}

[[nodiscard]] bool same(const PixelBuffer& left, const PixelBuffer& right) {
    return left.size() == right.size() &&
        (left.empty() ||
         std::memcmp(left.data(), right.data(), left.size() * sizeof(Rgba32F)) == 0);
}

// 복사는 65,536 화소 조각으로 나뉩니다. 조각 경계의 앞뒤와 여러 스레드로 가는 크기를 봅니다.
void test_copies_match_at_chunk_edges() {
    for (const std::size_t count : {std::size_t{0U}, std::size_t{1U}, std::size_t{65'535U},
                                    std::size_t{65'536U}, std::size_t{65'537U},
                                    std::size_t{3'000'001U}}) {
        const PixelBuffer source = numbered(count, 1.0F);
        const PixelBuffer copied{source};
        expect(same(copied, source), "copy construction keeps every pixel");
        PixelBuffer larger = numbered(count + 7U, -3.0F);
        larger = source;
        expect(same(larger, source), "assignment over a larger buffer keeps every pixel");
        PixelBuffer smaller = numbered(count / 2U, 9.0F);
        smaller = source;
        expect(same(smaller, source), "assignment over a smaller buffer keeps every pixel");
    }
}

void test_copies_are_independent() {
    const PixelBuffer source = numbered(70'000U, 1.0F);
    PixelBuffer copied{source};
    copied[69'999U].red = -1.0F;
    expect(source[69'999U].red == 70'000.0F, "writing a copy leaves the source alone");
    PixelBuffer& alias = copied;
    copied = alias;
    expect(copied.size() == 70'000U && copied[69'999U].red == -1.0F, "self assignment is a no-op");
    const Rgba32F* const storage = copied.data();
    const PixelBuffer moved{std::move(copied)};
    expect(moved.data() == storage && moved.size() == 70'000U, "moving keeps the storage");
}

// `resize(n)` 은 비워 두지만 값을 준 `resize(n, 값)` 은 채웁니다. 옛 화소는 그대로여야 합니다.
void test_explicit_fill_still_fills() {
    PixelBuffer pixels = numbered(10U, 1.0F);
    pixels.resize(100'000U, Rgba32F{});
    bool zero = true;
    for (std::size_t index = 10U; index < pixels.size(); ++index) {
        zero = zero && pixels[index].red == 0.0F && pixels[index].alpha == Rgba32F{}.alpha;
    }
    expect(zero, "an explicit fill value reaches every new pixel");
    expect(pixels[9U].red == 10.0F, "growing keeps the existing pixels");
}

}  // namespace

int main() {
    test_copies_match_at_chunk_edges();
    test_copies_are_independent();
    test_explicit_fill_still_fills();
    if (failures != 0) {
        std::cerr << failures << " assertion(s) failed\n";
        return 1;
    }
    std::cout << "pixel buffer tests passed\n";
    return 0;
}
