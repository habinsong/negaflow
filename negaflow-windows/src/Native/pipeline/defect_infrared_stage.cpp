#include "negaflow/pipeline/defect_infrared_stage.h"

#include "defect_patch_quantization.h"
#include "negaflow/core/float4.h"
#include "negaflow/core/parallel_rows.h"
#include "negaflow/core/pixel.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <new>
#include <utility>
#include <vector>

namespace negaflow::pipeline {
namespace {

using negaflow::core::Rgba32F;
using negaflow::imaging::WorkingImage;

void discard_pixels(WorkingImage& image) noexcept {
    negaflow::core::PixelBuffer{}.swap(image.pixels);
}

[[nodiscard]] bool valid_image_layout(const WorkingImage& image) noexcept {
    if (image.width == 0U || image.height == 0U ||
        image.stride_pixels < image.width) {
        return false;
    }
    const std::size_t height_minus_one = image.height - 1U;
    return height_minus_one == 0U ||
           image.stride_pixels <=
               (std::numeric_limits<std::size_t>::max() - image.width) /
                   height_minus_one
        ? image.pixels.size() >=
              height_minus_one * image.stride_pixels + image.width
        : false;
}

[[nodiscard]] bool valid_byte_layout(
    const std::span<const std::uint8_t> bytes,
    const std::size_t stride,
    const std::size_t row_bytes,
    const std::uint32_t height) noexcept {
    if (height == 0U || stride < row_bytes) {
        return false;
    }
    const std::size_t height_minus_one = height - 1U;
    if (height_minus_one != 0U &&
        stride > (std::numeric_limits<std::size_t>::max() - row_bytes) /
                     height_minus_one) {
        return false;
    }
    return bytes.size() == height_minus_one * stride + row_bytes;
}

[[nodiscard]] bool valid_edit(
    const DefectInfraredEdit& edit,
    const WorkingImage& image) noexcept {
    if (edit.width == 0U || edit.height == 0U ||
        edit.roi_x > image.width || edit.width > image.width - edit.roi_x ||
        edit.roi_y > image.height || edit.height > image.height - edit.roi_y ||
        !valid_byte_layout(
            edit.core_mask,
            edit.core_mask_stride_bytes,
            edit.width,
            edit.height)) {
        return false;
    }
    if (edit.attenuation_r16.empty()) {
        return edit.attenuation_stride_bytes == 0U;
    }
    if (edit.width > std::numeric_limits<std::size_t>::max() / 2U) {
        return false;
    }
    return valid_byte_layout(
        edit.attenuation_r16,
        edit.attenuation_stride_bytes,
        static_cast<std::size_t>(edit.width) * 2U,
        edit.height);
}

struct CorrectionBounds final {
    bool has_pixels{false};
    std::uint32_t left{0U};
    std::uint32_t top{0U};
    std::uint32_t right{0U};
    std::uint32_t bottom{0U};

    void include(const std::uint32_t x, const std::uint32_t y) noexcept {
        if (!has_pixels) {
            has_pixels = true;
            left = x;
            top = y;
            right = x + 1U;
            bottom = y + 1U;
            return;
        }
        left = std::min(left, x);
        top = std::min(top, y);
        right = std::max(right, x + 1U);
        bottom = std::max(bottom, y + 1U);
    }
};

struct InfraredPatch final {
    std::vector<std::uint16_t> rgb16{};
    std::uint32_t image_left{0U};
    std::uint32_t image_top{0U};
    std::uint32_t width{0U};
    std::uint32_t height{0U};
};

[[nodiscard]] float safe_restore(
    const float source,
    const double divisor) noexcept {
    const double restored = static_cast<double>(source) / divisor;
    if (!std::isfinite(restored)) {
        return source > 0.0F ? 1.0F : 0.0F;
    }
    return static_cast<float>(std::clamp(restored, 0.0, 1.0));
}

// 조각이 놓인 자리만 가리킵니다. 유한값 검사는 원본에서 바로 합니다.
[[nodiscard]] negaflow::core::ConstImageView region_view(
    const WorkingImage& image,
    const std::size_t left,
    const std::size_t top,
    const std::uint32_t width,
    const std::uint32_t height) noexcept {
    const std::size_t offset = top * image.stride_pixels + left;
    return {
        image.pixels.data() + offset,
        image.pixels.size() - offset,
        width,
        height,
        image.stride_pixels,
    };
}

[[nodiscard]] WorkingImage copy_region(
    const WorkingImage& image,
    const std::size_t left,
    const std::size_t top,
    const std::uint32_t width,
    const std::uint32_t height) {
    WorkingImage region{};
    region.width = width;
    region.height = height;
    region.stride_pixels = width;
    region.pixels.resize(static_cast<std::size_t>(width) * height);
    for (std::uint32_t y = 0U; y < height; ++y) {
        std::copy_n(
            image.pixels.data() + (top + y) * image.stride_pixels + left,
            width,
            region.pixels.data() + static_cast<std::size_t>(y) * width);
    }
    return region;
}

[[nodiscard]] std::uint16_t attenuation_at(
    const DefectInfraredEdit& edit,
    const std::uint32_t x,
    const std::uint32_t y) noexcept {
    const std::size_t offset =
        static_cast<std::size_t>(y) * edit.attenuation_stride_bytes +
        static_cast<std::size_t>(x) * 2U;
    return static_cast<std::uint16_t>(
        static_cast<std::uint16_t>(edit.attenuation_r16[offset]) |
        static_cast<std::uint16_t>(
            static_cast<std::uint16_t>(edit.attenuation_r16[offset + 1U]) << 8U));
}

// 덩어리 하나를 고쳐 패치로 만듭니다. 원본 화상은 **읽기만** 합니다 - 패치는 모든 덩어리를
// 만든 뒤 차례대로 합성하므로, 덩어리끼리는 서로의 결과를 보지 않습니다. 그래서 덩어리를
// 나눠 동시에 만들어도 한 줄로 만든 것과 값이 같습니다.
struct ClusterOutcome final {
    DefectInfraredStageStatus status{DefectInfraredStageStatus::ok};
    negaflow::imaging::DefectComponentRepairStatus repair_status{};
    bool repaired{false};
    bool has_patch{false};
    std::size_t attenuated_pixels{0U};
    std::size_t repaired_pixels{0U};
    InfraredPatch patch{};
};

[[nodiscard]] ClusterOutcome repair_cluster(
    const WorkingImage& image,
    const DefectInfraredEdit& edit) noexcept {
    ClusterOutcome outcome{};
    try {
        const std::uint32_t image_top =
            image.height - edit.roi_y - edit.height;
        if (negaflow::core::validate_finite_pixels(region_view(
                image, edit.roi_x, image_top, edit.width, edit.height)) !=
            negaflow::core::KernelStatus::ok) {
            outcome.status = DefectInfraredStageStatus::kernel_failed;
            return outcome;
        }
        // 고칠 화소를 먼저 훑습니다. 고칠 것이 없는 조각은 화소를 옮기지 않고 끝납니다.
        CorrectionBounds bounds{};
        bool has_core = false;
        const bool has_attenuation = !edit.attenuation_r16.empty();
        if (has_attenuation) {
            for (std::uint32_t y = 0U; y < edit.height; ++y) {
                for (std::uint32_t x = 0U; x < edit.width; ++x) {
                    if (attenuation_at(edit, x, y) != 0U) {
                        bounds.include(x, y);
                    }
                }
            }
        }
        for (std::uint32_t y = 0U; y < edit.height; ++y) {
            const std::size_t row =
                static_cast<std::size_t>(y) * edit.core_mask_stride_bytes;
            for (std::uint32_t x = 0U; x < edit.width; ++x) {
                if (edit.core_mask[row + x] > 8U) {
                    has_core = true;
                    bounds.include(x, y);
                }
            }
        }
        if (!bounds.has_pixels) {
            return outcome;
        }
        // 수리는 조각 전체를 봅니다(먼 자리의 질감과 조각 가장자리를 씁니다). 감쇠만 되돌리는 조각은
        // 패치가 될 자리만 옮깁니다.
        const std::uint32_t origin_x = has_core ? 0U : bounds.left;
        const std::uint32_t origin_y = has_core ? 0U : bounds.top;
        WorkingImage roi = copy_region(
            image,
            static_cast<std::size_t>(edit.roi_x) + origin_x,
            static_cast<std::size_t>(image_top) + origin_y,
            has_core ? edit.width : bounds.right - bounds.left,
            has_core ? edit.height : bounds.bottom - bounds.top);
        if (has_attenuation) {
            for (std::uint32_t y = bounds.top; y < bounds.bottom; ++y) {
                Rgba32F* const pixel_row = roi.pixels.data() +
                    static_cast<std::size_t>(y - origin_y) * roi.stride_pixels;
                for (std::uint32_t x = bounds.left; x < bounds.right; ++x) {
                    const std::uint16_t attenuation = attenuation_at(edit, x, y);
                    if (attenuation == 0U) {
                        continue;
                    }
                    const double transmittance = std::max(
                        1.0 - static_cast<double>(attenuation) / 65535.0,
                        0.5);
                    Rgba32F& pixel = pixel_row[x - origin_x];
                    pixel.red = safe_restore(pixel.red, transmittance);
                    pixel.green = safe_restore(pixel.green, transmittance);
                    pixel.blue = safe_restore(pixel.blue, transmittance);
                    ++outcome.attenuated_pixels;
                }
            }
        }
        if (has_core) {
            auto repaired = negaflow::imaging::repair_defect_components(
                std::move(roi),
                edit.core_mask,
                edit.core_mask_stride_bytes,
                {});
            outcome.repaired = true;
            outcome.repair_status = repaired.status;
            if (repaired.status !=
                negaflow::imaging::DefectComponentRepairStatus::ok) {
                outcome.status = DefectInfraredStageStatus::repair_failed;
                return outcome;
            }
            outcome.repaired_pixels = repaired.info.repaired_pixels;
            roi = std::move(repaired.image);
        }

        InfraredPatch& patch = outcome.patch;
        patch.image_left = edit.roi_x + bounds.left;
        patch.image_top = image_top + bounds.top;
        patch.width = bounds.right - bounds.left;
        patch.height = bounds.bottom - bounds.top;
        if (patch.width > std::numeric_limits<std::size_t>::max() /
                              patch.height) {
            outcome.status = DefectInfraredStageStatus::allocation_failed;
            return outcome;
        }
        const std::size_t patch_pixels =
            static_cast<std::size_t>(patch.width) * patch.height;
        if (patch_pixels > std::numeric_limits<std::size_t>::max() /
                               (3U * sizeof(std::uint16_t))) {
            outcome.status = DefectInfraredStageStatus::allocation_failed;
            return outcome;
        }
        patch.rgb16.resize(patch_pixels * 3U);
        for (std::uint32_t y = 0U; y < patch.height; ++y) {
            const Rgba32F* const source = roi.pixels.data() +
                static_cast<std::size_t>(bounds.top - origin_y + y) * roi.stride_pixels +
                (bounds.left - origin_x);
            std::uint16_t* const destination = patch.rgb16.data() +
                static_cast<std::size_t>(y) * patch.width * 3U;
            for (std::uint32_t x = 0U; x < patch.width; ++x) {
                destination[static_cast<std::size_t>(x) * 3U] =
                    defect_patch_detail::encode_linear16(source[x].red);
                destination[static_cast<std::size_t>(x) * 3U + 1U] =
                    defect_patch_detail::encode_linear16(source[x].green);
                destination[static_cast<std::size_t>(x) * 3U + 2U] =
                    defect_patch_detail::encode_linear16(source[x].blue);
            }
        }
        outcome.has_patch = true;
        return outcome;
    } catch (...) {
        outcome.status = DefectInfraredStageStatus::allocation_failed;
        return outcome;
    }
}

}  // namespace

DefectInfraredStageResult apply_defect_infrared_edit(
    WorkingImage image,
    const DefectInfraredEdit& edit) noexcept {
    DefectInfraredItem item{};
    item.enabled = edit.enabled;
    item.strength = edit.strength;
    try {
        item.clusters.push_back(edit);
    } catch (...) {
        DefectInfraredStageResult result{};
        result.status = DefectInfraredStageStatus::allocation_failed;
        return result;
    }
    return apply_defect_infrared_item(std::move(image), item);
}

DefectInfraredStageResult apply_defect_infrared_item(
    WorkingImage image,
    const DefectInfraredItem& item) noexcept {
    DefectInfraredStageResult result{};
    result.image = std::move(image);
    if (!valid_image_layout(result.image) || item.clusters.empty() ||
        !std::isfinite(item.strength) || item.strength < 0.0 ||
        item.strength > 1.0 ||
        !std::all_of(
            item.clusters.begin(),
            item.clusters.end(),
            [&result](const DefectInfraredEdit& edit) {
                return valid_edit(edit, result.image);
            })) {
        discard_pixels(result.image);
        return result;
    }
    if (!item.enabled || item.strength <= 1.0e-3) {
        result.status = DefectInfraredStageStatus::ok;
        return result;
    }

    try {
        // 덩어리마다 따로 고칩니다(`repair_cluster`). 먼지 한 장에 덩어리가 수십~수백 개라
        // 한 줄로 돌면 IR 편집 하나가 70~200 ms 였습니다. 결과는 차례대로 모아 첫 실패와
        // 합산 수치, 합성 순서를 한 줄로 돌 때와 같게 둡니다.
        const std::size_t cluster_count = item.clusters.size();
        if (cluster_count > std::numeric_limits<std::uint32_t>::max()) {
            result.status = DefectInfraredStageStatus::allocation_failed;
            discard_pixels(result.image);
            return result;
        }
        std::vector<ClusterOutcome> outcomes(cluster_count);
        std::uint64_t work_units = 0U;
        for (const DefectInfraredEdit& edit : item.clusters) {
            // 덩어리 수리는 화소마다 sRGB 왕복과 구조 탐색을 하므로 화소 수에 무게를 둡니다.
            work_units += static_cast<std::uint64_t>(edit.width) * edit.height * 64U;
        }
        const WorkingImage& source_image = result.image;
        negaflow::core::for_each_row_block(
            static_cast<std::uint32_t>(cluster_count),
            work_units,
            [&](const std::uint32_t first, const std::uint32_t count) noexcept {
                for (std::uint32_t index = first; index < first + count; ++index) {
                    outcomes[index] = repair_cluster(source_image, item.clusters[index]);
                }
            });
        for (const ClusterOutcome& outcome : outcomes) {
            result.info.attenuated_pixels += outcome.attenuated_pixels;
            if (outcome.repaired) {
                result.info.repair_status = outcome.repair_status;
                result.info.repaired_pixels += outcome.repaired_pixels;
            }
            if (outcome.status != DefectInfraredStageStatus::ok) {
                result.status = outcome.status;
                discard_pixels(result.image);
                return result;
            }
        }

        const float strength =
            defect_patch_detail::composited_patch_strength(item.strength);
        std::uint64_t composited_pixels = 0U;
        for (const ClusterOutcome& outcome : outcomes) {
            if (outcome.has_patch) {
                composited_pixels += static_cast<std::uint64_t>(outcome.patch.width) *
                    outcome.patch.height;
            }
        }
        // 패치끼리 겹칩니다. 행 묶음마다 모든 패치를 차례대로 얹으므로 화소마다 얹는 순서는 한 줄로
        // 돌 때와 같습니다.
        Rgba32F* const image_pixels = result.image.pixels.data();
        const std::size_t image_stride = result.image.stride_pixels;
        negaflow::core::for_each_row_block(
            result.image.height,
            composited_pixels * sizeof(Rgba32F),
            [&](const std::uint32_t first_row, const std::uint32_t row_count) noexcept {
                const std::uint32_t last_row = first_row + row_count;
                const negaflow::core::Float4 scale = negaflow::core::splat4(65'535.0F);
                const negaflow::core::Float4 amount = negaflow::core::splat4(strength);
                for (const ClusterOutcome& outcome : outcomes) {
                    if (!outcome.has_patch) {
                        continue;
                    }
                    const InfraredPatch& patch = outcome.patch;
                    const std::uint32_t top = std::max(first_row, patch.image_top);
                    const std::uint32_t bottom =
                        std::min(last_row, patch.image_top + patch.height);
                    for (std::uint32_t y = top; y < bottom; ++y) {
                        const std::uint16_t* source = patch.rgb16.data() +
                            static_cast<std::size_t>(y - patch.image_top) * patch.width * 3U;
                        Rgba32F* destination = image_pixels +
                            static_cast<std::size_t>(y) * image_stride + patch.image_left;
                        for (std::uint32_t x = 0U; x < patch.width;
                             ++x, source += 3U, ++destination) {
                            const Rgba32F stored{
                                static_cast<float>(source[0]),
                                static_cast<float>(source[1]),
                                static_cast<float>(source[2]),
                                0.0F,
                            };
                            const negaflow::core::Float4 below =
                                negaflow::core::load4(*destination);
                            const negaflow::core::Float4 patched =
                                negaflow::core::load4(stored) / scale;
                            negaflow::core::store_rgb4(
                                *destination,
                                negaflow::core::clamp_unit4(
                                    below + (patched - below) * amount));
                        }
                    }
                }
            });
        result.info.applied = result.info.attenuated_pixels != 0U ||
                              result.info.repaired_pixels != 0U;
        result.status = DefectInfraredStageStatus::ok;
        return result;
    } catch (const std::bad_alloc&) {
        result.status = DefectInfraredStageStatus::allocation_failed;
        discard_pixels(result.image);
        return result;
    } catch (...) {
        result.status = DefectInfraredStageStatus::allocation_failed;
        discard_pixels(result.image);
        return result;
    }
}

const char* defect_infrared_stage_status_name(
    const DefectInfraredStageResult& result) noexcept {
    switch (result.status) {
        case DefectInfraredStageStatus::ok:
            return "ok";
        case DefectInfraredStageStatus::invalid_argument:
            return "invalid_argument";
        case DefectInfraredStageStatus::kernel_failed:
            return "kernel_failed";
        case DefectInfraredStageStatus::repair_failed:
            return negaflow::imaging::defect_component_repair_status_name(
                result.info.repair_status);
        case DefectInfraredStageStatus::allocation_failed:
            return "allocation_failed";
    }
    return "unknown";
}

}  // namespace negaflow::pipeline
