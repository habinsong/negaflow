#include "defect_component_encoded_plane.h"

#include "negaflow/color/srgb_transfer.h"

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <vector>

namespace {

using negaflow::core::Rgba32F;
using negaflow::imaging::defect_component_repair_detail::EncodedPlane;

int failures = 0;

void expect(const bool condition, const char* const message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        ++failures;
    }
}

// 폭이 32 의 배수가 아니라 부호화 칸이 행을 넘고, 행 간격이 폭보다 커서 둘을 섞으면 드러납니다.
constexpr int width = 101;
constexpr int height = 67;
constexpr std::size_t stride = 128U;

[[nodiscard]] std::vector<Rgba32F> linear_plane() {
    std::vector<Rgba32F> pixels(stride * height, Rgba32F{9.0F, 9.0F, 9.0F, 9.0F});
    for (std::size_t y = 0U; y < height; ++y) {
        for (std::size_t x = 0U; x < width; ++x) {
            const float value = static_cast<float>(y * width + x) / (width * height);
            pixels[y * stride + x] = {value, value * 0.5F, 1.2F - value, 0.75F};
        }
    }
    return pixels;
}

[[nodiscard]] Rgba32F expected(const std::vector<Rgba32F>& linear, const std::size_t index) {
    const Rgba32F& source = linear[index / width * stride + index % width];
    return {
        negaflow::color::linear_to_srgb_encoded(source.red),
        negaflow::color::linear_to_srgb_encoded(source.green),
        negaflow::color::linear_to_srgb_encoded(source.blue),
        source.alpha,
    };
}

[[nodiscard]] bool all_match(const EncodedPlane& plane, const std::vector<Rgba32F>& linear) {
    // 끝에서 앞으로 읽어, 순서대로 읽어야만 맞는 구현을 거릅니다.
    for (std::size_t index = static_cast<std::size_t>(width) * height; index-- > 0U;) {
        const Rgba32F want = expected(linear, index);
        if (std::memcmp(&plane[index], &want, sizeof(want)) != 0) {
            return false;
        }
    }
    return true;
}

void test_reads_match_whole_plane_encoding() {
    const std::vector<Rgba32F> linear = linear_plane();
    const EncodedPlane plane{linear.data(), stride, width, height};
    expect(all_match(plane, linear), "encoding on read matches encoding every pixel");
}

void test_prepared_pixels_match() {
    const std::vector<Rgba32F> linear = linear_plane();
    EncodedPlane plane{linear.data(), stride, width, height};
    std::vector<std::uint8_t> weights(static_cast<std::size_t>(width) * height, 0U);
    weights[0U] = 255U;
    weights[33U * width + 50U] = 1U;
    weights[weights.size() - 1U] = 255U;
    plane.prepare(weights);
    expect(all_match(plane, linear), "preparing ahead does not change any pixel");
}

// 수리 결과를 되먹인 화소는 뒤이은 준비가 다시 부호화해 지우면 안 됩니다.
void test_written_pixels_survive_prepare() {
    const std::vector<Rgba32F> linear = linear_plane();
    EncodedPlane plane{linear.data(), stride, width, height};
    const std::size_t index = 20U * width + 40U;
    plane.writable(index) = {0.1F, 0.2F, 0.3F, 1.0F};
    std::vector<std::uint8_t> weights(static_cast<std::size_t>(width) * height, 0U);
    weights[index] = 255U;
    plane.prepare(weights);
    expect(plane[index].red == 0.1F && plane[index].blue == 0.3F, "a written pixel is kept");
    const Rgba32F want = expected(linear, index + 1U);
    expect(std::memcmp(&plane[index + 1U], &want, sizeof(want)) == 0, "its neighbour is still encoded");
}

}  // namespace

int main() {
    test_reads_match_whole_plane_encoding();
    test_prepared_pixels_match();
    test_written_pixels_survive_prepare();
    if (failures != 0) {
        std::cerr << failures << " assertion(s) failed\n";
        return 1;
    }
    std::cout << "defect encoded plane tests passed\n";
    return 0;
}
