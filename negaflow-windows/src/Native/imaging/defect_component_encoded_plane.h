#pragma once

#include "negaflow/core/pixel.h"
#include "negaflow/core/pixel_buffer.h"

#include <cstddef>
#include <cstdint>
#include <vector>

namespace negaflow::imaging::defect_component_repair_detail {

// 결함 수리가 읽는 sRGB 부호화 화소입니다. 닿은 자리만 부호화합니다.
//
// 수리는 결함과 그 둘레만 읽습니다. 사용자 스캔 5장의 IR 결함 기록에서 읽는 화소는 0~5.7% 였는데
// 전에는 조각의 모든 화소를 `pow` 세 번으로 부호화하고 한 벌 더 복사했습니다(2026-12-23 실측,
// 사진당 84~376 ms). 화소마다 계산은 그대로라 읽히는 값은 같습니다.
//
// 읽기도 부호화를 남기므로 **한 스레드에서만** 씁니다. `prepare` 로 미리 채운 화소를 읽는 것은 여러
// 스레드에서 해도 됩니다.
class EncodedPlane final {
public:
    // `linear` 는 이 객체보다 오래 살아야 하고, 그동안 바뀌면 안 됩니다.
    EncodedPlane(
        const negaflow::core::Rgba32F* linear,
        std::size_t stride_pixels,
        int width,
        int height);

    [[nodiscard]] const negaflow::core::Rgba32F& operator[](
        const std::size_t index) const noexcept {
        const std::size_t run = index / run_pixels;
        if (ready_[run] == 0U) {
            encode_run(run);
        }
        return values_[index];
    }

    // 채운 결과를 되먹일 자리입니다. 이미 부호화된 화소만 고칩니다.
    [[nodiscard]] negaflow::core::Rgba32F& writable(const std::size_t index) noexcept {
        (void)(*this)[index];
        return values_[index];
    }

    // `weights` 가 0 이 아닌 화소와 그 둘레를 여러 스레드로 미리 부호화합니다.
    void prepare(const std::vector<std::uint8_t>& weights);

private:
    static constexpr std::size_t run_pixels = 32U;

    void encode_run(std::size_t run) const noexcept;

    const negaflow::core::Rgba32F* linear_;
    std::size_t stride_pixels_;
    std::size_t width_;
    std::size_t height_;
    mutable negaflow::core::PixelBuffer values_;
    mutable std::vector<std::uint8_t> ready_;
};

}  // namespace negaflow::imaging::defect_component_repair_detail
