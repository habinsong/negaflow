#include "negaflow/core/large_allocation.h"

#include <atomic>
#include <cstddef>
#include <cstdlib>
#include <mutex>
#include <new>

namespace negaflow::core {
namespace {

std::atomic<MakeRoom> g_make_room{nullptr};
std::atomic<std::uint64_t> g_counted_bytes{0U};
std::atomic<std::uint64_t> g_reserved_bytes{0U};

// 캐시가 자리를 비우는 동안 같은 스레드가 다시 들어오지 않게 합니다.
thread_local bool t_making_room = false;

// 프로세스 종료 중에도 다른 스레드가 할당할 수 있어 풀지 않습니다. 저장소가 정적이라 만드는 데
// 할당이 필요 없습니다(`operator new` 안에서 씁니다).
[[nodiscard]] std::mutex& turn() noexcept {
    alignas(std::mutex) static std::byte storage[sizeof(std::mutex)];
    static std::mutex* const shared = ::new (static_cast<void*>(storage)) std::mutex{};
    return *shared;
}

void ask(const std::uint64_t bytes) noexcept {
    const MakeRoom make_room = g_make_room.load(std::memory_order_acquire);
    if (make_room == nullptr || t_making_room) {
        return;
    }
    t_making_room = true;
    make_room(bytes);
    t_making_room = false;
}

// 작은 할당은 합이 쌓였을 때만 봅니다.
void count(const std::uint64_t bytes) noexcept {
    if (g_counted_bytes.fetch_add(bytes, std::memory_order_relaxed) + bytes >=
        counted_allocation_interval) {
        g_counted_bytes.store(0U, std::memory_order_relaxed);
        ask(bytes);
    }
}

[[nodiscard]] void* allocate(const std::size_t size) {
    const std::size_t bytes = size == 0U ? 1U : size;
    std::unique_lock<std::mutex> hold{};
    if (bytes >= counted_allocation_bytes && !t_making_room &&
        g_make_room.load(std::memory_order_acquire) != nullptr) {
        if (bytes >= large_allocation_bytes) {
            // 자리를 비운 뒤 실제로 잡을 때까지 다른 큰 할당이 같은 빈자리를 보지 못하게 차례를
            // 세웁니다.
            hold = std::unique_lock<std::mutex>{turn()};
            ask(bytes);
        } else {
            count(bytes);
        }
    }
    for (;;) {
        if (void* const block = std::malloc(bytes)) {
            return block;
        }
        const std::new_handler handler = std::get_new_handler();
        if (handler == nullptr) {
            throw std::bad_alloc{};
        }
        handler();
    }
}

}  // namespace

void set_make_room(const MakeRoom make_room) noexcept {
    g_make_room.store(make_room, std::memory_order_release);
}

void make_room_for(const std::uint64_t bytes) noexcept {
    if (bytes >= large_allocation_bytes) {
        ask(bytes);
    } else if (bytes >= counted_allocation_bytes) {
        count(bytes);
    }
}

MemoryReservation::MemoryReservation(const std::uint64_t bytes) noexcept : bytes_{bytes} {
    const std::lock_guard<std::mutex> hold{turn()};
    make_room_for(bytes);
    g_reserved_bytes.fetch_add(bytes, std::memory_order_relaxed);
}

MemoryReservation::~MemoryReservation() {
    g_reserved_bytes.fetch_sub(bytes_, std::memory_order_relaxed);
}

std::uint64_t reserved_bytes() noexcept {
    return g_reserved_bytes.load(std::memory_order_relaxed);
}

}  // namespace negaflow::core

// 이 라이브러리를 품은 DLL·실행 파일의 모든 C++ 할당이 지나갑니다. 배열·nothrow 형은 표준 구현이
// 이 둘을 부릅니다.
void* operator new(const std::size_t size) { return negaflow::core::allocate(size); }
void operator delete(void* const block) noexcept { std::free(block); }
void operator delete(void* const block, std::size_t) noexcept { std::free(block); }
