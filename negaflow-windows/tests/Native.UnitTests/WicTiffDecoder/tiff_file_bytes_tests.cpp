#include "wic_tiff_decoder_test_support.h"

#include "tiff_file_bytes.h"

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <stop_token>
#include <vector>

namespace wic_tiff_decoder_tests {

using negaflow::imageio::wic_tiff_detail::TiffFileBytes;
using negaflow::imageio::wic_tiff_detail::TiffFileBytesReader;

// 여러 레인이 나눠 읽어도 파일과 같은 바이트여야 하고, 못 읽는 경우에는 반쯤 찬 것을 내지 않습니다.
void test_tiff_file_bytes(const std::filesystem::path& root) {
    // 4MB 조각 두 개와 자투리 하나로 나뉘는 크기입니다.
    std::vector<std::uint8_t> expected(9U * 1024U * 1024U + 13U);
    std::uint32_t state = 0x9E3779B9U;
    for (std::uint8_t& value : expected) {
        state = state * 1664525U + 1013904223U;
        value = static_cast<std::uint8_t>(state >> 24U);
    }
    const std::filesystem::path path = root / L"file-bytes.bin";
    write_fixture(path, expected);

    const auto bytes = TiffFileBytes::load(path, {});
    expect(bytes != nullptr, "file bytes load");
    if (bytes == nullptr) {
        return;
    }
    expect(
        std::vector<std::uint8_t>(bytes->data(), bytes->data() + bytes->size()) == expected,
        "file bytes match the file");

    const TiffFileBytesReader reader{bytes};
    std::vector<std::uint8_t> tail(13U);
    expect(
        reader.size() == expected.size() &&
            reader.read(expected.size() - tail.size(), tail.data(), tail.size()) &&
            std::equal(tail.begin(), tail.end(), expected.end() - 13),
        "file bytes reader reads up to the last byte");
    expect(
        !reader.read(expected.size() - 12U, tail.data(), tail.size()) &&
            !reader.read(expected.size() + 1U, tail.data(), 1U),
        "file bytes reader refuses reads past the end");

    std::stop_source stopped{};
    stopped.request_stop();
    expect(TiffFileBytes::load(path, stopped.get_token()) == nullptr, "stopped load yields nothing");
    expect(TiffFileBytes::load(root / L"missing.bin", {}) == nullptr, "missing file yields nothing");

    const std::filesystem::path empty = root / L"empty.bin";
    write_fixture(empty, {});
    expect(TiffFileBytes::load(empty, {}) == nullptr, "empty file yields nothing");

    // 한도를 넘는 파일은 메모리에 올리지 않고 파일 스트림으로 갑니다.
    const std::filesystem::path large = root / L"large.bin";
    write_fixture(large, {0U});
    std::filesystem::resize_file(large, TiffFileBytes::maximum_bytes + 1U);
    expect(TiffFileBytes::load(large, {}) == nullptr, "oversized file stays on disk");
}

}  // namespace wic_tiff_decoder_tests
