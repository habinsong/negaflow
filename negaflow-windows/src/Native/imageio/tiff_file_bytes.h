#pragma once

#include "negaflow/core/tiff_probe.h"

#include <Windows.h>
#include <objidl.h>
#include <wrl/client.h>

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <stop_token>
#include <utility>

namespace negaflow::imageio::wic_tiff_detail {

// 파일 전체를 한 번에 순서대로 읽어 둔 것입니다. 레인마다 파일을 따로 열면 캐시에 없는 파일을
// 여러 자리에서 조금씩 읽게 됩니다 - 실측(NVMe, 44MB 스캔) 순차 20ms 가 레인 읽기로는 400ms 를
// 넘었습니다. 너무 큰 파일은 메모리에 올리지 않습니다.
class TiffFileBytes final {
public:
    static constexpr std::uint64_t maximum_bytes = 256ULL * 1024ULL * 1024ULL;

    // 크거나, 못 읽거나, 멈추라고 하면 null 입니다. 그때는 호출부가 파일 스트림으로 갑니다.
    [[nodiscard]] static std::shared_ptr<const TiffFileBytes> load(
        const std::filesystem::path& path,
        const std::stop_token& stop_token) noexcept;

    // 같은 바이트를 가리키되 읽기 위치는 따로인 스트림입니다. 바이트보다 오래 쓰면 안 됩니다.
    [[nodiscard]] Microsoft::WRL::ComPtr<IStream> open_stream() const noexcept;

    [[nodiscard]] const std::uint8_t* data() const noexcept {
        return bytes_.get();
    }

    [[nodiscard]] std::size_t size() const noexcept {
        return size_;
    }

private:
    std::unique_ptr<std::uint8_t[]> bytes_{};
    std::size_t size_{0U};
};

class TiffFileBytesReader final : public negaflow::core::TiffRandomAccessReader {
public:
    explicit TiffFileBytesReader(std::shared_ptr<const TiffFileBytes> bytes) noexcept
        : bytes_(std::move(bytes)) {}

    [[nodiscard]] std::uint64_t size() const noexcept override;
    [[nodiscard]] bool read(
        std::uint64_t offset,
        std::uint8_t* destination,
        std::size_t byte_count) const noexcept override;
    [[nodiscard]] std::unique_ptr<negaflow::core::TiffRandomAccessReader> clone()
        const noexcept override;

private:
    std::shared_ptr<const TiffFileBytes> bytes_;
};

}  // namespace negaflow::imageio::wic_tiff_detail
