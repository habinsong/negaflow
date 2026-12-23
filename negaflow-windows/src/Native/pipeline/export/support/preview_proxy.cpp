#include "preview_proxy.h"

#include "export/stages/invert.h"
#include "export/support/outcome.h"
#include "export/support/preview_raw_store.h"

#include "negaflow/imaging/working_image_resample.h"

#include <algorithm>
#include <utility>

namespace negaflow::pipeline::develop_export_detail {
namespace {

// DevelopFrameRenderer.fullMaxDimension — 정착 슬롯 경계.
constexpr double full_max_dimension =
    static_cast<double>(preview_full_max_dimension);

// macOS `cachedPreviewRaw(for:maxDimension:)`:
//   maxDimension >= DevelopFrameRenderer.fullMaxDimension - 0.5 이면 정착 슬롯.
[[nodiscard]] bool is_settled_box(
    const std::uint32_t box_width,
    const std::uint32_t box_height) noexcept {
    const double long_edge = static_cast<double>(std::max(box_width, box_height));
    return long_edge + 0.5 >= full_max_dimension;
}

[[nodiscard]] bool recipe_blocks_proxy(const DevelopExportRequest& request) noexcept {
    // ABI v34 이하 호출자는 recipe fingerprint가 없어 안전하게 무효화할 수 없습니다.
    // v35는 ordered recipe SHA-256을 주므로 결함 제거 raw proxy도 정확히 재사용합니다.
    return !request.defect_recipe.order.empty() &&
        !request.defect_recipe_sha256.has_value();
}

[[nodiscard]] PreviewRawKey key_for(
    const DevelopExportRequest& request,
    const ObservedSource& observed) {
    PreviewRawKey key{};
    key.path = request.source;
    key.input_gamma = request.input_gamma;
    key.observation = observed.before.observation;
    key.base_mode = request.base_estimation_mode;
    key.film_type = request.negative.film_type;
    key.polarity = request.film_polarity;
    key.defect_recipe_sha256 = request.defect_recipe_sha256;
    key.has_preset = request.film_stock_preset.has_value() &&
        request.base_estimation_mode == NegativeBaseEstimationMode::preset;
    if (key.has_preset) {
        key.preset_dmin = request.film_stock_preset->dmin;
        key.preset_dmax = request.film_stock_preset->dmax_normalized;
        key.preset_light_gain = request.film_stock_preset->light_gain;
    }
    return key;
}

// 캐시된 화상을 호출자 버퍼로 옮깁니다. `invert_source` 가 제자리에서 고치므로 사본이
// 필요합니다. 복사가 실패해도(메모리 부족) 캐시 버퍼는 `shared_ptr` 이 지키고 있으므로
// 여기서 예외를 삼켜 "캐시 없음"으로 되돌리는 것이 안전합니다.
[[nodiscard]] bool copy_into(
    const PreviewRawImage& cached,
    const PreviewProxyHint& cached_hint,
    negaflow::imaging::WorkingImage& image,
    PreviewProxyHint& hint) noexcept {
    try {
        image = *cached;
    } catch (...) {
        return false;
    }
    hint = cached_hint;
    hint.image_is_proxy = true;
    return true;
}

[[nodiscard]] bool same_region(
    const std::optional<negaflow::imaging::AnalysisRegion>& left,
    const std::optional<negaflow::imaging::AnalysisRegion>& right) noexcept {
    if (left.has_value() != right.has_value()) {
        return false;
    }
    return !left.has_value() ||
        (left->left == right->left && left->top == right->top &&
         left->width == right->width && left->height == right->height);
}

// 캐시된 베이스가 지금 크롭의 바깥 띠에서 찾은 것인지 봅니다. 베이스를 풀 때 쓴 화상 크기로
// 다시 계산하므로 같은 크롭이면 값이 정확히 같습니다.
[[nodiscard]] bool base_fits_request(
    const DevelopExportRequest& request,
    const PreviewProxyHint& hint) noexcept {
    return !hint.has_base ||
        same_region(
            hint.base_region,
            negaflow::imaging::analysis_region_from_transform(
                request.image_transform, hint.base_image_width, hint.base_image_height));
}

// 크롭이 바뀌었으면 화상은 그대로 두고 베이스만 다시 풉니다. 정착본이 있으면 그것에서
// 풉니다 — 화소가 더 많고, 두 슬롯이 같은 베이스를 쓰게 됩니다. 푼 값은 슬롯에 남겨 다음
// 틱부터는 다시 풀지 않습니다(백그라운드 렌더는 슬롯을 바꾸지 않습니다).
[[nodiscard]] bool refresh_base_for_crop(
    const DevelopExportRequest& request,
    const PreviewRawKey& key,
    const PreviewRawImage& cached,
    PreviewProxyHint& cached_hint) noexcept {
    if (base_fits_request(request, cached_hint)) {
        return true;
    }
    PreviewRawImage source = cached;
    PreviewRawImage settled{};
    PreviewProxyHint settled_hint{};
    PreviewProxyHint fresh = cached_hint;
    if (preview_raw_take_settled(key, settled, settled_hint) && settled_hint.has_base &&
        base_fits_request(request, settled_hint)) {
        fresh = settled_hint;
    } else {
        if (settled != nullptr) {
            source = settled;
        }
        if (resolve_negative_base(request, *source, fresh).has_value()) {
            return false;
        }
    }
    if (request.retain_preview_raw) {
        preview_raw_update_base(key, fresh);
    }
    cached_hint = fresh;
    return true;
}

// 같은 사진의 첫 화면이 이미 푼 베이스를 정착이 이어 씁니다. 두 렌더 모두 줄이기 전의 같은
// 원본에서 베이스를 풀므로 값이 같습니다 — 키(파일 관측·감마·필름·결함 기록)와 원본 크기, 크롭
// 띠가 모두 같을 때만 씁니다. 실기에서 베이스 한 번이 28~196 ms 였고 사진마다 두 번 풀었습니다.
// macOS 는 프레임당 베이스 캐시가 하나라 처음부터 한 번입니다.
[[nodiscard]] bool take_known_base(
    const DevelopExportRequest& request,
    const PreviewRawKey& key,
    const negaflow::imaging::WorkingImage& raw,
    PreviewProxyHint& hint) noexcept {
    PreviewProxyHint known{};
    if (!preview_raw_take_base(key, known) || known.base_image_width != raw.width ||
        known.base_image_height != raw.height || !base_fits_request(request, known)) {
        return false;
    }
    hint = known;
    return true;
}

}  // namespace

bool preview_proxy_try_take(
    const DevelopExportRequest& request,
    const ObservedSource& observed,
    const PreviewTarget& preview,
    negaflow::imaging::WorkingImage& image,
    PreviewProxyHint& hint) noexcept {
    if (recipe_blocks_proxy(request) || preview.maximum_width == 0U ||
        preview.maximum_height == 0U) {
        return false;
    }

    PreviewRawKey key{};
    try {
        key = key_for(request, observed);
    } catch (...) {
        return false;
    }

    PreviewRawImage cached{};
    PreviewProxyHint cached_hint{};
    if (is_settled_box(preview.maximum_width, preview.maximum_height)) {
        return preview_raw_take_settled(key, cached, cached_hint) &&
            refresh_base_for_crop(request, key, cached, cached_hint) &&
            copy_into(cached, cached_hint, image, hint);
    }

    if (preview_raw_take_interactive(
            key, preview.maximum_width, preview.maximum_height, cached, cached_hint)) {
        return refresh_base_for_crop(request, key, cached, cached_hint) &&
            copy_into(cached, cached_hint, image, hint);
    }

    // macOS `DevelopFrameRenderer+Input.swift:51-52` 주석 원문:
    //   "요청 치수 캐시가 없어도 정착(풀) raw 프록시가 있으면 GPU 다운스케일로 파생한다.
    //    수십 MP 원본을 디스크에서 재디코딩(수백 ms)하는 대신 한 번의 Lanczos 축소로 끝난다."
    // `makeSnapshot` 의 `preloadedFullPreviewRaw` 자리입니다.
    if (!preview_raw_take_settled(key, cached, cached_hint) ||
        !refresh_base_for_crop(request, key, cached, cached_hint)) {
        return false;
    }

    std::uint32_t width = 0U;
    std::uint32_t height = 0U;
    preview_fit_size(
        cached->width,
        cached->height,
        preview.maximum_width,
        preview.maximum_height,
        width,
        height);
    if (width == 0U || height == 0U) {
        return false;
    }
    // macOS: `max(extent) <= proxyMaxDimension` 이면 정착본을 **그대로** 씁니다.
    if (width >= cached->width && height >= cached->height) {
        return copy_into(cached, cached_hint, image, hint);
    }

    PreviewRawImage derived{};
    try {
        auto resampled = negaflow::imaging::resample_working_image_lanczos3(
            *cached, width, height);
        if (resampled.status != negaflow::imaging::WorkingImageResampleStatus::ok) {
            return false;
        }
        derived = std::make_shared<const negaflow::imaging::WorkingImage>(
            std::move(resampled.image));
    } catch (...) {
        return false;
    }
    if (!copy_into(derived, cached_hint, image, hint)) {
        return false;
    }
    // macOS `applyPreviewRawCache` — 파생한 프록시도 인터랙티브 슬롯에 남깁니다.
    if (request.retain_preview_raw) {
        preview_raw_put_interactive(
            key, preview.maximum_width, preview.maximum_height, std::move(derived), hint);
    }
    return true;
}

[[nodiscard]] static std::optional<DevelopExportOutcome> materialize_from_raw(
    const DevelopExportRequest& request,
    const ObservedSource& observed,
    const PreviewTarget& preview,
    const negaflow::imaging::WorkingImage& raw,
    negaflow::imaging::WorkingImage& image,
    PreviewProxyHint& hint,
    const bool retain) noexcept {
    if (preview.maximum_width == 0U || preview.maximum_height == 0U) {
        return fail(DevelopExportStage::decode, "invalid_preview_target");
    }

    if (measures_negative_base(request)) {
        bool known = false;
        if (retain && !recipe_blocks_proxy(request)) {
            try {
                known = take_known_base(request, key_for(request, observed), raw, hint);
            } catch (...) {
            }
        }
        if (!known) {
            if (auto failed = resolve_negative_base(request, raw, hint)) {
                return failed;
            }
        }
    }

    std::uint32_t width = 0U;
    std::uint32_t height = 0U;
    preview_fit_size(
        raw.width,
        raw.height,
        preview.maximum_width,
        preview.maximum_height,
        width,
        height);
    if (width == 0U || height == 0U) {
        return fail(DevelopExportStage::decode, "empty_preview_source");
    }
    if (width < raw.width || height < raw.height) {
        // macOS DevelopFrameRenderer.displayProxy — CILanczosScaleTransform.
        auto resampled = negaflow::imaging::resample_working_image_lanczos3(
            raw,
            width,
            height);
        if (resampled.status != negaflow::imaging::WorkingImageResampleStatus::ok) {
            return fail(
                DevelopExportStage::decode,
                negaflow::imaging::working_image_resample_status_name(resampled.status));
        }
        image = std::move(resampled.image);
    } else if (&raw != &image) {
        try {
            image = raw;
        } catch (...) {
            return fail(DevelopExportStage::decode, "cleaned_raw_copy_failed");
        }
    }

    hint.image_is_proxy = true;
    hint.scene_memo = std::make_shared<SceneMeasurementMemo>();
    if (!retain || recipe_blocks_proxy(request) || !request.retain_preview_raw) {
        return std::nullopt;
    }

    try {
        const PreviewRawKey key = key_for(request, observed);
        PreviewRawImage stored =
            std::make_shared<const negaflow::imaging::WorkingImage>(image);
        if (is_settled_box(preview.maximum_width, preview.maximum_height)) {
            preview_raw_put_settled(key, std::move(stored), hint);
        } else {
            preview_raw_put_interactive(
                key,
                preview.maximum_width,
                preview.maximum_height,
                std::move(stored),
                hint);
        }
    } catch (...) {
        // 캐시에 못 남겨도 이번 렌더 결과는 이미 `image` 에 있습니다.
    }
    return std::nullopt;
}

std::optional<DevelopExportOutcome> preview_proxy_materialize(
    const DevelopExportRequest& request,
    const ObservedSource& observed,
    const PreviewTarget& preview,
    negaflow::imaging::WorkingImage& image,
    PreviewProxyHint& hint,
    const bool retain) noexcept {
    return materialize_from_raw(request, observed, preview, image, image, hint, retain);
}

std::optional<DevelopExportOutcome> preview_proxy_materialize_from_cleaned(
    const DevelopExportRequest& request,
    const ObservedSource& observed,
    const PreviewTarget& preview,
    const negaflow::imaging::WorkingImage& cleaned,
    negaflow::imaging::WorkingImage& image,
    PreviewProxyHint& hint) noexcept {
    return materialize_from_raw(request, observed, preview, cleaned, image, hint, true);
}

}  // namespace negaflow::pipeline::develop_export_detail
