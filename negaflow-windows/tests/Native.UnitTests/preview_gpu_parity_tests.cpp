#include "negaflow/pipeline/develop_export.h"
#include "negaflow/pipeline/gpu_accelerator.h"
#include "synthetic_wic_tiff.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <process.h>
#include <string>
#include <vector>

// 프리뷰 사슬이 GPU 에 머무는 길과 CPU 로만 가는 길이 같은 그림을 내는지 봅니다. 흑백 조색과 디지털
// 필름 룩은 상주 화상 위에서 돌고 뒤 단계가 이어받으므로, 단계 하나만 견주면 두 번 걸리거나 빠진 것을
// 놓칩니다. GPU 를 끄는 스위치(`NEGA_GPU=0`)는 프로세스가 뜰 때 읽으므로 자기 자신을 한 번 더 띄웁니다.
namespace {

using namespace negaflow;

constexpr std::uint32_t width = 640U;
constexpr std::uint32_t height = 427U;
constexpr std::size_t frame_bytes = static_cast<std::size_t>(width) * height * 4U;

[[nodiscard]] std::vector<pipeline::DevelopExportRequest> cases(const std::filesystem::path& source) {
    pipeline::DevelopExportRequest film{};
    film.source = source;
    film.retain_preview_raw = false;
    film.film_polarity = pipeline::FilmPolarity::negative;
    film.base_estimation_mode = pipeline::NegativeBaseEstimationMode::manual;
    film.negative.dmin = {0.90F, 0.85F, 0.80F};
    film.negative.film_type = imaging::NegativeFilmType::black_and_white;
    pipeline::DevelopExportRequest toned = film;
    toned.bw_toning = {imaging::BwToningMode::sepia, 285.0, 34.0, 0.8};

    pipeline::DevelopExportRequest digital{};
    digital.source = source;
    digital.retain_preview_raw = false;
    digital.film_polarity = pipeline::FilmPolarity::positive;
    digital.film_look.source_kind = imaging::DevelopSourceKind::rendered_digital;
    digital.film_look.intensity = 0.8;
    digital.film_look.grain_override = 0.4;
    digital.film_look.halation_override = 0.4;
    pipeline::DevelopExportRequest color = digital;
    color.film_look.emulation = imaging::FilmEmulation::portra_400;
    pipeline::DevelopExportRequest monochrome = digital;
    monochrome.film_look.emulation = imaging::FilmEmulation::tri_x_400;
    return {film, toned, color, monochrome};
}

[[nodiscard]] int render(const std::filesystem::path& source, const std::filesystem::path& output) {
    std::ofstream out(output, std::ios::binary | std::ios::trunc);
    for (const auto& request : cases(source)) {
        std::vector<std::uint8_t> pixels(frame_bytes, 0U);
        const auto result = pipeline::develop_preview(request, width, height, pixels.data(), pixels.size());
        if (!result.succeeded || result.image_width != width || result.image_height != height) {
            std::cerr << "render failed: " << result.failure_name << '\n';
            return 1;
        }
        out.write(reinterpret_cast<const char*>(pixels.data()), static_cast<std::streamsize>(pixels.size()));
    }
    return out.good() ? 0 : 1;
}

[[nodiscard]] std::vector<std::uint8_t> read(const std::filesystem::path& path) {
    std::ifstream in(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>()};
}

[[nodiscard]] std::vector<std::uint16_t> scene() {
    std::vector<std::uint16_t> samples{};
    samples.reserve(static_cast<std::size_t>(width) * height * 3U);
    for (std::uint32_t y = 0U; y < height; ++y) {
        for (std::uint32_t x = 0U; x < width; ++x) {
            const double u = static_cast<double>(x) / width;
            const double v = static_cast<double>(y) / height;
            const double texture = 0.05 * std::sin(x * 0.7) * std::cos(y * 0.5);
            const auto code = [](const double value) {
                return static_cast<std::uint16_t>(std::clamp(value, 0.0, 1.0) * 65535.0);
            };
            samples.push_back(code(0.05 + 0.75 * u + texture));
            samples.push_back(code(0.05 + 0.70 * v + texture));
            samples.push_back(code(0.05 + 0.35 * (u + 1.0 - v) + texture));
        }
    }
    return samples;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
    if (argc == 4 && std::wstring{argv[1]} == L"--render") {
        return render(argv[2], argv[3]);
    }
    if (!pipeline::GpuAccelerator::shared().available()) {
        std::cout << "GPU unavailable\n";
        return 77;
    }
    const std::filesystem::path folder = std::filesystem::temp_directory_path();
    const std::filesystem::path source = folder / L"negaflow-gpu-parity.tiff";
    const std::filesystem::path on_gpu = folder / L"negaflow-gpu-parity.gpu";
    const std::filesystem::path on_cpu = folder / L"negaflow-gpu-parity.cpu";
    {
        const auto tiff = test_fixtures::make_uncompressed_rgb16_tiff(width, height, scene());
        std::ofstream out(source, std::ios::binary | std::ios::trunc);
        out.write(reinterpret_cast<const char*>(tiff.data()), static_cast<std::streamsize>(tiff.size()));
    }
    int failures = render(source, on_gpu);
    (void)_putenv_s("NEGA_GPU", "0");
    failures += static_cast<int>(_wspawnl(
        _P_WAIT, argv[0], argv[0], L"--render", source.c_str(), on_cpu.c_str(), nullptr));

    const auto gpu = read(on_gpu);
    const auto cpu = read(on_cpu);
    constexpr std::array names{"black and white", "toned", "digital color look", "digital black and white look"};
    if (failures != 0 || gpu.size() != frame_bytes * names.size() || cpu.size() != gpu.size()) {
        std::cerr << "FAIL: a route did not render\n";
        return 1;
    }
    const auto worst = [&](const std::size_t a, const std::vector<std::uint8_t>& other, const std::size_t b) {
        int result = 0;
        for (std::size_t index = 0U; index < frame_bytes; ++index) {
            result = std::max(result, std::abs(static_cast<int>(gpu[a * frame_bytes + index]) -
                static_cast<int>(other[b * frame_bytes + index])));
        }
        return result;
    };
    for (std::size_t index = 0U; index < names.size(); ++index) {
        const int difference = worst(index, cpu, index);
        std::cout << names[index] << ": max difference " << difference << '\n';
        if (difference > 1) {
            std::cerr << "FAIL: the GPU and CPU previews differ\n";
            ++failures;
        }
    }
    if (worst(0U, gpu, 1U) < 8 || worst(2U, gpu, 3U) < 8) {
        std::cerr << "FAIL: the looks under test do nothing\n";
        ++failures;
    }
    std::error_code ignored{};
    for (const auto& path : {source, on_gpu, on_cpu}) {
        std::filesystem::remove(path, ignored);
    }
    return failures == 0 ? 0 : 1;
}
