#include "finish.h"

#include "export/support/outcome.h"

#include "negaflow/core/cancel_flag.h"
#include "negaflow/core/pixel.h"
#include "negaflow/imaging/working_image_resample.h"
#include "negaflow/pipeline/gpu_accelerator.h"

#include <algorithm>
#include <cmath>
#include <utility>

namespace negaflow::pipeline::develop_export_detail {
namespace {

[[nodiscard]] bool texture_stage_is_identity(
    const negaflow::imaging::TextureStageParameters& parameters) noexcept {
    const float threshold = negaflow::imaging::texture_stage_identity_threshold;
    return parameters.sharpness <= threshold && parameters.grain <= threshold &&
        std::abs(parameters.clarity) <= threshold && parameters.halation <= threshold &&
        std::abs(parameters.vignette) <= threshold && parameters.target_clarity <= threshold;
}

[[nodiscard]] bool image_transform_is_identity(
    const negaflow::imaging::ImageTransformParameters& parameters) noexcept {
    return parameters.rotation == negaflow::imaging::ImageRotation::degrees_0 &&
        !parameters.flip_horizontal && !parameters.flip_vertical && !parameters.has_crop &&
        std::abs(parameters.straighten_angle) <= 1.0e-4 &&
        !negaflow::imaging::perspective_changes_geometry(parameters.perspective);
}

} // namespace

std::optional<DevelopExportOutcome> apply_finish_stages(
    const DevelopExportRequest& request,
    const DevelopRunControl& control,
    const PreviewTarget* const preview,
    const DetectTarget* const detect,
    RunTracker& tracker,
    const InvertStageOutput& invert,
    const negaflow::imaging::WorkingFilmLookInfo& film_look_info,
    negaflow::imaging::WorkingImage grain_image,
    FinishStageOutput& out) noexcept {
    const auto& negative = invert.negative;

    negaflow::imaging::TextureStageParameters texture_parameters = request.texture;
    if (request.develop_target == DevelopTarget::sp3000) {
        texture_parameters.target_clarity = negaflow::imaging::sp_target_local_contrast;
    }
    if (film_look_info.route ==
        negaflow::imaging::FilmLookRoute::digital_film_look) {
        texture_parameters.grain = 0.0F;
        texture_parameters.halation = 0.0F;
    }
    // 프리뷰에서만, 그리고 **뒤에 아무 단계도 없을 때만** 기하 변환을 발행으로 미룹니다.
    // 샤픈이나 긴 변 캡이 걸려 있으면 순서가 달라져 다른 사진이 됩니다.
    // 기울이기는 원근 뒤에 한 번 더 읽는 이중선형이라 `plan_image_transform_gather` 가 거부합니다.
    // 원근만 있으면 미룹니다 — 예전에는 원근 하나로 상주 화상을 통째로 내려 CPU 로 와프·발행했습니다.
    negaflow::imaging::ImageTransformParameters preview_transform = request.image_transform;
    preview_transform.uncovered_fill = negaflow::imaging::UncoveredFill::white_without_coverage;
    const bool sharpen_identity =
        request.output_sharpening.strength <=
        negaflow::imaging::texture_stage_identity_threshold;
    const bool can_defer_transform =
        preview != nullptr && detect == nullptr && sharpen_identity &&
        !image_transform_is_identity(request.image_transform) &&
        negaflow::imaging::plan_image_transform_gather(
            preview_transform,
            grain_image.width,
            grain_image.height,
            out.deferred_transform);
    const bool denoise_identity =
        request.film_scan_denoise.strength <=
        negaflow::imaging::film_scan_denoise_identity_threshold;
    const float* const resident_pixels =
        reinterpret_cast<const float*>(grain_image.pixels.data());
    // 부분 대비(SP 기본 몫과 사용자 몫)는 화상이 GPU 에 머물러 있으면 거기서 겁니다 — CPU 질감
    // 단계로 가면 SP 프리뷰마다 화상을 통째로 내리고 발행까지 CPU 로 떨어집니다. 질감 단계에서
    // 부분 대비가 맨 앞이므로 그 앞 단계(디노이즈·닷지/번)가 없을 때만 순서가 같습니다. 건 몫은
    // 질감 매개변수에서 빼 CPU 질감 단계가 다시 걸지 않게 합니다. 걸지 못하면 가속기가 화상을
    // 내려 두므로 아래 CPU 사슬이 그대로 겁니다.
    bool clarity_on_gpu = false;
    if (denoise_identity && request.local_dodge_burn.adjustments.empty() &&
        negaflow::imaging::valid_texture_stage_parameters(texture_parameters)) {
        const float threshold = negaflow::imaging::texture_stage_identity_threshold;
        if (texture_parameters.target_clarity > threshold &&
            GpuAccelerator::shared().apply_resident_local_contrast(
                resident_pixels, grain_image.width, grain_image.height,
                texture_parameters.target_clarity)) {
            texture_parameters.target_clarity = 0.0F;
            clarity_on_gpu = true;
        }
        if (texture_parameters.target_clarity <= threshold &&
            std::abs(texture_parameters.clarity) > threshold &&
            GpuAccelerator::shared().apply_resident_local_contrast(
                resident_pixels, grain_image.width, grain_image.height,
                texture_parameters.clarity)) {
            texture_parameters.clarity = 0.0F;
            clarity_on_gpu = true;
        }
    }
    const bool monochrome =
        negative.film_type == negaflow::imaging::NegativeFilmType::black_and_white;
    const bool only_toning_left =
        denoise_identity &&
        request.local_dodge_burn.adjustments.empty() &&
        texture_stage_is_identity(texture_parameters) &&
        (image_transform_is_identity(request.image_transform) || can_defer_transform) &&
        !(preview == nullptr && detect == nullptr && request.output_long_edge != 0U) &&
        sharpen_identity;
    // 흑백 중성화·조색은 남은 일이 그것뿐일 때 GPU 에 머문 화상에 겁니다. 뒤에 CPU 단계가 남아 있으면
    // 아래 CPU 사슬이 걸어야 두 번 걸리지 않습니다.
    const auto bw_setup = negaflow::imaging::prepare_bw_toning(request.bw_toning);
    const bool bw_on_gpu = monochrome && only_toning_left &&
        GpuAccelerator::shared().apply_resident_bw_toning(
            resident_pixels, grain_image.width, grain_image.height, bw_setup);
    const bool identity_finish = only_toning_left && (!monochrome || bw_on_gpu);
    const bool resident = GpuAccelerator::shared().has_resident_image(
        resident_pixels, grain_image.width, grain_image.height);
    if (resident && identity_finish) {
        tracker.begin(
            DevelopExportStage::film_scan_denoise, cost_of(denoise_cost, false));
        tracker.finish();
        tracker.begin(
            DevelopExportStage::local_dodge_burn, cost_of(dodge_burn_cost, false));
        tracker.finish();
        tracker.begin(DevelopExportStage::texture, cost_of(texture_cost, false));
        tracker.finish();
        tracker.begin(
            DevelopExportStage::black_and_white, cost_of(black_and_white_cost, false));
        tracker.finish();
        tracker.begin(DevelopExportStage::image_transform, cost_of(transform_cost, false));
        tracker.finish();
        // **여기서만** 미룸을 확정합니다. 상주 갈래로 안 들어왔으면 아래 CPU 사슬이
        // 변환을 그대로 겁니다 — 그때 미룸 표시가 남아 있으면 발행이 **두 번** 겁니다.
        if (can_defer_transform) {
            out.transform_deferred = true;
            out.transform.applied = true;
            out.transform.resampled = false;
        }
        out.texture.clarity_applied = clarity_on_gpu;
        out.texture.applied = clarity_on_gpu;
        out.bw.neutralized = bw_on_gpu;
        out.bw.toned = bw_on_gpu && bw_setup.tone;
        out.sharpening.status = negaflow::imaging::TextureStageStatus::ok;
        out.sharpening.info.kernel_status = negaflow::core::KernelStatus::ok;
        out.sharpening.image = std::move(grain_image);
        return std::nullopt;
    }
    if (resident) {
        GpuAccelerator::shared().flush_resident();
    }

    tracker.begin(
        DevelopExportStage::film_scan_denoise,
        cost_of(denoise_cost, request.film_scan_denoise.strength > 0.0F));
    // **GPU 를 먼저 시도하고, 처리하지 못했으면 CPU 로 갑니다.**
    // CPU 판의 주석 원문 — *"On a 17 MP scan this stage was by far the most expensive
    // in the whole develop."* 그래서 프리뷰·검출에서 이것이 가장 크게 체감됩니다.
    // 내보내기도 같은 정책입니다 — 맥이 현상 미리보기와 같은 Metal 컨텍스트로 파일을
    // 내므로(`develop_export.cpp` 의 설명), 여기만 CPU 로 두면 갈래가 다시 갈립니다.
    const GpuUsePolicy gpu_policy = GpuUsePolicy::allowed;
    negaflow::imaging::FilmScanDenoiseResult film_scan_denoise{};
    const GpuDenoiseOutcome accelerated_denoise =
        GpuAccelerator::shared().apply_film_scan_denoise(
            gpu_policy, grain_image, request.film_scan_denoise);
    if (accelerated_denoise.handled) {
        film_scan_denoise.status = negaflow::imaging::FilmScanDenoiseStatus::ok;
        film_scan_denoise.info = accelerated_denoise.info;
        film_scan_denoise.image = std::move(grain_image);
    } else {
        film_scan_denoise = negaflow::imaging::apply_film_scan_denoise(
            std::move(grain_image),
            request.film_scan_denoise,
            negaflow::core::CancelFlag{control.cancel_flag});
    }
    if (film_scan_denoise.status ==
        negaflow::imaging::FilmScanDenoiseStatus::cancelled) {
        return cancelled_outcome(DevelopExportStage::film_scan_denoise);
    }
    if (film_scan_denoise.status !=
        negaflow::imaging::FilmScanDenoiseStatus::ok) {
        if (film_scan_denoise.status ==
            negaflow::imaging::FilmScanDenoiseStatus::kernel_failed) {
            return fail(
                DevelopExportStage::film_scan_denoise,
                negaflow::core::kernel_status_name(
                    film_scan_denoise.info.kernel_status));
        }
        return fail(
            DevelopExportStage::film_scan_denoise,
            negaflow::imaging::film_scan_denoise_status_name(
                film_scan_denoise.status));
    }

    tracker.finish();
    if (tracker.cancelled()) {
        return cancelled_outcome(DevelopExportStage::film_scan_denoise);
    }

    tracker.begin(
        DevelopExportStage::local_dodge_burn,
        cost_of(dodge_burn_cost, !request.local_dodge_burn.adjustments.empty()));
    auto local_dodge_burn = negaflow::imaging::apply_local_dodge_burn(
        std::move(film_scan_denoise.image),
        request.local_dodge_burn);
    if (local_dodge_burn.status !=
        negaflow::imaging::LocalDodgeBurnStatus::ok) {
        if (local_dodge_burn.status ==
            negaflow::imaging::LocalDodgeBurnStatus::kernel_failed) {
            return fail(
                DevelopExportStage::local_dodge_burn,
                negaflow::core::kernel_status_name(
                    local_dodge_burn.info.kernel_status));
        }
        return fail(
            DevelopExportStage::local_dodge_burn,
            negaflow::imaging::local_dodge_burn_status_name(
                local_dodge_burn.status));
    }

    tracker.finish();
    if (tracker.cancelled()) {
        return cancelled_outcome(DevelopExportStage::local_dodge_burn);
    }

    tracker.begin(DevelopExportStage::texture, cost_of(texture_cost, true));
    auto texture = negaflow::imaging::apply_texture_stage(
        std::move(local_dodge_burn.image),
        texture_parameters);
    if (texture.status != negaflow::imaging::TextureStageStatus::ok) {
        if (texture.status ==
            negaflow::imaging::TextureStageStatus::kernel_failed) {
            return fail(
                DevelopExportStage::texture,
                negaflow::core::kernel_status_name(texture.info.kernel_status));
        }
        return fail(
            DevelopExportStage::texture,
            negaflow::imaging::texture_stage_status_name(texture.status));
    }

    tracker.finish();
    if (tracker.cancelled()) {
        return cancelled_outcome(DevelopExportStage::texture);
    }

    tracker.begin(
        DevelopExportStage::black_and_white,
        cost_of(
            black_and_white_cost,
            negative.film_type ==
                negaflow::imaging::NegativeFilmType::black_and_white));
    auto black_and_white = negaflow::imaging::apply_bw_toning(
        std::move(texture.image),
        negative.film_type,
        request.bw_toning);
    if (black_and_white.status != negaflow::imaging::BwToningStatus::ok) {
        return fail(
            DevelopExportStage::black_and_white,
            negaflow::imaging::bw_toning_status_name(black_and_white.status));
    }

    tracker.finish();
    if (tracker.cancelled()) {
        return cancelled_outcome(DevelopExportStage::black_and_white);
    }

    tracker.begin(DevelopExportStage::image_transform, cost_of(transform_cost, true));
    // 프리뷰는 원근 보정의 빈 곳에 커버리지 0 을 싣습니다(표시는 지금처럼 흰색). 내보내기·검출은
    // 불투명한 흰색 그대로입니다 — 알파를 담는 형식에 구멍이 나지 않습니다.
    auto image_transform = negaflow::imaging::apply_image_transform(
        std::move(black_and_white.image),
        preview != nullptr ? preview_transform : request.image_transform);
    if (image_transform.status != negaflow::imaging::ImageTransformStatus::ok) {
        return fail(
            DevelopExportStage::image_transform,
            negaflow::imaging::image_transform_status_name(
                image_transform.status));
    }

    bool output_resized = false;
    negaflow::imaging::WorkingImage output_image = std::move(image_transform.image);
    // macOS applies the optional long-edge cap after all geometric recipe transforms,
    // before final output sharpening and encoding. It is an export-only operation:
    // preview and review masks retain their source-derived geometry.
    if (preview == nullptr && detect == nullptr && request.output_long_edge != 0U) {
        const std::uint32_t current_long_edge = std::max(
            output_image.width, output_image.height);
        if (current_long_edge > request.output_long_edge) {
            const double scale = static_cast<double>(request.output_long_edge) /
                static_cast<double>(current_long_edge);
            const std::uint32_t output_width = static_cast<std::uint32_t>(
                std::max(1LL, std::llround(static_cast<double>(output_image.width) * scale)));
            const std::uint32_t output_height = static_cast<std::uint32_t>(
                std::max(1LL, std::llround(static_cast<double>(output_image.height) * scale)));
            auto resampled = negaflow::imaging::resample_working_image_lanczos3(
                output_image, output_width, output_height);
            if (resampled.status != negaflow::imaging::WorkingImageResampleStatus::ok) {
                return fail(
                    DevelopExportStage::image_transform,
                    negaflow::imaging::working_image_resample_status_name(resampled.status));
            }
            output_image = std::move(resampled.image);
            output_resized = true;
        }
    }

    tracker.finish();
    if (tracker.cancelled()) {
        return cancelled_outcome(DevelopExportStage::image_transform);
    }

    negaflow::imaging::OutputSharpeningResult output_sharpening{};
    if (request.output_sharpening.strength >
        negaflow::imaging::texture_stage_identity_threshold) {
        tracker.begin(
            DevelopExportStage::output_sharpening,
            cost_of(output_sharpening_cost, true));
        output_sharpening = negaflow::imaging::apply_output_sharpening(
            std::move(output_image), request.output_sharpening);
        if (output_sharpening.status != negaflow::imaging::TextureStageStatus::ok) {
            return fail(
                DevelopExportStage::output_sharpening,
                negaflow::imaging::texture_stage_status_name(output_sharpening.status));
        }
        tracker.finish();
        if (tracker.cancelled()) {
            return cancelled_outcome(DevelopExportStage::output_sharpening);
        }
    } else {
        output_sharpening.status = negaflow::imaging::TextureStageStatus::ok;
        output_sharpening.image = std::move(output_image);
    }

    out.sharpening = std::move(output_sharpening);
    out.output_resized = output_resized;
    out.denoise = film_scan_denoise.info;
    out.dodge = local_dodge_burn.info;
    out.texture = texture.info;
    out.texture.clarity_applied = out.texture.clarity_applied || clarity_on_gpu;
    out.texture.applied = out.texture.applied || clarity_on_gpu;
    out.bw = black_and_white.info;
    out.transform = image_transform.info;
    return std::nullopt;
}

} // namespace negaflow::pipeline::develop_export_detail
