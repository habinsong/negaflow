#include "negaflow/gpu/gpu_film_look_stage.h"

#include <new>

#include "negaflow/gpu/gpu_color_kernels.h"
#include "negaflow/gpu/gpu_device.h"
#include "negaflow/gpu/gpu_digital_film_color_preset.h"
#include "negaflow/gpu/gpu_digital_film_grain.h"
#include "negaflow/gpu/gpu_digital_halation.h"
#include "negaflow/gpu/gpu_film_emulation_acutance.h"
#include "negaflow/gpu/gpu_film_emulation_cube.h"
#include "negaflow/gpu/gpu_image_pool.h"
#include "negaflow/gpu/gpu_neighborhood.h"
#include "negaflow/gpu/gpu_working_image.h"

namespace negaflow::gpu {
namespace {

constexpr int scratch_first = GpuImagePool::scratch_first;

// 이 룩이 실제로 쓰는 풀 장수입니다. 헐레이션은 스크래치 넷, 색 프리셋은 둘, 아큐턴스는
// 하나를 핑퐁 두 장 뒤에 씁니다. 늘 여섯 장을 잡으면 3600 한 장에 쓰지 않는 텍스처가
// 138 MB 씩 VRAM 과 커밋에 남습니다.
[[nodiscard]] int color_pool_images(const imaging::DigitalFilmLookPlan& plan) noexcept {
    if (plan.halation_requested) {
        return GpuImagePool::size;
    }
    if (plan.preset != nullptr) {
        return scratch_first + 2;
    }
    return plan.acutance.applied ? scratch_first + 1 : scratch_first;
}

[[nodiscard]] int bw_pool_images(const imaging::DigitalBwFilmLookPlan& plan) noexcept {
    if (plan.halation_requested) {
        return GpuImagePool::size;
    }
    return plan.acutance.applied ? scratch_first + 1 : scratch_first;
}

// 원본이 호스트에 그대로 있습니다 — 핑퐁 두 칸을 마음대로 덮어도 됩니다.
constexpr int host_holds_original = -1;

// 다음 결과를 쓸 칸입니다. 상주 화상은 원본이 `origin` 칸에만 있으므로 그 칸을 끝까지 남깁니다 —
// 중간 단계가 실패하면 거기서 내려 CPU 로 갑니다. 세 번째 칸은 스크래치 `2`…`5` 가운데 단계 사이에
// 아무도 붙잡지 않는 `4` 입니다(헐레이션이 끝나면 비고, 아큐턴스는 `2`, 색 프리셋은 `2`·`3` 만 씁니다).
[[nodiscard]] int free_slot(const int read, const int origin) noexcept {
    for (const int slot : {0, 1}) {
        if (slot != read && slot != origin) {
            return slot;
        }
    }
    return scratch_first + 2;
}

} // namespace

struct GpuFilmLookStage::State final {
    GpuGaussianBlur gaussian{};
    GpuDigitalHalation halation{};
    GpuFilmEmulationCube cube{};
    GpuFilmEmulationAcutance acutance{};
    GpuDigitalFilmColorPreset preset{};
    GpuDigitalFilmGrain grain{};
    GpuDigitalBwFilm bw_emulsion{};
};

GpuFilmLookStage::~GpuFilmLookStage() {
    delete state_;
    state_ = nullptr;
}

GpuKernelStatus GpuFilmLookStage::create(
    const GpuDevice& device,
    GpuFilmLookStage& stage) noexcept {
    delete stage.state_;
    stage.state_ = nullptr;
    if (!device.is_usable()) {
        return GpuKernelStatus::device_unavailable;
    }
    auto* const state = new (std::nothrow) State{};
    if (state == nullptr) {
        return GpuKernelStatus::resource_creation_failed;
    }
    const bool made =
        GpuGaussianBlur::create(device, state->gaussian) == GpuKernelStatus::ok &&
        GpuDigitalHalation::create(device, state->halation) == GpuKernelStatus::ok &&
        GpuFilmEmulationCube::create(device, state->cube) == GpuKernelStatus::ok &&
        GpuFilmEmulationAcutance::create(device, state->acutance) == GpuKernelStatus::ok &&
        GpuDigitalFilmColorPreset::create(device, state->preset) == GpuKernelStatus::ok &&
        GpuDigitalFilmGrain::create(device, state->grain) == GpuKernelStatus::ok &&
        GpuDigitalBwFilm::create(device, state->bw_emulsion) == GpuKernelStatus::ok;
    if (!made) {
        delete state;
        return GpuKernelStatus::resource_creation_failed;
    }
    stage.state_ = state;
    return GpuKernelStatus::ok;
}

bool GpuFilmLookStage::run_color(
    const GpuDevice& device,
    GpuWorkingImage* const pool,
    int& read,
    const int origin,
    const imaging::DigitalFilmLookPlan& plan,
    imaging::DigitalFilmLookApplied& applied) const noexcept {
    if (plan.halation_requested) {
        const GpuDigitalHalation::Parameters parameters = GpuDigitalHalation::resolve(
            plan.halation_material, plan.halation_strength, pool[read].width(), pool[read].height());
        if (parameters.applied) {
            const int destination = free_slot(read, origin);
            if (state_->halation.dispatch(
                    device,
                    state_->gaussian,
                    pool[read],
                    &pool[scratch_first],
                    pool[destination],
                    parameters) != GpuKernelStatus::ok) {
                return false;
            }
            read = destination;
            applied.halation = true;
        }
    }

    if (plan.cube != nullptr) {
        const int destination = free_slot(read, origin);
        if (state_->cube.dispatch(device, pool[read], pool[destination], *plan.cube) !=
            GpuKernelStatus::ok) {
            return false;
        }
        read = destination;
        applied.color = true;
    }

    if (plan.acutance.applied) {
        const int destination = free_slot(read, origin);
        if (state_->acutance.dispatch(
                device,
                pool[read],
                &pool[scratch_first],
                pool[destination],
                plan.acutance) != GpuKernelStatus::ok) {
            return false;
        }
        read = destination;
        applied.acutance = true;
    }

    if (plan.preset != nullptr) {
        // 결과가 스크래치 두 칸 중 어디에 들어가는지는 프리셋이 무엇을 바꾸는지에
        // 따라 달라집니다. 그래서 어느 칸인지 돌려받아 그것을 다음 입력으로 씁니다.
        const GpuWorkingImage* preset_result = nullptr;
        if (state_->preset.dispatch(
                device,
                pool[read],
                &pool[scratch_first],
                preset_result,
                *plan.preset,
                plan.preset_strength) != GpuKernelStatus::ok ||
            preset_result == nullptr) {
            return false;
        }
        read = preset_result == &pool[scratch_first] ? scratch_first : scratch_first + 1;
        applied.preset = true;
    }

    if (plan.grain_requested) {
        const GpuDigitalFilmGrain::Parameters parameters =
            GpuDigitalFilmGrain::resolve(plan.grain, plan.grain_strength);
        if (parameters.applied) {
            // 색 프리셋 뒤에는 `read` 가 2 나 3 일 수 있습니다. 그레인은 스크래치를 쓰지
            // 않으므로 빈 핑퐁 칸이면 충돌이 없습니다.
            const int destination = free_slot(read, origin);
            if (state_->grain.dispatch(
                    device, pool[read], pool[destination], parameters) !=
                GpuKernelStatus::ok) {
                return false;
            }
            read = destination;
            applied.grain = true;
        }
    }
    return true;
}

GpuFilmLookResult GpuFilmLookStage::apply(
    const GpuDevice& device,
    GpuImagePool& pool_holder,
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const imaging::DigitalFilmLookPlan& plan) const noexcept {
    GpuFilmLookResult result{};
    if (state_ == nullptr || !device.is_usable() || pixels == nullptr ||
        width == 0U || height == 0U || stride_pixels < width ||
        !pool_holder.ensure(device, width, height, color_pool_images(plan))) {
        return result;
    }
    auto* const rgba = reinterpret_cast<core::Rgba32F*>(pixels);
    GpuWorkingImage* const pool = pool_holder.images();
    if (pool[0].upload_into(device, rgba, stride_pixels) != GpuImageStatus::ok) {
        return result;
    }
    int read = 0;
    if (!run_color(device, pool, read, host_holds_original, plan, result.applied) ||
        pool[read].download(device, rgba, stride_pixels) != GpuImageStatus::ok) {
        return result;
    }
    result.handled = true;
    return result;
}

GpuFilmLookResult GpuFilmLookStage::apply_resident(
    const GpuDevice& device,
    GpuImagePool& pool_holder,
    const std::uint32_t width,
    const std::uint32_t height,
    const int source_slot,
    const imaging::DigitalFilmLookPlan& plan) const noexcept {
    GpuFilmLookResult result{};
    if (state_ == nullptr || !device.is_usable() || source_slot < 0 || source_slot > 1 ||
        !pool_holder.ensure(device, width, height, GpuImagePool::size)) {
        return result;
    }
    int read = source_slot;
    result.handled = run_color(
        device, pool_holder.images(), read, source_slot, plan, result.applied);
    result.slot = read;
    return result;
}

bool GpuFilmLookStage::run_bw(
    const GpuDevice& device,
    GpuWorkingImage* const pool,
    int& read,
    const int origin,
    const imaging::DigitalBwFilmLookPlan& plan,
    imaging::DigitalBwFilmLookApplied& applied) const noexcept {
    if (plan.halation_requested) {
        const GpuDigitalHalation::Parameters parameters = GpuDigitalHalation::resolve(
            plan.halation_material, plan.halation_strength, pool[read].width(), pool[read].height());
        if (parameters.applied) {
            const int destination = free_slot(read, origin);
            if (state_->halation.dispatch(
                    device,
                    state_->gaussian,
                    pool[read],
                    &pool[scratch_first],
                    pool[destination],
                    parameters) != GpuKernelStatus::ok) {
                return false;
            }
            read = destination;
            applied.halation = true;
        }
    }

    if (plan.emulsion.active) {
        const int destination = free_slot(read, origin);
        GpuDigitalBwFilmSetup setup{};
        for (int index = 0; index < 3; ++index) {
            setup.weights[index] = plan.emulsion.weights[index];
        }
        setup.contrast = plan.emulsion.contrast;
        setup.toe = plan.emulsion.toe;
        setup.shoulder = plan.emulsion.shoulder;
        setup.deepen = plan.emulsion.deepen;
        setup.black = plan.emulsion.black;
        setup.white = plan.emulsion.white;
        setup.intensity = plan.emulsion.intensity;
        setup.active = plan.emulsion.active;
        if (state_->bw_emulsion.dispatch(device, pool[read], pool[destination], setup) !=
            GpuKernelStatus::ok) {
            return false;
        }
        read = destination;
        applied.emulsion = true;
    }

    if (plan.acutance.applied) {
        const int destination = free_slot(read, origin);
        if (state_->acutance.dispatch(
                device,
                pool[read],
                &pool[scratch_first],
                pool[destination],
                plan.acutance) != GpuKernelStatus::ok) {
            return false;
        }
        read = destination;
        applied.acutance = true;
    }

    if (plan.grain_requested) {
        const GpuDigitalFilmGrain::Parameters parameters =
            GpuDigitalFilmGrain::resolve(plan.grain, plan.grain_strength);
        if (parameters.applied) {
            const int destination = free_slot(read, origin);
            if (state_->grain.dispatch(
                    device, pool[read], pool[destination], parameters) !=
                GpuKernelStatus::ok) {
                return false;
            }
            read = destination;
            applied.grain = true;
        }
    }
    return true;
}

GpuFilmLookStage::BwResult GpuFilmLookStage::apply_bw(
    const GpuDevice& device,
    GpuImagePool& pool_holder,
    float* const pixels,
    const std::uint32_t width,
    const std::uint32_t height,
    const std::uint32_t stride_pixels,
    const imaging::DigitalBwFilmLookPlan& plan) const noexcept {
    BwResult result{};
    if (state_ == nullptr || !device.is_usable() || pixels == nullptr ||
        width == 0U || height == 0U || stride_pixels < width ||
        !pool_holder.ensure(device, width, height, bw_pool_images(plan))) {
        return result;
    }
    auto* const rgba = reinterpret_cast<core::Rgba32F*>(pixels);
    GpuWorkingImage* const pool = pool_holder.images();
    if (pool[0].upload_into(device, rgba, stride_pixels) != GpuImageStatus::ok) {
        return result;
    }
    int read = 0;
    if (!run_bw(device, pool, read, host_holds_original, plan, result.applied) ||
        pool[read].download(device, rgba, stride_pixels) != GpuImageStatus::ok) {
        return result;
    }
    result.handled = true;
    return result;
}

GpuFilmLookStage::BwResult GpuFilmLookStage::apply_bw_resident(
    const GpuDevice& device,
    GpuImagePool& pool_holder,
    const std::uint32_t width,
    const std::uint32_t height,
    const int source_slot,
    const imaging::DigitalBwFilmLookPlan& plan) const noexcept {
    BwResult result{};
    if (state_ == nullptr || !device.is_usable() || source_slot < 0 || source_slot > 1 ||
        !pool_holder.ensure(device, width, height, GpuImagePool::size)) {
        return result;
    }
    int read = source_slot;
    result.handled = run_bw(
        device, pool_holder.images(), read, source_slot, plan, result.applied);
    result.slot = read;
    return result;
}

} // namespace negaflow::gpu
