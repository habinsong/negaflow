#include "negaflow/imaging/image_transform.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <utility>

namespace negaflow::imaging {
namespace {

using Matrix = std::array<double, 9>;

constexpr double straighten_threshold = 1.0e-4;

[[nodiscard]] Matrix multiply(const Matrix& a, const Matrix& b) noexcept {
    Matrix out{};
    for (std::size_t row = 0U; row < 3U; ++row) {
        for (std::size_t column = 0U; column < 3U; ++column) {
            double sum = 0.0;
            for (std::size_t k = 0U; k < 3U; ++k) {
                sum += a[(row * 3U) + k] * b[(k * 3U) + column];
            }
            out[(row * 3U) + column] = sum;
        }
    }
    return out;
}

// 네 모서리와 중심에서 출력 한 화소가 덮는 원본 화소 수의 최댓값으로 정합니다. 화소마다 바꾸면
// 선명도가 갈리는 선이 보입니다.
[[nodiscard]] std::uint32_t resample_subsamples(
    const Matrix& m, const double width, const double height) noexcept {
    const double x = width * 0.5;
    const double y = height * 0.5;
    const PerspectivePoint points[] = {{0.0, 0.0}, {-x, -y}, {x, -y}, {x, y}, {-x, y}};
    double largest = 1.0;
    for (const PerspectivePoint point : points) {
        const double z = (m[6] * point.x) + (m[7] * point.y) + m[8];
        if (!(z > 1.0e-9)) {
            return 4U;
        }
        const double u = ((m[0] * point.x) + (m[1] * point.y) + m[2]) / z;
        const double v = ((m[3] * point.x) + (m[4] * point.y) + m[5]) / z;
        for (std::size_t axis = 0U; axis < 2U; ++axis) {
            largest = std::max(largest, std::hypot(
                (m[axis] - (u * m[6U + axis])) / z, (m[3U + axis] - (v * m[6U + axis])) / z));
        }
    }
    return largest <= 1.001 ? 1U : (largest <= 2.0 ? 2U : 4U);
}

} // namespace

bool plan_image_transform_gather(
    const ImageTransformParameters& parameters,
    const std::uint32_t source_width,
    const std::uint32_t source_height,
    ImageTransformGather& out) noexcept {
    out = {};
    if (!valid_image_transform_parameters(parameters) || source_width == 0U ||
        source_height == 0U) {
        return false;
    }
    const bool swap_dimensions =
        parameters.rotation == ImageRotation::degrees_90 ||
        parameters.rotation == ImageRotation::degrees_270;
    out.rotation = parameters.rotation;
    out.flip_horizontal = parameters.flip_horizontal;
    out.flip_vertical = parameters.flip_vertical;
    out.oriented_width = swap_dimensions ? source_height : source_width;
    out.oriented_height = swap_dimensions ? source_width : source_height;
    out.uncovered_fill = parameters.uncovered_fill;

    // 보정의 입력·출력 사각형(화소, y 아래). 원근이 있으면 그 출력 사각형이 수평 보정의 입력입니다.
    double canvas_left = 0.0;
    double canvas_top = 0.0;
    double canvas_width = out.oriented_width;
    double canvas_height = out.oriented_height;
    Matrix to_source{1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0};
    const bool can_resample = out.oriented_width > 1U && out.oriented_height > 1U;
    if (can_resample && perspective_changes_geometry(parameters.perspective)) {
        // 그릴 수 없는 값이면(모서리가 카메라 뒤) 그림을 그대로 둡니다 — macOS 와 같습니다.
        if (const auto mapping = make_perspective_mapping(
                parameters.perspective, canvas_width, canvas_height)) {
            canvas_left = mapping->output_left;
            canvas_top = mapping->output_top;
            canvas_width = mapping->output_width;
            canvas_height = mapping->output_height;
            to_source = mapping->inverse;
            out.resample = true;
            out.leaves_uncovered = perspective_leaves_uncovered_area(parameters.perspective);
        }
    }
    double theta = 0.0;
    double base_width = canvas_width;
    double base_height = canvas_height;
    if (can_resample && std::abs(parameters.straighten_angle) > straighten_threshold) {
        // 중심으로 돌린 그림에서 같은 종횡비로 남는 가장 큰 사각형을 정수 화소로 줄입니다.
        theta = parameters.straighten_angle * 3.14159265358979323846 / 180.0;
        const double cosine = std::abs(std::cos(theta));
        const double sine = std::abs(std::sin(theta));
        const double kept_height = std::min(
            canvas_width * canvas_height / ((canvas_width * cosine) + (canvas_height * sine)),
            canvas_height * canvas_height / ((canvas_width * sine) + (canvas_height * cosine)));
        base_width = std::max(1.0, std::floor(canvas_width / canvas_height * kept_height));
        base_height = std::max(1.0, std::floor(kept_height));
        out.resample = true;
    }
    if (!(base_width >= 1.0) || !(base_height >= 1.0)) {
        return false;
    }
    out.base_width = static_cast<std::uint32_t>(base_width);
    out.base_height = static_cast<std::uint32_t>(base_height);
    if (out.resample) {
        // 출력 중심 기준 좌표 → 캔버스 좌표(양수 각도 = 그림이 시계방향으로 돕니다) → 원본 중심 기준 좌표.
        const Matrix to_canvas{
            std::cos(theta), std::sin(theta), canvas_left + (canvas_width * 0.5),
            -std::sin(theta), std::cos(theta), canvas_top + (canvas_height * 0.5),
            0.0, 0.0, 1.0};
        const Matrix center{
            1.0, 0.0, -0.5 * out.oriented_width,
            0.0, 1.0, -0.5 * out.oriented_height,
            0.0, 0.0, 1.0};
        out.matrix = multiply(center, multiply(to_source, to_canvas));
        out.subsamples = resample_subsamples(out.matrix, base_width, base_height);
    }
    out.output_width = out.base_width;
    out.output_height = out.base_height;
    if (!parameters.has_crop) {
        return true;
    }
    // 저장된 자르기는 y 위쪽이 양수인 정규 좌표입니다. 화소 경계로 넓혀 자릅니다 — macOS
    // `ImageTransformStage.cropPixels` 와 같은 식입니다. 뒤집기·회전으로 다시 쓴 자르기는 화소 경계에서
    // 부동소수점 오차만큼 벗어나므로, 경계에 아주 가까운 값은 경계로 봅니다.
    constexpr double slack = 1.0e-6;
    const auto left = static_cast<std::uint32_t>(std::floor((parameters.crop.x * base_width) + slack));
    const auto right = static_cast<std::uint32_t>(std::ceil(std::max(
        0.0, ((parameters.crop.x + parameters.crop.width) * base_width) - slack)));
    const auto top = static_cast<std::uint32_t>(std::floor(
        (std::max(0.0, 1.0 - parameters.crop.y - parameters.crop.height) * base_height) + slack));
    const auto bottom = static_cast<std::uint32_t>(std::ceil(std::max(
        0.0, ((1.0 - parameters.crop.y) * base_height) - slack)));
    out.crop_left = std::min(left, out.base_width - 1U);
    out.crop_top = std::min(top, out.base_height - 1U);
    out.output_width = std::clamp(right, out.crop_left + 1U, out.base_width) - out.crop_left;
    out.output_height = std::clamp(bottom, out.crop_top + 1U, out.base_height) - out.crop_top;
    return true;
}

bool valid_image_transform_parameters(
    const ImageTransformParameters& parameters) noexcept {
    const bool valid_rotation =
        parameters.rotation == ImageRotation::degrees_0 ||
        parameters.rotation == ImageRotation::degrees_90 ||
        parameters.rotation == ImageRotation::degrees_180 ||
        parameters.rotation == ImageRotation::degrees_270;
    if (!valid_rotation || !std::isfinite(parameters.straighten_angle) ||
        parameters.straighten_angle < -45.0 ||
        parameters.straighten_angle > 45.0) {
        return false;
    }
    if (parameters.perspective.active && !valid_perspective_parameters(parameters.perspective)) {
        return false;
    }
    if (!parameters.has_crop) {
        return true;
    }
    return std::isfinite(parameters.crop.x) &&
           std::isfinite(parameters.crop.y) &&
           std::isfinite(parameters.crop.width) &&
           std::isfinite(parameters.crop.height) &&
           parameters.crop.x >= 0.0 && parameters.crop.y >= 0.0 &&
           parameters.crop.width > 0.0 && parameters.crop.height > 0.0 &&
           parameters.crop.x + parameters.crop.width <= 1.0 &&
           parameters.crop.y + parameters.crop.height <= 1.0;
}

ImageTransformResult apply_image_transform(
    WorkingImage image,
    const ImageTransformParameters& parameters) noexcept {
    ImageTransformResult result{};
    if (!valid_image_transform_parameters(parameters)) {
        negaflow::core::PixelBuffer{}.swap(image.pixels);
        result.status = ImageTransformStatus::invalid_parameter;
        return result;
    }
    if (image.width == 0U || image.height == 0U || image.stride_pixels < image.width ||
        image.pixels.size() < static_cast<std::size_t>(image.stride_pixels) * image.height) {
        negaflow::core::PixelBuffer{}.swap(image.pixels);
        result.status = ImageTransformStatus::invalid_image;
        return result;
    }
    if (parameters.rotation == ImageRotation::degrees_0 && !parameters.flip_horizontal &&
        !parameters.flip_vertical && !parameters.has_crop &&
        std::abs(parameters.straighten_angle) <= straighten_threshold &&
        !perspective_changes_geometry(parameters.perspective)) {
        result.status = ImageTransformStatus::ok;
        result.image = std::move(image);
        return result;
    }
    ImageTransformGather gather{};
    if (!plan_image_transform_gather(parameters, image.width, image.height, gather)) {
        negaflow::core::PixelBuffer{}.swap(image.pixels);
        result.status = ImageTransformStatus::invalid_parameter;
        return result;
    }
    result = apply_image_transform_gather(image, gather);
    negaflow::core::PixelBuffer{}.swap(image.pixels);
    return result;
}

const char* image_transform_status_name(
    const ImageTransformStatus status) noexcept {
    switch (status) {
        case ImageTransformStatus::ok: return "ok";
        case ImageTransformStatus::invalid_parameter: return "invalid_parameter";
        case ImageTransformStatus::invalid_image: return "invalid_image";
        case ImageTransformStatus::allocation_failed: return "allocation_failed";
    }
    return "unknown_status";
}

} // namespace negaflow::imaging
