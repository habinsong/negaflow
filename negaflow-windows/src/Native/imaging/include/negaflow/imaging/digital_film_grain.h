#pragma once

#include "negaflow/imaging/digital_film_physics.h"
#include "negaflow/imaging/scanner_to_working.h"

#include <cstdint>

namespace negaflow::imaging {

inline constexpr char digital_film_grain_algorithm_version[] =
    "chromabase-digital-film-grain-cpu-v2";

struct DigitalFilmGrainParameters final {
    FilmEmulation emulation{FilmEmulation::none};
    double strength{0.0};
};

enum class DigitalFilmGrainStatus : std::uint8_t {
    ok = 0,
    invalid_parameter,
    kernel_failed,
};

struct DigitalFilmGrainInfo final {
    bool applied{false};
    negaflow::core::KernelStatus kernel_status{
        negaflow::core::KernelStatus::ok};
};

struct DigitalFilmGrainResult final {
    DigitalFilmGrainStatus status{DigitalFilmGrainStatus::invalid_parameter};
    DigitalFilmGrainInfo info{};
    WorkingImage image{};
};

[[nodiscard]] bool valid_digital_film_grain_parameters(
    const DigitalFilmGrainParameters& parameters) noexcept;

// 밀도 도메인 응답과 난수장(`grain_field.h`) 모두 macOS 와 같습니다. 난수장은 절대 좌표의 함수라
// 다시 그리거나 타일로 나눠도 흔들리지 않습니다.
[[nodiscard]] DigitalFilmGrainResult apply_digital_film_grain(
    WorkingImage image,
    const DigitalFilmGrainParameters& parameters) noexcept;

[[nodiscard]] DigitalFilmGrainResult apply_digital_film_grain_material(
    WorkingImage image,
    const DigitalFilmGrainProfile& profile,
    double strength) noexcept;

[[nodiscard]] const char* digital_film_grain_status_name(
    DigitalFilmGrainStatus status) noexcept;

}  // namespace negaflow::imaging
