#pragma once

#include "negaflow/imaging/perspective_geometry.h"
#include "negaflow/imaging/scanner_to_working.h"

#include <array>
#include <cstdint>

namespace negaflow::imaging {

inline constexpr char image_transform_algorithm_version[] =
    "chromabase-image-transform-cpu-v2";

enum class ImageRotation : std::uint8_t {
    degrees_0 = 0,
    degrees_90,
    degrees_180,
    degrees_270,
};

struct NormalizedCropRect final {
    double x{0.0};
    double y{0.0};
    double width{1.0};
    double height{1.0};
};

// 변환(원근)으로 원본이 닿지 않는 자리를 무엇으로 둘지. 이 자리는 "데이터 없음"입니다.
// 내보내기는 알파를 담는 형식도 있으므로 불투명한 흰색으로 굽습니다(macOS `.white`). 프리뷰는
// 같은 흰색에 커버리지(알파) 0 을 실어, 알파를 보는 쪽(히스토그램·클리핑 경고·자동 보정)이 빈
// 곳을 진짜 흰 화소로 세지 않게 합니다. 알파를 무시하는 쪽은 지금처럼 흰색을 봅니다.
enum class UncoveredFill : std::uint8_t {
    opaque_white = 0,
    white_without_coverage,
};

struct ImageTransformParameters final {
    ImageRotation rotation{ImageRotation::degrees_0};
    bool flip_horizontal{false};
    bool flip_vertical{false};
    bool has_crop{false};
    NormalizedCropRect crop{};
    double straighten_angle{0.0};
    // 회전·뒤집기 뒤, 수평 보정 앞에 거는 변환(원근)입니다.
    PerspectiveParameters perspective{};
    // 맨 뒤에 둡니다 — 옛 ABI 요청이 위 필드들을 순서대로 채웁니다.
    UncoveredFill uncovered_fill{UncoveredFill::opaque_white};
};

enum class ImageTransformStatus : std::uint8_t {
    ok = 0,
    invalid_parameter,
    invalid_image,
    allocation_failed,
};

struct ImageTransformInfo final {
    bool applied{false};
    bool resampled{false};
};

struct ImageTransformResult final {
    ImageTransformStatus status{ImageTransformStatus::invalid_parameter};
    ImageTransformInfo info{};
    WorkingImage image{};
};

// 변환 전체를 "목표 화소가 원본의 어디를 읽는가" 로 적은 계획입니다. 회전·뒤집기·자르기는 정수
// 자리 옮김이고, 원근·수평 보정은 두 식을 합친 3×3 행렬 하나로 **한 번만** 읽습니다. CPU
// `apply_image_transform_gather` 와 발행 커널(`preview_display_encode.hlsl`)이 같은 계획을 쓰므로
// 변환이 있는 프리뷰도 화상이 GPU 에 머뭅니다.
//
// 두 보정을 차례로 그리면 그림을 두 번 보간해 그만큼 흐려집니다. 보간은 바이큐빅(Catmull-Rom)이고
// 링잉은 가장 가까운 네 화소의 범위로 눌러 막습니다. 1.64° 회전에서 잰 값(0.3 cycle/px 응답, 균일
// 잡음의 자리별 표준편차): 이중선형 0.74·0.51~0.81, 이 식 0.88·0.66~0.94. macOS
// `ImageTransformResample`·`geometryResample` 과 같은 식입니다.
struct ImageTransformGather final {
    std::uint32_t output_width{0};
    std::uint32_t output_height{0};
    // 자르기 전 그림에서의 자르기 시작점입니다.
    std::uint32_t crop_left{0};
    std::uint32_t crop_top{0};
    ImageRotation rotation{ImageRotation::degrees_0};
    bool flip_horizontal{false};
    bool flip_vertical{false};
    std::uint32_t oriented_width{0};
    std::uint32_t oriented_height{0};
    // 원근이나 수평 보정이 있으면 true 입니다. 아래 값은 그때만 씁니다.
    bool resample{false};
    // 자르기 전 출력 크기입니다.
    std::uint32_t base_width{0};
    std::uint32_t base_height{0};
    // 출력 좌표(중심 원점) → 방위를 적용한 원본 좌표(중심 원점). 화소, y 아래, 행 우선입니다.
    std::array<double, 9> matrix{};
    // 원본이 닿지 않는 자리가 남는가. 아니면 가장자리 화소를 그대로 늘려 읽습니다.
    bool leaves_uncovered{false};
    // 출력 화소 한 변을 나누어 읽는 수입니다. 줄어드는 자리의 앨리어싱을 막습니다.
    std::uint32_t subsamples{1};
    UncoveredFill uncovered_fill{UncoveredFill::opaque_white};
};

[[nodiscard]] bool plan_image_transform_gather(
    const ImageTransformParameters& parameters,
    std::uint32_t source_width,
    std::uint32_t source_height,
    ImageTransformGather& out) noexcept;

[[nodiscard]] bool valid_image_transform_parameters(
    const ImageTransformParameters& parameters) noexcept;

// Fixed macOS geometry order: flip H, flip V, quarter-turn rotation, perspective,
// straighten with an inscribed same-aspect crop, then normalized y-up crop.
[[nodiscard]] ImageTransformResult apply_image_transform(
    WorkingImage image,
    const ImageTransformParameters& parameters) noexcept;

// 이미 세운 계획을 CPU 로 겁니다. 계획은 `image` 의 크기로 세운 것이어야 합니다.
[[nodiscard]] ImageTransformResult apply_image_transform_gather(
    const WorkingImage& image,
    const ImageTransformGather& gather) noexcept;

[[nodiscard]] const char* image_transform_status_name(
    ImageTransformStatus status) noexcept;

} // namespace negaflow::imaging
