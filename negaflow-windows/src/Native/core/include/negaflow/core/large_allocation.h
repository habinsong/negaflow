#pragma once

#include <cstdint>

namespace negaflow::core {

// 이 크기부터 "큰 버퍼"로 봅니다. 화상 한 장(3600x2400 프록시가 138 MB)은 모두 넘고, 작은
// 표·마스크는 넘지 않습니다.
inline constexpr std::uint64_t large_allocation_bytes = 16ULL * 1024ULL * 1024ULL;

// 이 크기부터는 하나하나가 작아도 합을 셉니다. 사진을 타일로 나눠 도는 단계는 스레드마다 수 MB
// 버퍼를 여러 장 잡아, 큰 버퍼 하나 없이 수백 MB 가 늘어납니다.
inline constexpr std::uint64_t counted_allocation_bytes = 1024ULL * 1024ULL;

// 센 합이 이만큼 쌓일 때마다 한도를 다시 봅니다.
inline constexpr std::uint64_t counted_allocation_interval = 64ULL * 1024ULL * 1024ULL;

// 메모리를 잡기 직전에 불립니다. 사진 캐시가 등록해 두고, 이 할당이 메모리 한도를 넘기겠으면
// 오래된 사진부터 내려놓습니다.
//
// 캐시는 새 사진을 담을 때만 한도를 봤습니다. 그런데 최고점은 그 다음 사진을 푸는 동안(디코드 +
// 결함 제거 + 현상의 작업 버퍼)이라, 캐시가 한도까지 차 있으면 작업 버퍼만큼 그대로 넘었습니다
// (2026-12-23 실측: 한도 8,958 MB 에 최고 9,662 MB).
//
// 이 라이브러리의 `operator new` 가 스스로 부르므로 `std::vector` 와 화상 버퍼는 따로 알릴 것이
// 없습니다. 단계마다 쓸 양을 미리 적던 방식은 적지 않은 단계(노이즈 제거 660 MB)에서 넘었습니다.
using MakeRoom = void (*)(std::uint64_t bytes) noexcept;
void set_make_room(MakeRoom make_room) noexcept;

// `operator new` 를 거치지 않는 할당(GPU 텍스처, 셸의 관리 버퍼) 앞에서 부릅니다.
void make_room_for(std::uint64_t bytes) noexcept;

// 다른 DLL(LibRaw)이 곧 잡을 몫입니다. 자리를 비운 뒤 그 일이 끝날 때까지 들고 있습니다. 아직
// 잡지 않은 동안 다른 스레드가 같은 빈자리를 보고 또 채우지 못하게 합니다.
class MemoryReservation final {
public:
    explicit MemoryReservation(std::uint64_t bytes) noexcept;
    MemoryReservation(const MemoryReservation&) = delete;
    MemoryReservation& operator=(const MemoryReservation&) = delete;
    ~MemoryReservation();

private:
    std::uint64_t bytes_{0U};
};

// 지금 예약된 합입니다.
[[nodiscard]] std::uint64_t reserved_bytes() noexcept;

}  // namespace negaflow::core
