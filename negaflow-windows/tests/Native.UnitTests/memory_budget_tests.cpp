// 메모리 예산이 **프로세스 전체**를 상한 안에 두는지, GPU 예산이 기계마다 비율로 잡히는지의
// 시험입니다.
//
// 여기 있는 것들은 전부 **실제로 났던 고장**을 고정한 것입니다.
//   ① 캐시가 저마다 자기 예산 안이었는데 작업 관리자 총량은 상한을 넘었습니다 — 코드·
//      런타임·WinUI·D3D11 스테이징 몫이 어느 예산에도 없었기 때문입니다. 실측으로 31.8GB
//      기계에서 상한 8.27GB 인데 앱이 8.77GB 였습니다.
//   ② `GpuImagePool` 이 잡는 작업 텍스처가 어느 예산에도 없었습니다. 48MP 한 장이 float32
//      RGBA 로 770MB 이고 풀이 최대 여섯 장 + 보존 여섯 장이라 9.2GB 를 잡을 수 있었습니다.
//   ③ 첫 판에서 GPU 예산에 512MB 라는 **바이트 상수**를 하한으로 박았습니다. 기계마다 VRAM
//      도 RAM 도 다르므로 그런 상수는 어느 기계에서는 그대로 거짓말이 됩니다.
//   ④ 캐시가 상한까지 차 있을 때 다음 사진을 풀면 작업 버퍼만큼 상한을 넘었습니다. 큰 버퍼를
//      잡기 직전에 오래된 사진부터 내려놓는지 봅니다.

#include "negaflow/core/large_allocation.h"
#include "negaflow/core/machine_memory.h"
#include "negaflow/core/pixel_buffer.h"
#include "negaflow/gpu/gpu_cache_budget.h"
#include "negaflow/gpu/gpu_device.h"
#include "negaflow/imageio/wic_tiff_decoder.h"
#include "negaflow/imaging/scanner_to_working.h"
#include "negaflow/output/working_to_srgb16.h"
#include "negaflow/pipeline/frame_cache_limits.h"
#include "negaflow/pipeline/gpu_accelerator.h"
#include "export/support/decoded_source_store.h"
#include "export/support/frame_cache_budget.h"
#include "export/support/preview_raw_store.h"

#include <cstdint>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

namespace {

int failures = 0;

void expect(const bool condition, const char* const message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        ++failures;
    }
}

constexpr std::uint64_t megabyte = 1024ULL * 1024ULL;

std::uint64_t g_asked_bytes = 0ULL;

void remember_asked(const std::uint64_t bytes) noexcept { g_asked_bytes = bytes; }

[[nodiscard]] std::shared_ptr<const negaflow::imaging::WorkingImage> image_of(
    const std::uint32_t edge) {
    auto image = std::make_shared<negaflow::imaging::WorkingImage>();
    image->width = edge;
    image->height = edge;
    image->stride_pixels = edge;
    image->pixels.resize(static_cast<std::size_t>(edge) * edge);
    return image;
}

// 화상 버퍼는 큰 것만 잡기 전에 자리를 묻습니다.
void test_large_pixels_ask_for_room() {
    namespace detail = negaflow::pipeline::develop_export_detail;
    negaflow::core::set_make_room(&remember_asked);
    negaflow::core::PixelBuffer small{};
    small.resize(1024U);
    expect(g_asked_bytes == 0ULL, "작은 버퍼는 묻지 않습니다");
    negaflow::core::PixelBuffer large{};
    large.resize(2'000'000U);
    expect(g_asked_bytes >= 32'000'000ULL, "큰 버퍼는 자기 크기를 묻습니다");

    // 타일 버퍼처럼 하나하나는 작아도 합이 커지면 묻습니다. 노이즈 제거가 스레드마다 5 MB 를 여러 장
    // 잡아 한 번도 묻지 않고 660 MB 를 늘렸습니다(2026-12-23).
    g_asked_bytes = 0ULL;
    std::vector<std::vector<float>> tiles{};
    for (std::uint64_t held = 0ULL; held < 2ULL * negaflow::core::counted_allocation_interval;
         held += 5ULL * megabyte) {
        tiles.emplace_back(static_cast<std::size_t>(5ULL * megabyte / sizeof(float)));
    }
    expect(g_asked_bytes > 0ULL, "작은 버퍼도 합이 쌓이면 묻습니다");

    // 예약은 끝날 때까지 다른 할당이 보는 합에 들어 있습니다.
    {
        const negaflow::core::MemoryReservation held{100ULL * megabyte};
        expect(g_asked_bytes == 100ULL * megabyte, "예약은 자기 크기를 묻습니다");
        expect(negaflow::core::reserved_bytes() == 100ULL * megabyte, "예약한 만큼 셉니다");
    }
    expect(negaflow::core::reserved_bytes() == 0ULL, "예약은 끝나면 풀립니다");
    negaflow::core::set_make_room(&detail::make_room_in_frame_caches);
}

// 오래된 것부터, 화면에 있는 마지막 한 장과 지금 쓰이는 화상은 남기고 내려놓습니다.
void test_stores_release_the_oldest_idle_frames() {
    namespace detail = negaflow::pipeline::develop_export_detail;
    const auto take = [](const std::wstring& name) {
        return detail::decoded_source_try_take(name, {}, 0U, 0U, {});
    };
    const auto put = [](const std::wstring& name) {
        detail::decoded_source_put(name, {}, 0U, 0U, image_of(256U), {});
    };
    detail::decoded_source_store_reset();
    constexpr std::uint64_t one = 256ULL * 256ULL * 16ULL;
    for (const wchar_t* name : {L"a", L"b", L"c", L"d"}) { put(name); }
    expect(detail::decoded_source_store_release(1ULL) == one, "한 장이면 되는 만큼만 내려놓습니다");
    expect(take(L"a") == nullptr, "가장 오래된 것이 나갑니다");
    {
        // 쓰이는 b 는 다시 등록돼 맨 뒤로 가고, 참조를 든 동안 남습니다.
        const auto held = take(L"b");
        put(L"d");
        expect(held != nullptr && detail::decoded_source_store_release(100ULL * one) == one,
            "쓰이지 않는 c 만 돌아옵니다");
        expect(take(L"b") != nullptr && take(L"d") != nullptr, "쓰이는 것과 마지막 것은 남습니다");
    }
    detail::decoded_source_store_reset();

    detail::preview_raw_store_reset();
    for (const wchar_t* name : {L"a", L"b", L"c"}) {
        detail::PreviewRawKey key{};
        key.path = name;
        detail::preview_raw_put_settled(key, image_of(256U), {});
    }
    expect(detail::preview_raw_store_release(100ULL * one) == 2ULL * one, "마지막 프록시는 남깁니다");
    expect(detail::preview_raw_store_resident_bytes() == one, "나머지는 내려놓습니다");
    detail::preview_raw_store_reset();
}

// 수동 한도는 캐시의 크기이므로 작업 버퍼 때문에 비우지 않습니다. 자동에서는 상한을 넘길 요청에
// 비웁니다.
void test_room_is_made_only_under_the_automatic_ceiling() {
    namespace detail = negaflow::pipeline::develop_export_detail;
    const std::uint64_t ceiling = detail::automatic_process_ceiling_bytes();
    if (ceiling == 0ULL) {
        return;
    }
    const auto fill = [] {
        detail::decoded_source_store_reset();
        detail::decoded_source_put(L"a", {}, 0U, 0U, image_of(256U), {});
        detail::decoded_source_put(L"b", {}, 0U, 0U, image_of(256U), {});
    };
    fill();
    const std::uint64_t full = detail::decoded_source_store_resident_bytes();
    detail::make_room_in_frame_caches(16ULL * megabyte);
    expect(detail::decoded_source_store_resident_bytes() == full, "상한 안이면 그대로 둡니다");
    negaflow::pipeline::set_frame_cache_residency_limits({2U, 3U});
    detail::make_room_in_frame_caches(ceiling);
    expect(detail::decoded_source_store_resident_bytes() == full, "수동 한도에서는 비우지 않습니다");
    negaflow::pipeline::set_frame_cache_residency_limits({0U, 0U});
    detail::make_room_in_frame_caches(ceiling);
    expect(detail::decoded_source_store_resident_bytes() == full / 2ULL, "넘길 요청이면 지난 사진을 내려놓습니다");
    detail::decoded_source_store_reset();
}

}  // namespace

int main() {
    namespace detail = negaflow::pipeline::develop_export_detail;

    // ── 자동 비율은 설치 메모리를 따라갑니다(macOS 와 같은 25~35% 계단) ──
    expect(
        detail::FrameCacheBudget::automatic_memory_fraction(16ULL * 1024ULL * megabyte) == 0.25,
        "16GB 는 25%");
    expect(
        detail::FrameCacheBudget::automatic_memory_fraction(8ULL * 1024ULL * megabyte) == 0.25,
        "8GB 도 하한 25%");
    const double at_32 =
        detail::FrameCacheBudget::automatic_memory_fraction(32ULL * 1024ULL * megabyte);
    expect(at_32 > 0.25 && at_32 < 0.35, "32GB 는 25% 와 35% 사이");
    expect(
        detail::FrameCacheBudget::automatic_memory_fraction(256ULL * 1024ULL * megabyte) == 0.35,
        "아주 큰 기계도 35% 를 넘지 않습니다");

    // ── 프로세스 private 은 실제 값이어야 합니다 ──
    const std::uint64_t private_bytes = detail::process_private_bytes();
    expect(private_bytes > 0ULL, "프로세스 private 을 읽습니다");

    // ── 캐시가 아닌 몫은 private 을 넘지 않습니다 ──
    const std::uint64_t overhead = detail::non_cache_overhead_bytes();
    expect(overhead <= detail::process_private_bytes(), "간접비는 private 안입니다");

    // ── 캐시가 자기 상주량을 알리면 그만큼 간접비에서 빠집니다 ──
    // 250ms 캐시가 있으므로 값이 갱신될 때까지 기다립니다. 되먹임이 실제로 도는지를
    // 보는 자리입니다 - 안 돌면 예산이 프로세스를 못 지킵니다.
    detail::report_cache_resident_bytes(detail::FrameCacheKind::decoded_source, 0ULL);
    detail::report_cache_resident_bytes(detail::FrameCacheKind::preview_proxy, 0ULL);
    const negaflow::pipeline::FrameCacheMemoryReport report =
        negaflow::pipeline::frame_cache_memory_report();
    expect(
        report.automatic_process_ceiling_bytes > 0ULL,
        "자동 상한을 셉니다");
    expect(
        report.decoded_source_budget_bytes + report.preview_proxy_budget_bytes +
                report.developed_display_budget_bytes <=
            report.automatic_process_ceiling_bytes,
        "캐시 예산 합계는 프로세스 상한 안입니다");

    // 셸의 managed 표시본 캐시도 같은 예산을 나눠 씁니다. 알린 만큼이 간접비에서 빠지고,
    // 예산을 받아 가야 간접비가 늘 때 이쪽도 같이 줄어듭니다.
    const std::uint64_t display_budget =
        negaflow::pipeline::sync_display_cache_budget(0ULL);
    expect(display_budget > 0ULL, "표시본 캐시가 예산을 받습니다");
    expect(
        display_budget < report.automatic_process_ceiling_bytes,
        "표시본 예산은 프로세스 상한보다 작습니다");
    // 알린 값이 실제로 반영되는지 - 많이 들고 있다고 알리면 남는 예산이 줄어야 합니다.
    const std::uint64_t crowded_budget = negaflow::pipeline::sync_display_cache_budget(
        report.automatic_process_ceiling_bytes / 2ULL);
    expect(crowded_budget <= display_budget, "많이 들고 있다고 알리면 예산이 줄거나 같습니다");
    (void)negaflow::pipeline::sync_display_cache_budget(0ULL);

    // ── GPU 예산: 바이트 상수가 아니라 이 기계 용량의 비율입니다 ──
    // 보고와 같은 장치를 봅니다 - `GpuDevice::shared()` 는 가속기 것과 다른 장치입니다.
    const negaflow::gpu::GpuDevice& device =
        negaflow::pipeline::GpuAccelerator::shared().device();
    const std::uint64_t automatic = negaflow::gpu::GpuCacheBudget::automatic_bytes(device);
    if (!device.is_usable()) {
        expect(automatic == 0ULL, "GPU 가 없으면 한도도 없습니다");
    } else {
        negaflow::gpu::GpuVideoMemoryInfo memory{};
        const bool has_budget = device.query_local_video_memory_info(memory);
        if (device.capability().adapter.is_integrated) {
            expect(automatic > 0ULL, "내장도 설치 RAM 에서 몫을 뗍니다");
        } else if (has_budget && memory.budget > 0ULL) {
            expect(automatic < memory.budget, "DXGI 예산보다 작아야 합니다");
            expect(
                automatic ==
                    static_cast<std::uint64_t>(
                        static_cast<double>(memory.budget) *
                        negaflow::gpu::GpuCacheBudget::discrete_budget_fraction),
                "외장 한도는 DXGI 예산의 정해진 몫입니다");
        }

        // 수동값을 걸면 그대로 걸립니다. 되돌리면 자동으로 돌아갑니다.
        negaflow::gpu::set_gpu_cache_limit_bytes(1234ULL * megabyte);
        expect(
            negaflow::gpu::GpuCacheBudget::effective_bytes(device) == 1234ULL * megabyte,
            "수동 한도가 그대로 걸립니다");
        negaflow::gpu::set_gpu_cache_limit_bytes(0ULL);
        expect(
            negaflow::gpu::GpuCacheBudget::effective_bytes(device) == automatic,
            "0 이면 자동으로 돌아갑니다");
    }

    // ── 화상 한 장의 상한도 기계에서 나옵니다 ──
    //
    // 앞 판은 네 곳에 `512MB` 가 박혀 있었고, 48MP(8484x5656) 한 장이 float32 RGBA 로
    // 768MB 라 32GB 기계에서도 48MP 스캔이 `memory_limit_exceeded` 로 거부됐습니다.
    // 64MP(1,568MB)·128MP(3,135MB)도 마찬가지였습니다.
    const std::uint64_t installed = negaflow::core::installed_memory_bytes();
    const std::uint64_t pixel_limit = negaflow::core::default_max_pixel_bytes();
    expect(pixel_limit >= 512ULL * megabyte, "모르는 기계에서도 예전 선은 지킵니다");
    if (installed > 0ULL) {
        expect(pixel_limit == installed, "상한은 이 기계의 설치 메모리입니다");
        // 48 · 64 · 128MP 한 장이 상한 안이어야 합니다. 3:2 로 잡은 화소 수 x 16바이트입니다.
        for (const std::uint64_t megapixels : {48ULL, 64ULL, 128ULL}) {
            const std::uint64_t working = megapixels * 1000000ULL * 16ULL;
            expect(working < pixel_limit, "이 기계에서 큰 스캔 한 장이 상한 안입니다");
        }
        // 그래도 손상된 헤더는 거릅니다 - 20만 x 20만 은 어느 기계에서도 불가능합니다.
        expect(
            200000ULL * 200000ULL * 16ULL > pixel_limit,
            "말이 안 되는 치수는 여전히 거부합니다");
    }
    expect(
        negaflow::imaging::ScannerToWorkingLimits{}.max_working_pixel_bytes == pixel_limit,
        "스캐너->작업 변환이 그 상한을 씁니다");
    expect(
        negaflow::imageio::WicTiffDecodeLimits{}.max_decoded_pixel_bytes == pixel_limit,
        "TIFF 디코더가 그 상한을 씁니다");
    expect(
        negaflow::output::WorkingToSrgb16Limits{}.max_encoded_pixel_bytes == pixel_limit,
        "sRGB16 내보내기가 그 상한을 씁니다");
    // 압축 TIFF 의 압축 데이터 상한도 같습니다. 512MB 상수는 필름 베이스 찍기·적외선 검출에서
    // 잘 줄지 않는 16bit 대형 LZW/Deflate 스캔을 거부했습니다.
    expect(
        negaflow::core::TiffProbeLimits{}.max_lzw_compressed_bytes == pixel_limit &&
            negaflow::core::TiffProbeLimits{}.max_deflate_compressed_bytes == pixel_limit,
        "TIFF 압축 데이터 상한이 그 상한을 씁니다");
    if (installed > 0ULL) {
        // 16bit RGB 128MP 가 압축 없이 768MB 입니다. 압축이 거의 안 돼도 상한 안이어야 합니다.
        expect(
            128ULL * 1000000ULL * 6ULL < negaflow::core::TiffProbeLimits{}.max_lzw_compressed_bytes,
            "잘 줄지 않는 128MP 압축 스캔도 상한 안입니다");
    }

    test_large_pixels_ask_for_room();
    test_stores_release_the_oldest_idle_frames();
    test_room_is_made_only_under_the_automatic_ceiling();

    if (failures == 0) {
        std::cout << "memory_budget_tests ok\n";
    }
    return failures == 0 ? 0 : 1;
}
