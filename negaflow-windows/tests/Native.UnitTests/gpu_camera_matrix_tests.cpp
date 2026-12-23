// 카메라 색 변환의 GPU 판이 CPU 판과 **비트까지** 같은지 봅니다. RAW 음화와 선형 DNG 의 프리뷰는 GPU 판을,
// 화상이 호스트에 있는 길은 CPU 판을 쓰므로 값이 갈리면 같은 사진이 길에 따라 달라집니다.
#include "negaflow/imaging/scanner_to_working.h"
#include "negaflow/pipeline/gpu_accelerator.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <random>

int main() {
    using namespace negaflow;
    auto& gpu = pipeline::GpuAccelerator::shared();
    if (!gpu.available()) {
        std::cout << "GPU unavailable\n";
        return 77;
    }
    constexpr std::uint32_t width = 211U;
    constexpr std::uint32_t height = 97U;
    const std::array<std::array<float, 9>, 3> matrices{{
        {1.7834F, -0.6512F, -0.1322F, -0.2018F, 1.6121F, -0.4103F, 0.0234F, -0.5127F, 1.4893F},
        {1.0F, 0.0F, 0.0F, 0.0F, 1.0F, 0.0F, 0.0F, 0.0F, 1.0F},
        {0.6071F, 0.2914F, 0.1015F, -0.0403F, 0.9702F, 0.0701F, 0.0127F, -0.3301F, 1.3174F},
    }};
    imaging::WorkingImage source{};
    source.width = width;
    source.height = height;
    source.stride_pixels = width;
    source.pixels.resize(static_cast<std::size_t>(width) * height, core::Rgba32F{});
    std::mt19937 random{20261223U};
    std::uniform_real_distribution<float> value{-0.25F, 1.6F};
    for (auto& pixel : source.pixels) {
        pixel = {value(random), value(random), value(random), value(random) > 0.7F ? 0.0F : 1.0F};
    }

    int failures = 0;
    for (const auto& matrix : matrices) {
        // 앞 단계가 화상을 GPU 에 올려 둔 상태를 만듭니다. 한쪽은 내려서 CPU 판을, 다른 쪽은 머문 채
        // GPU 판을 겁니다.
        const auto run = [&](imaging::WorkingImage& image, const bool on_gpu) {
            auto* const pixels = reinterpret_cast<float*>(image.pixels.data());
            if (!gpu.begin_resident()) {
                return false;
            }
            bool ok = !gpu.apply_resident_camera_matrix(pixels, width, height, width, matrix) &&
                gpu.apply_custom_color_target(pixels, width, height, width, 7U);
            if (on_gpu) {
                ok = ok && gpu.apply_resident_camera_matrix(pixels, width, height, width, matrix) &&
                    gpu.has_resident_image(pixels, width, height);
            }
            gpu.flush_resident();
            gpu.end_resident();
            if (!on_gpu) {
                image.camera_to_working = matrix;
                ok = ok && imaging::apply_deferred_camera_transform(image);
            }
            return ok;
        };
        imaging::WorkingImage expected = source;
        imaging::WorkingImage actual = source;
        if (!run(expected, false) || !run(actual, true)) {
            std::cerr << "camera matrix route failed\n";
            return 1;
        }
        if (std::memcmp(actual.pixels.data(), expected.pixels.data(),
                actual.pixels.size() * sizeof(core::Rgba32F)) != 0) {
            std::cerr << "GPU and CPU camera matrices differ\n";
            ++failures;
        }
    }
    std::cout << "gpu_camera_matrix: failures=" << failures << '\n';
    return failures == 0 ? 0 : 1;
}
