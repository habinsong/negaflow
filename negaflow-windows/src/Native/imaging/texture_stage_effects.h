#pragma once

#include "texture_stage_math.h"

#include "negaflow/imaging/analysis_region.h"

#include <cstddef>
#include <optional>

namespace negaflow::imaging::texture_stage_detail {

// 텍스처 단계가 거는 효과입니다(선명도·부분 대비는 detail_enhancement.h). 거는 순서는 texture_stage.cpp 가 소유합니다.

// 언샤프 마스크입니다. `radius` 는 화소, `intensity` 는 0…1 입니다.
void apply_unsharp(
    WorkingImage& image,
    float radius,
    float intensity,
    std::size_t& scratch_peak_bytes);

// 필름면에 붙은 난수장(`grain_field.h`)의 그레인입니다. 절대 좌표의 함수이므로 행을 나눠 병렬로
// 돌려도 같은 그림이 나옵니다.
void apply_grain(WorkingImage& image, float strength) noexcept;

// 밝은 자리에서 번지는 붉은 헐레이션입니다. 번짐은 긴 변에 비례합니다.
void apply_halation(
    WorkingImage& image,
    float strength,
    std::size_t& scratch_peak_bytes);

// 비네트는 가장자리의 노출입니다. 음수면 가장자리를 밝힙니다. `region` 이 있으면 크롭이 남긴
// 영역의 중심에서 잽니다.
void apply_vignette(
    WorkingImage& image,
    float vignette,
    const std::optional<AnalysisRegion>& region) noexcept;

}  // namespace negaflow::imaging::texture_stage_detail
