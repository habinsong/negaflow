#pragma once

#include "negaflow/pipeline/develop_export.h"

#include "export/support/preview_proxy.h"
#include "export/support/progress.h"
#include "negaflow/imaging/manual_negative_developer.h"
#include "negaflow/imaging/scanner_to_working.h"

#include <optional>

namespace negaflow::pipeline::develop_export_detail {

// 자동·프리셋·수동 베이스와 음성 반전. 양화는 화상을 그대로 넘긴다.
struct InvertStageOutput final {
    negaflow::imaging::WorkingImage image{};
    negaflow::imaging::ManualNegativeDevelopParameters negative{};
    DevelopBaseSource base_source{DevelopBaseSource::manual};
    negaflow::imaging::ManualNegativeDevelopInfo developed_info{};
    std::optional<negaflow::imaging::FilmBaseMeasurementMethod> measurement_method{};
    std::optional<negaflow::imaging::FilmBaseMeasurementDiagnostics> diagnostics{};
    std::array<float, 3> reference_base{};
    // `request.measure_range_shape` 의 결과. 측정이 안 성립했거나 요청하지 않았으면 비어 있다.
    std::optional<std::array<float, 3>> range_shape{};
    // 크롭한 사진 영역(변형 전 원본 정규 좌표)입니다. 반전·장면 보정·타깃·톤 측정이 이 안을
    // 잽니다. 크롭·수평 보정이 없으면 비어 있고 측정은 예전과 같습니다.
    std::optional<negaflow::imaging::AnalysisRegion> analysis_region{};
    bool negative_source{false};
    bool positive{false};
};

// 수동 값이 아니라 화상에서 베이스를 재는 요청인지.
[[nodiscard]] inline bool measures_negative_base(const DevelopExportRequest& request) noexcept {
    return request.film_polarity == FilmPolarity::negative &&
        (request.base_estimation_mode == NegativeBaseEstimationMode::auto_estimate ||
         request.base_estimation_mode == NegativeBaseEstimationMode::preset);
}

// 프록시 축소 전에 원본에서 베이스를 풉니다. macOS 추정은 표시 프록시와 별개입니다.
[[nodiscard]] std::optional<DevelopExportOutcome> resolve_negative_base(
    const DevelopExportRequest& request,
    const negaflow::imaging::WorkingImage& image,
    PreviewProxyHint& hint) noexcept;

[[nodiscard]] std::optional<DevelopExportOutcome> invert_source(
    const DevelopExportRequest& request,
    RunTracker& tracker,
    negaflow::imaging::WorkingImage decoded,
    InvertStageOutput& out,
    const PreviewProxyHint* hint = nullptr,
    const std::optional<std::array<float, 3>>& input_gamma_reference = std::nullopt) noexcept;

}  // namespace negaflow::pipeline::develop_export_detail
