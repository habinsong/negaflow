#include "negaflow/pipeline/develop_export.h"
#include "synthetic_wic_tiff.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <vector>

// 베이스는 화상 크기에 따라 답이 달라집니다. 인화 판에 얹을 프록시가 화면·원본 크기 내보내기와 같은
// 베이스로 현상되는지 봅니다(macOS `FilmBaseMeasurementInputTests`).
namespace {

int failures = 0;

void expect(const bool condition, const char* const message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        ++failures;
    }
}

// 양옆에 미노광 띠가 있고 화소마다 흔들리는 네거티브입니다.
[[nodiscard]] std::vector<std::uint16_t> noisy_negative(
    const std::uint32_t width, const std::uint32_t height, const std::uint32_t border) {
    std::vector<std::uint16_t> samples{};
    samples.reserve(static_cast<std::size_t>(width) * height * 3U);
    std::uint64_t state = 88172645463325252ULL;
    for (std::uint32_t y = 0U; y < height; ++y) {
        for (std::uint32_t x = 0U; x < width; ++x) {
            state ^= state << 13U;
            state ^= state >> 7U;
            state ^= state << 17U;
            const double noise = static_cast<double>(state & 1023U) / 1023.0;
            const bool rebate = x < border || x >= width - border;
            const double density = rebate
                ? 0.06 * noise
                : 0.25 + 0.9 * static_cast<double>(y) / height + 0.2 * noise;
            const double value = std::pow(10.0, -density) * 65535.0;
            samples.push_back(static_cast<std::uint16_t>(value * 0.60));
            samples.push_back(static_cast<std::uint16_t>(value * 0.34));
            samples.push_back(static_cast<std::uint16_t>(value * 0.19));
        }
    }
    return samples;
}

}  // namespace

int main() {
    using namespace negaflow::pipeline;
    constexpr std::uint32_t width = 1800U;
    constexpr std::uint32_t height = 600U;
    const std::filesystem::path folder = std::filesystem::temp_directory_path();
    const std::filesystem::path source = folder / L"negaflow-print-proxy-base.tiff";
    const std::filesystem::path destination = folder / L"negaflow-print-proxy-base.png";
    {
        const auto tiff = negaflow::test_fixtures::make_uncompressed_rgb16_tiff(
            width, height, noisy_negative(width, height, 10U));
        std::ofstream out(source, std::ios::binary | std::ios::trunc);
        out.write(reinterpret_cast<const char*>(tiff.data()), static_cast<std::streamsize>(tiff.size()));
        expect(out.good() && !tiff.empty(), "wrote the synthetic negative");
    }

    DevelopExportRequest request{};
    request.source = source;
    request.film_polarity = FilmPolarity::negative;
    request.base_estimation_mode = NegativeBaseEstimationMode::auto_estimate;
    request.develop_target = DevelopTarget::noritsu;

    constexpr std::uint32_t box = 3600U;
    std::vector<std::uint8_t> pixels(static_cast<std::size_t>(width) * height * 4U, 0U);
    const DevelopExportOutcome screen =
        develop_preview(request, box, box, pixels.data(), pixels.size());
    expect(screen.succeeded, "the settled preview succeeds");

    request.destination = destination;
    std::error_code ignored{};
    for (const std::uint32_t edge : {0U, 900U, 200U, 60U}) {
        std::filesystem::remove(destination, ignored);
        request.proxy_input_long_edge = edge;
        const DevelopExportOutcome file = develop_and_export(request);
        expect(file.succeeded, "the print proxy exports");
        expect(file.applied_dmin == screen.applied_dmin, "the print proxy keeps the base of the screen");
        expect(edge == 0U || std::max(file.image_width, file.image_height) == edge,
            "the print proxy is developed at the requested size");
        if (file.applied_dmin != screen.applied_dmin) {
            std::cerr << "  edge " << edge << ": " << file.applied_dmin[0] << " screen "
                      << screen.applied_dmin[0] << '\n';
        }
    }
    std::filesystem::remove(destination, ignored);
    std::filesystem::remove(source, ignored);
    if (failures == 0) {
        std::cout << "print proxy base tests passed\n";
    }
    return failures == 0 ? 0 : 1;
}
