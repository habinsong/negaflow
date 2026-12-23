#include "tiff_file_bytes.h"

#include "negaflow/core/parallel_rows.h"

#include <wincodec.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <new>

namespace negaflow::imageio::wic_tiff_detail {
namespace {

constexpr std::size_t read_chunk_bytes = 4U * 1024U * 1024U;

class FileHandle final {
public:
    explicit FileHandle(const HANDLE handle) noexcept : handle_(handle) {}
    FileHandle(const FileHandle&) = delete;
    FileHandle& operator=(const FileHandle&) = delete;
    ~FileHandle() noexcept {
        if (handle_ != INVALID_HANDLE_VALUE) {
            ::CloseHandle(handle_);
        }
    }

    [[nodiscard]] HANDLE get() const noexcept {
        return handle_;
    }

private:
    HANDLE handle_;
};

[[nodiscard]] FileHandle open_for_reading(const std::filesystem::path& path) noexcept {
    return FileHandle{::CreateFileW(
        path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN, nullptr)};
}

[[nodiscard]] bool read_at(
    const HANDLE file,
    const std::uint64_t offset,
    std::uint8_t* const destination,
    const std::size_t byte_count) noexcept {
    OVERLAPPED position{};
    position.Offset = static_cast<DWORD>(offset);
    position.OffsetHigh = static_cast<DWORD>(offset >> 32U);
    DWORD actual = 0U;
    return file != INVALID_HANDLE_VALUE &&
        ::ReadFile(file, destination, static_cast<DWORD>(byte_count), &actual, &position) != FALSE &&
        actual == byte_count;
}

}  // namespace

std::shared_ptr<const TiffFileBytes> TiffFileBytes::load(
    const std::filesystem::path& path,
    const std::stop_token& stop_token) noexcept {
    try {
        const FileHandle file = open_for_reading(path);
        LARGE_INTEGER size{};
        if (file.get() == INVALID_HANDLE_VALUE || ::GetFileSizeEx(file.get(), &size) == FALSE ||
            size.QuadPart <= 0 || static_cast<std::uint64_t>(size.QuadPart) > maximum_bytes) {
            return {};
        }
        const auto result = std::make_shared<TiffFileBytes>();
        result->size_ = static_cast<std::size_t>(size.QuadPart);
        result->bytes_ = std::make_unique_for_overwrite<std::uint8_t[]>(result->size_);
        const auto chunks =
            static_cast<std::uint32_t>((result->size_ + read_chunk_bytes - 1U) / read_chunk_bytes);
        std::atomic<bool> failed{false};
        // 캐시에 있는 파일은 복사와 첫 접근이 시간을 다 쓰므로 나눠 읽습니다. 핸들 하나는 읽기를
        // 한 번에 하나만 받아들여 레인마다 따로 엽니다.
        negaflow::core::for_each_row_block(
            chunks,
            result->size_,
            [&](const std::uint32_t first, const std::uint32_t count) noexcept {
                const FileHandle lane = open_for_reading(path);
                for (std::uint32_t chunk = first; chunk < first + count; ++chunk) {
                    if (failed.load(std::memory_order_relaxed) || stop_token.stop_requested()) {
                        return;
                    }
                    const std::size_t offset = static_cast<std::size_t>(chunk) * read_chunk_bytes;
                    if (!read_at(
                            lane.get(), offset, result->bytes_.get() + offset,
                            std::min(read_chunk_bytes, result->size_ - offset))) {
                        failed.store(true, std::memory_order_relaxed);
                    }
                }
            });
        if (failed.load(std::memory_order_relaxed) || stop_token.stop_requested()) {
            return {};
        }
        return result;
    } catch (const std::bad_alloc&) {
        return {};
    }
}

Microsoft::WRL::ComPtr<IStream> TiffFileBytes::open_stream() const noexcept {
    Microsoft::WRL::ComPtr<IWICImagingFactory> factory{};
    Microsoft::WRL::ComPtr<IWICStream> stream{};
    if (FAILED(::CoCreateInstance(
            CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
        FAILED(factory->CreateStream(&stream)) ||
        // WIC 는 읽기만 해도 쓸 수 있는 포인터를 요구합니다. 디코더는 쓰지 않습니다.
        FAILED(stream->InitializeFromMemory(bytes_.get(), static_cast<DWORD>(size_)))) {
        return {};
    }
    return stream;
}

std::uint64_t TiffFileBytesReader::size() const noexcept {
    return bytes_->size();
}

bool TiffFileBytesReader::read(
    const std::uint64_t offset,
    std::uint8_t* const destination,
    const std::size_t byte_count) const noexcept {
    if (destination == nullptr || offset > bytes_->size() ||
        byte_count > bytes_->size() - static_cast<std::size_t>(offset)) {
        return false;
    }
    std::memcpy(destination, bytes_->data() + offset, byte_count);
    return true;
}

std::unique_ptr<negaflow::core::TiffRandomAccessReader> TiffFileBytesReader::clone()
    const noexcept {
    try {
        return std::make_unique<TiffFileBytesReader>(bytes_);
    } catch (const std::bad_alloc&) {
        return nullptr;
    }
}

}  // namespace negaflow::imageio::wic_tiff_detail
