#pragma once

#include "negaflow/core/pixel.h"

#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

namespace negaflow::core {

// 화상 버퍼의 할당기입니다. `resize(n)` 이 새 화소를 0 으로 채우지 않습니다.
template <class T>
struct UninitializedAllocator : std::allocator<T> {
    template <class U>
    struct rebind {
        using other = UninitializedAllocator<U>;
    };

    UninitializedAllocator() noexcept = default;
    template <class U>
    UninitializedAllocator(const UninitializedAllocator<U>&) noexcept {}

    // 값 없이 만드는 자리만 비웁니다. 값을 주는 만들기(복사·채우기)는 표준 방식 그대로입니다.
    template <class U>
    void construct(U* const) noexcept {}
};

using UninitializedPixels = std::vector<Rgba32F, UninitializedAllocator<Rgba32F>>;

// 화상 한 장의 화소입니다. `std::vector` 와 같게 쓰되 큰 화상에서 두 가지가 다릅니다.
//
// - `resize(n)` 이 새 화소를 0 으로 채우지 않습니다. 한 스레드가 새 페이지를 처음 만지며 277 MB
//   (5088x3401)를 채우는 데 46~51 ms 인데, 디코드·축소는 곧바로 모든 화소를 쓰므로 그 값이 버려집니다.
//   `resize(n)` 뒤에는 **모든 화소를 써야 합니다.** 비워 두는 자리가 있으면 `resize(n, Rgba32F{})`
//   로 0 을 명시합니다.
// - 복사를 여러 스레드로 나눕니다. 같은 크기의 복사가 41~47 ms 에서 14 ms 가 됩니다.
//
// 수치는 2026-12-23 에 i5-14400F 에서 쟀습니다.
class PixelBuffer final : public UninitializedPixels {
public:
    using UninitializedPixels::UninitializedPixels;

    PixelBuffer() noexcept = default;
    PixelBuffer(const PixelBuffer& other);
    PixelBuffer(PixelBuffer&&) noexcept = default;
    PixelBuffer& operator=(const PixelBuffer& other);
    PixelBuffer& operator=(PixelBuffer&&) noexcept = default;
    ~PixelBuffer() = default;

private:
    void copy_from(const PixelBuffer& other);
};

}  // namespace negaflow::core
