cmake_minimum_required(VERSION 3.30)

project(
    NegaflowWindows
    VERSION 0.1.0
    DESCRIPTION "Negaflow native Windows foundation"
    LANGUAGES CXX
)

include(CTest)
set(NEGAFLOW_MACOS_GOLDEN_ROOT "" CACHE PATH
    "External macOS reference directory; empty runs self-contained tests only")

list(APPEND CMAKE_MODULE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/cmake")
include(CompilerWarnings)
include(CompileShaders)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
# The public DLL boundary never transfers CRT-owned memory. Static CRT linkage keeps the
# native foundation runnable without a separately installed VC++ Redistributable.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

find_package(Git QUIET)
set(NEGAFLOW_SOURCE_COMMIT "unknown")
set(NEGAFLOW_SOURCE_DIRTY 0)
if(Git_FOUND)
    execute_process(
        COMMAND "${GIT_EXECUTABLE}" rev-parse HEAD
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        RESULT_VARIABLE NEGAFLOW_GIT_RESULT
        OUTPUT_VARIABLE NEGAFLOW_GIT_COMMIT
        ERROR_QUIET
        OUTPUT_STRIP_TRAILING_WHITESPACE
    )
    string(LENGTH "${NEGAFLOW_GIT_COMMIT}" NEGAFLOW_GIT_COMMIT_LENGTH)
    if(
        NEGAFLOW_GIT_RESULT EQUAL 0
        AND NEGAFLOW_GIT_COMMIT_LENGTH EQUAL 40
        AND NEGAFLOW_GIT_COMMIT MATCHES "^[0-9a-fA-F]+$"
    )
        string(TOLOWER "${NEGAFLOW_GIT_COMMIT}" NEGAFLOW_SOURCE_COMMIT)
    endif()

    execute_process(
        COMMAND "${GIT_EXECUTABLE}" status --porcelain --untracked-files=normal -- .
        WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
        RESULT_VARIABLE NEGAFLOW_GIT_STATUS_RESULT
        OUTPUT_VARIABLE NEGAFLOW_GIT_STATUS_OUTPUT
        ERROR_QUIET
        OUTPUT_STRIP_TRAILING_WHITESPACE
    )
    if(NEGAFLOW_GIT_STATUS_RESULT EQUAL 0 AND NOT NEGAFLOW_GIT_STATUS_OUTPUT STREQUAL "")
        set(NEGAFLOW_SOURCE_DIRTY 1)
    endif()
endif()

configure_file(
    src/Native/core/include/negaflow/core/build_config.h.in
    generated/negaflow/core/build_config.h
    @ONLY
)

add_library(negaflow_project_options INTERFACE)
target_compile_features(negaflow_project_options INTERFACE cxx_std_20)
target_compile_definitions(negaflow_project_options INTERFACE WIN32_LEAN_AND_MEAN NOMINMAX)
negaflow_enable_strict_warnings(negaflow_project_options)

add_library(negaflow_core STATIC
    src/Native/core/build_info.cpp
    src/Native/core/large_allocation.cpp
    src/Native/core/negative_inversion.cpp
    src/Native/core/parallel_rows.cpp
    src/Native/core/pixel_buffer.cpp
    src/Native/core/row_block_pool.cpp
    src/Native/core/pixel.cpp
    src/Native/core/pointwise.cpp
    src/Native/core/tiff/io/endian.cpp
    src/Native/core/tiff/io/file.cpp
    src/Native/core/tiff/layout/compressed.cpp
    src/Native/core/tiff/layout/finalize.cpp
    src/Native/core/tiff/layout/samples.cpp
    src/Native/core/tiff/layout/segments.cpp
    src/Native/core/tiff/parse/capture.cpp
    src/Native/core/tiff/parse/directory.cpp
    src/Native/core/tiff/parse/entry.cpp
    src/Native/core/tiff_deflate_validator.cpp
    src/Native/core/tiff_lzw_validator.cpp
    src/Native/core/machine_memory.cpp
    src/Native/core/tiff_probe.cpp
)
target_include_directories(negaflow_core
    PUBLIC
        "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/core/include"
        "${CMAKE_CURRENT_BINARY_DIR}/generated"
    PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/core"
)
target_link_libraries(negaflow_core PRIVATE negaflow_project_options)

# Direct3D 11 而댄벂?? 踰ㅻ뜑 以묐┰?낅땲?????댁옣(Intel/AMD)쨌?몄옣(Intel/NVIDIA/AMD)???묎컳???ㅻ（怨?# 踰ㅻ뜑 ID 濡?嫄곕Ⅴ吏 ?딆뒿?덈떎. ?섑븳? 湲곕뒫 ?섏? 11_0 ?섎굹?대ŉ, ?섎뱶?⑥뼱媛 ?놁쑝硫?WARP 濡?
# 洹멸쾬???놁쑝硫?湲곗〈 CPU 寃쎈줈濡??⑥뼱吏묐땲?? CUDA쨌踰ㅻ뜑 ?뺤옣쨌SM 6.0 ???곗? ?딆뒿?덈떎.
negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/finite_check.hlsl"
    FiniteCheckMain
    negaflow_finite_check_cs
    NEGAFLOW_FINITE_CHECK_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/point_sample_grid.hlsl"
    PointSampleGridMain
    negaflow_point_sample_grid_cs
    NEGAFLOW_POINT_SAMPLE_GRID_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/mip_halve.hlsl"
    MipHalveMain
    negaflow_mip_halve_cs
    NEGAFLOW_MIP_HALVE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/basic_tone.hlsl"
    BasicToneMain
    negaflow_basic_tone_cs
    NEGAFLOW_BASIC_TONE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/parametric_tone_curve.hlsl"
    ParametricToneCurveMain
    negaflow_parametric_tone_curve_cs
    NEGAFLOW_PARAMETRIC_TONE_CURVE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/color_grade.hlsl"
    ColorGradeMain
    negaflow_color_grade_cs
    NEGAFLOW_COLOR_GRADE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/color_mixer.hlsl"
    ColorMixerMain
    negaflow_color_mixer_cs
    NEGAFLOW_COLOR_MIXER_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/primary_calibration.hlsl"
    PrimaryCalibrationMain
    negaflow_primary_calibration_cs
    NEGAFLOW_PRIMARY_CALIBRATION_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/negative_invert.hlsl"
    NegativeInvertMain
    negaflow_negative_invert_cs
    NEGAFLOW_NEGATIVE_INVERT_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/bw_toning.hlsl"
    BwToningMain
    negaflow_bw_toning_cs
    NEGAFLOW_BW_TONING_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/digital_bw_film.hlsl"
    DigitalBwFilmMain
    negaflow_digital_bw_film_cs
    NEGAFLOW_DIGITAL_BW_FILM_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/point_curve.hlsl"
    PointCurveMain
    negaflow_point_curve_cs
    NEGAFLOW_POINT_CURVE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/exposure.hlsl"
    ExposureMain
    negaflow_exposure_cs
    NEGAFLOW_EXPOSURE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/box_blur.hlsl"
    BoxBlurVerticalMain
    negaflow_box_blur_vertical_cs
    NEGAFLOW_BOX_BLUR_V_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/box_blur.hlsl"
    BoxBlurHorizontalMain
    negaflow_box_blur_horizontal_cs
    NEGAFLOW_BOX_BLUR_H_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/guided_filter.hlsl"
    GuidedApplyMain
    negaflow_guided_apply_cs
    NEGAFLOW_GUIDED_APPLY_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/gaussian_blur.hlsl"
    GaussianHorizontalMain
    negaflow_gaussian_horizontal_cs
    NEGAFLOW_GAUSSIAN_H_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/gaussian_blur.hlsl"
    GaussianVerticalMain
    negaflow_gaussian_vertical_cs
    NEGAFLOW_GAUSSIAN_V_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/median3.hlsl"
    Median3Main
    negaflow_median3_cs
    NEGAFLOW_MEDIAN3_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/gamma_lift.hlsl"
    GammaLiftMain
    negaflow_gamma_lift_cs
    NEGAFLOW_GAMMA_LIFT_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/film_scan_shrink.hlsl"
    FilmScanShrinkMain
    negaflow_film_scan_shrink_cs
    NEGAFLOW_FILM_SCAN_SHRINK_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/guide_pack.hlsl"
    GuidePackMain
    negaflow_guide_pack_cs
    NEGAFLOW_GUIDE_PACK_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/digital_halation.hlsl"
    HalationBaseMain
    negaflow_halation_base_cs
    NEGAFLOW_HALATION_BASE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/digital_halation.hlsl"
    HalationAccumulateMain
    negaflow_halation_accumulate_cs
    NEGAFLOW_HALATION_ACCUMULATE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/digital_film_grain.hlsl"
    DigitalFilmGrainMain
    negaflow_digital_film_grain_cs
    NEGAFLOW_DIGITAL_FILM_GRAIN_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/digital_film_color_preset.hlsl"
    DigitalGammaEncodeMain
    negaflow_digital_gamma_encode_cs
    NEGAFLOW_DIGITAL_GAMMA_ENCODE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/digital_film_color_preset.hlsl"
    DigitalGammaDecodeMixMain
    negaflow_digital_gamma_decode_mix_cs
    NEGAFLOW_DIGITAL_GAMMA_DECODE_MIX_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/film_emulation_cube.hlsl"
    FilmEmulationCubeMain
    negaflow_film_emulation_cube_cs
    NEGAFLOW_FILM_EMULATION_CUBE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/film_emulation_acutance.hlsl"
    AcutanceHorizontalMain
    negaflow_acutance_horizontal_cs
    NEGAFLOW_ACUTANCE_H_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/film_emulation_acutance.hlsl"
    AcutanceVerticalMain
    negaflow_acutance_vertical_cs
    NEGAFLOW_ACUTANCE_V_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/muted_scene_vibrance.hlsl"
    MutedSceneVibranceMain
    negaflow_muted_scene_vibrance_cs
    NEGAFLOW_MUTED_SCENE_VIBRANCE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/color_model.hlsl"
    ColorModelMain
    negaflow_color_model_cs
    NEGAFLOW_COLOR_MODEL_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scanner_target_grade.hlsl"
    ScannerTargetGradeMain
    negaflow_scanner_target_grade_cs
    NEGAFLOW_SCANNER_TARGET_GRADE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scanner_rendering.hlsl"
    ScannerRenderingMain
    negaflow_scanner_rendering_cs
    NEGAFLOW_SCANNER_RENDERING_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/noritsu_texture.hlsl"
    NoritsuTextureHorizontalMain
    negaflow_noritsu_texture_horizontal_cs
    NEGAFLOW_NORITSU_TEXTURE_H_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/noritsu_texture.hlsl"
    NoritsuTextureVerticalMain
    negaflow_noritsu_texture_vertical_cs
    NEGAFLOW_NORITSU_TEXTURE_V_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/texture_grain.hlsl"
    TextureGrainMain
    negaflow_texture_grain_cs
    NEGAFLOW_TEXTURE_GRAIN_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/channel_clipping_overlay.hlsl"
    ChannelClippingOverlayMain
    negaflow_channel_clipping_overlay_cs
    NEGAFLOW_CHANNEL_CLIPPING_OVERLAY_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/area_average.hlsl"
    ReduceImageMain
    negaflow_area_average_image_cs
    NEGAFLOW_AREA_AVERAGE_IMAGE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/area_average.hlsl"
    ReducePartialsMain
    negaflow_area_average_partials_cs
    NEGAFLOW_AREA_AVERAGE_PARTIALS_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scene_sample_grid.hlsl"
    SceneSampleGridMain
    negaflow_scene_sample_grid_cs
    NEGAFLOW_SCENE_SAMPLE_GRID_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scene_correction.hlsl"
    SceneAutoLevelsMain
    negaflow_scene_auto_levels_cs
    NEGAFLOW_SCENE_AUTO_LEVELS_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scene_correction.hlsl"
    SceneNeutralBalanceMain
    negaflow_scene_neutral_balance_cs
    NEGAFLOW_SCENE_NEUTRAL_BALANCE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scratch_angle.hlsl"
    RidgeMain
    negaflow_scratch_angle_ridge_cs
    NEGAFLOW_SCRATCH_ANGLE_RIDGE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scratch_angle.hlsl"
    IntegrateMain
    negaflow_scratch_angle_integrate_cs
    NEGAFLOW_SCRATCH_ANGLE_INTEGRATE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/scratch_angle.hlsl"
    MaxMain
    negaflow_scratch_angle_max_cs
    NEGAFLOW_SCRATCH_ANGLE_MAX_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/morphology.hlsl"
    MorphologyHorizontalMain
    negaflow_morphology_horizontal_cs
    NEGAFLOW_MORPHOLOGY_H_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/morphology.hlsl"
    MorphologyVerticalMain
    negaflow_morphology_vertical_cs
    NEGAFLOW_MORPHOLOGY_V_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/morphology.hlsl"
    BipolarTopHatMain
    negaflow_bipolar_top_hat_cs
    NEGAFLOW_BIPOLAR_TOP_HAT_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/guided_filter.hlsl"
    GuidedCoefficientsMain
    negaflow_guided_coefficients_cs
    NEGAFLOW_GUIDED_COEFFICIENTS_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/guided_filter.hlsl"
    GuidedPrepareMain
    negaflow_guided_prepare_cs
    NEGAFLOW_GUIDED_PREPARE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/preview_display_encode.hlsl"
    PreviewDisplayEncodeMain
    negaflow_preview_display_encode_cs
    NEGAFLOW_PREVIEW_DISPLAY_ENCODE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/custom_color_target.hlsl"
    CustomColorTargetMain
    negaflow_custom_color_target_cs
    NEGAFLOW_CUSTOM_COLOR_TARGET_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/camera_matrix.hlsl"
    CameraMatrixMain
    negaflow_camera_matrix_cs
    NEGAFLOW_CAMERA_MATRIX_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/local_contrast.hlsl"
    LocalContrastGuideMain
    negaflow_local_contrast_guide_cs
    NEGAFLOW_LOCAL_CONTRAST_GUIDE_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/local_contrast.hlsl"
    LocalContrastCoefficientsMain
    negaflow_local_contrast_coefficients_cs
    NEGAFLOW_LOCAL_CONTRAST_COEFFICIENTS_HEADER
)

negaflow_compile_compute_shader(
    "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/shaders/local_contrast.hlsl"
    LocalContrastApplyMain
    negaflow_local_contrast_apply_cs
    NEGAFLOW_LOCAL_CONTRAST_APPLY_HEADER
)

add_library(negaflow_gpu STATIC
    "${NEGAFLOW_CUSTOM_COLOR_TARGET_HEADER}"
    "${NEGAFLOW_CAMERA_MATRIX_HEADER}"
    "${NEGAFLOW_LOCAL_CONTRAST_GUIDE_HEADER}"
    "${NEGAFLOW_LOCAL_CONTRAST_COEFFICIENTS_HEADER}"
    "${NEGAFLOW_LOCAL_CONTRAST_APPLY_HEADER}"
    src/Native/gpu/gpu_local_contrast.cpp
    src/Native/gpu/gpu_custom_color_target.cpp
    src/Native/gpu/gpu_camera_matrix.cpp
    "${NEGAFLOW_BASIC_TONE_HEADER}"
    "${NEGAFLOW_COLOR_GRADE_HEADER}"
    "${NEGAFLOW_COLOR_MIXER_HEADER}"
    "${NEGAFLOW_PRIMARY_CALIBRATION_HEADER}"
    "${NEGAFLOW_NEGATIVE_INVERT_HEADER}"
    "${NEGAFLOW_BW_TONING_HEADER}"
    "${NEGAFLOW_DIGITAL_BW_FILM_HEADER}"
    "${NEGAFLOW_EXPOSURE_HEADER}"
    "${NEGAFLOW_POINT_CURVE_HEADER}"
    "${NEGAFLOW_BOX_BLUR_H_HEADER}"
    "${NEGAFLOW_BOX_BLUR_V_HEADER}"
    "${NEGAFLOW_GUIDED_PREPARE_HEADER}"
    "${NEGAFLOW_GUIDED_COEFFICIENTS_HEADER}"
    "${NEGAFLOW_GUIDED_APPLY_HEADER}"
    "${NEGAFLOW_MIP_HALVE_HEADER}"
    "${NEGAFLOW_FINITE_CHECK_HEADER}"
    "${NEGAFLOW_POINT_SAMPLE_GRID_HEADER}"
    "${NEGAFLOW_PREVIEW_DISPLAY_ENCODE_HEADER}"
    "${NEGAFLOW_GAUSSIAN_H_HEADER}"
    "${NEGAFLOW_GAUSSIAN_V_HEADER}"
    "${NEGAFLOW_MEDIAN3_HEADER}"
    "${NEGAFLOW_GAMMA_LIFT_HEADER}"
    "${NEGAFLOW_FILM_SCAN_SHRINK_HEADER}"
    "${NEGAFLOW_GUIDE_PACK_HEADER}"
    "${NEGAFLOW_HALATION_BASE_HEADER}"
    "${NEGAFLOW_HALATION_ACCUMULATE_HEADER}"
    "${NEGAFLOW_DIGITAL_FILM_GRAIN_HEADER}"
    "${NEGAFLOW_DIGITAL_GAMMA_ENCODE_HEADER}"
    "${NEGAFLOW_DIGITAL_GAMMA_DECODE_MIX_HEADER}"
    "${NEGAFLOW_FILM_EMULATION_CUBE_HEADER}"
    "${NEGAFLOW_ACUTANCE_H_HEADER}"
    "${NEGAFLOW_ACUTANCE_V_HEADER}"
    "${NEGAFLOW_MUTED_SCENE_VIBRANCE_HEADER}"
    "${NEGAFLOW_COLOR_MODEL_HEADER}"
    "${NEGAFLOW_SCANNER_TARGET_GRADE_HEADER}"
    "${NEGAFLOW_SCANNER_RENDERING_HEADER}"
    "${NEGAFLOW_NORITSU_TEXTURE_H_HEADER}"
    "${NEGAFLOW_NORITSU_TEXTURE_V_HEADER}"
    "${NEGAFLOW_TEXTURE_GRAIN_HEADER}"
    "${NEGAFLOW_CHANNEL_CLIPPING_OVERLAY_HEADER}"
    "${NEGAFLOW_AREA_AVERAGE_IMAGE_HEADER}"
    "${NEGAFLOW_AREA_AVERAGE_PARTIALS_HEADER}"
    "${NEGAFLOW_SCENE_SAMPLE_GRID_HEADER}"
    "${NEGAFLOW_SCENE_AUTO_LEVELS_HEADER}"
    "${NEGAFLOW_SCENE_NEUTRAL_BALANCE_HEADER}"
    "${NEGAFLOW_SCRATCH_ANGLE_RIDGE_HEADER}"
    "${NEGAFLOW_SCRATCH_ANGLE_INTEGRATE_HEADER}"
    "${NEGAFLOW_SCRATCH_ANGLE_MAX_HEADER}"
    "${NEGAFLOW_MORPHOLOGY_H_HEADER}"
    "${NEGAFLOW_MORPHOLOGY_V_HEADER}"
    "${NEGAFLOW_BIPOLAR_TOP_HAT_HEADER}"
    "${NEGAFLOW_PARAMETRIC_TONE_CURVE_HEADER}"
    src/Native/gpu/gpu_color_kernels.cpp
    src/Native/gpu/gpu_negative_invert.cpp
    src/Native/gpu/gpu_guided_filter.cpp
    src/Native/gpu/gpu_finite_check.cpp
    src/Native/gpu/gpu_point_sample.cpp
    src/Native/gpu/gpu_mip_halve.cpp
    src/Native/gpu/gpu_gaussian_blur.cpp
    src/Native/gpu/gpu_film_scan.cpp
    src/Native/gpu/gpu_digital_halation.cpp
    src/Native/gpu/gpu_digital_film_grain.cpp
    src/Native/gpu/gpu_digital_film_color_preset.cpp
    src/Native/gpu/gpu_film_emulation_cube.cpp
    src/Native/gpu/gpu_film_emulation_acutance.cpp
    src/Native/gpu/gpu_film_look_stage.cpp
    src/Native/gpu/gpu_vibrance.cpp
    src/Native/gpu/gpu_scanner_target_grade.cpp
    src/Native/gpu/gpu_scanner_rendering.cpp
    src/Native/gpu/gpu_noritsu_texture.cpp
    src/Native/gpu/gpu_texture_grain.cpp
    src/Native/gpu/gpu_channel_clipping_overlay.cpp
    src/Native/gpu/gpu_area_average.cpp
    src/Native/gpu/gpu_scene_correction.cpp
    src/Native/gpu/gpu_scratch_angle.cpp
    src/Native/gpu/gpu_lookup_table.cpp
    src/Native/gpu/gpu_cache_budget.cpp
    src/Native/gpu/gpu_image_pool.cpp
    src/Native/gpu/gpu_shared_staging.cpp
    src/Native/gpu/gpu_kernel_timing.cpp
    src/Native/gpu/gpu_morphology.cpp
    src/Native/gpu/gpu_tone_stage.cpp
    src/Native/gpu/gpu_film_scan_stage.cpp
    src/Native/gpu/gpu_neighborhood.cpp
    src/Native/gpu/gpu_stage_kernels.cpp
    src/Native/gpu/gpu_pointwise.cpp
    src/Native/gpu/gpu_tone_kernels.cpp
    src/Native/gpu/gpu_device.cpp
    src/Native/gpu/gpu_working_image.cpp
    src/Native/gpu/gpu_preview_display_encode.cpp
)
target_include_directories(negaflow_gpu
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu/include"
    PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/generated"
)
target_link_libraries(negaflow_gpu PRIVATE negaflow_project_options)
# GPU 而ㅻ꼸? CPU 而ㅻ꼸???댁떇?낅땲?? ?곸닔瑜?**媛숈? 肄붾뱶?먯꽌** ?쎌뼱??媛믪씠 媛덈━吏 ?딆쑝誘濡?# imaging ??怨듦컻 ?ㅻ뜑媛 ?꾩슂?⑸땲????`coreimage_gaussian.h` ??? 怨꾩궛,
# `film_scan_denoise.h` ??媛먮쭏 由ы봽??吏?샕룹쑀???꾪꽣 琯쨌?꾨쫫蹂??멸린 ??
# imaging ? core쨌color쨌imageio 留??곌퀬 gpu 瑜??곗? ?딆쑝誘濡??쒗솚???놁뒿?덈떎.
target_link_libraries(negaflow_gpu PUBLIC negaflow_core negaflow_imaging d3d11 dxgi)

add_library(negaflow_color STATIC
    src/Native/color/input_gamma_estimator.cpp
    src/Native/color/input_gamma_profile.cpp
    src/Native/color/icc_profile.cpp
    src/Native/color/icm_transform.cpp
    src/Native/color/soft_proof.cpp
    src/Native/color/gamut_check.cpp
    src/Native/color/output_color_space.cpp
    src/Native/color/srgb_transfer.cpp
)
target_include_directories(negaflow_color
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/color/include"
)
target_link_libraries(negaflow_color PRIVATE negaflow_project_options)
# ICM ??gamut-check 蹂??mscms)???곷땲?? ?됱뿭 ?먯젙? 洹쇱궗?섏? ?딆뒿?덈떎.
target_link_libraries(negaflow_color PUBLIC mscms)

add_library(negaflow_imageio STATIC
    src/Native/imageio/decoded_image.cpp
    src/Native/imageio/image_content_hash.cpp
    src/Native/imageio/image_file_observation.cpp
    src/Native/imageio/wic_standard_image_decoder.cpp
    src/Native/imageio/libraw_image_decoder.cpp
    src/Native/imageio/libraw_preview_reduce.cpp
    src/Native/imageio/linear_dng_mapped.cpp
    src/Native/imageio/wic_orientation.cpp
    src/Native/imageio/wic_raw_development.cpp
    src/Native/imageio/wic_tiff_decoder.cpp
    src/Native/imageio/wic_tiff_frame.cpp
    src/Native/imageio/wic_tiff_lanes.cpp
    src/Native/imageio/wic_tiff_preflight.cpp
    src/Native/imageio/tiff_file_bytes.cpp
    src/Native/imageio/wic_tiff_rows.cpp
    src/Native/imageio/wic_tiff_support.cpp
)
target_include_directories(negaflow_imageio
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imageio/include"
)
target_link_libraries(
    negaflow_imageio
    PUBLIC negaflow_core negaflow_color
    PRIVATE negaflow_project_options bcrypt windowscodecs shlwapi ole32
)

add_library(negaflow_imaging STATIC
    src/Native/imaging/custom_color_target.cpp
    src/Native/imaging/custom_color_target_profiles.cpp
    src/Native/imaging/auto_adjust.cpp
    src/Native/imaging/channel_headroom.cpp
    src/Native/imaging/auto_negative_base_candidates.cpp
    src/Native/imaging/auto_negative_base_exclusion.cpp
    src/Native/imaging/auto_negative_base_fallback.cpp
    src/Native/imaging/auto_negative_base_rebate.cpp
    src/Native/imaging/auto_negative_base_resolver.cpp
    src/Native/imaging/film_stock_base_resolver.cpp
    src/Native/imaging/color_grading.cpp
    src/Native/imaging/color_mixer.cpp
    src/Native/imaging/film_base_picker.cpp
    src/Native/imaging/neutral_white_balance_picker.cpp
    src/Native/imaging/film_base_measurement.cpp
    src/Native/imaging/film_base_sampling.cpp
    src/Native/imaging/film_emulation_acutance.cpp
    src/Native/imaging/film_emulation_acutance_profiles.cpp
      src/Native/imaging/film_emulation_color.cpp
      src/Native/imaging/film_emulation_profiles.cpp
      src/Native/imaging/film_emulation_registry.cpp
      src/Native/imaging/film_scan_denoise.cpp
      src/Native/imaging/film_scan_denoise_filters.cpp
      src/Native/imaging/film_scan_denoise_tile.cpp
      src/Native/imaging/bw_toning.cpp
      src/Native/imaging/color_model.cpp
      src/Native/imaging/digital_bw_emulsion_response.cpp
      src/Native/imaging/digital_bw_film_look.cpp
      src/Native/imaging/digital_bw_film_profile.cpp
      src/Native/imaging/digital_film_color_preset.cpp
      src/Native/imaging/digital_film_color_preset_table.cpp
      src/Native/imaging/digital_film_grain.cpp
      src/Native/imaging/digital_film_physics.cpp
      src/Native/imaging/digital_halation.cpp
      src/Native/imaging/defect_component_repair.cpp
      src/Native/imaging/defect_component_encoded_plane.cpp
      src/Native/imaging/defect_component_mask.cpp
      src/Native/imaging/defect_component_structure.cpp
      src/Native/imaging/defect_component_structure_fill.cpp
      src/Native/imaging/defect_component_structure_probe.cpp
      src/Native/imaging/defect_component_texture.cpp
      src/Native/imaging/defect_clone_stamp.cpp
      src/Native/imaging/defect_clone_stamp_mask.cpp
      src/Native/imaging/defect_clone_stamp_patch.cpp
      src/Native/imaging/defect_clone_stamp_patch_stack.cpp
      src/Native/imaging/defect_heal_brush.cpp
      src/Native/imaging/defect_heal_brush_patch_search.cpp
      src/Native/imaging/defect_heal_brush_patch_stack.cpp
      src/Native/imaging/defect_heal_brush_repair.cpp
      src/Native/imaging/defect_heal_brush_stroke.cpp
      src/Native/imaging/grain_mend.cpp
      src/Native/imaging/grain_mend_classifier.cpp
      src/Native/imaging/grain_mend_component_classification.cpp
      src/Native/imaging/grain_mend_automatic_risk.cpp
      src/Native/imaging/grain_mend_component_gates.cpp
      src/Native/imaging/grain_mend_components.cpp
      src/Native/imaging/grain_mend_detection_image.cpp
      src/Native/imaging/grain_mend_detector.cpp
      src/Native/imaging/grain_mend_scratch_angles.cpp
      src/Native/imaging/grain_mend_scratch_response_map.cpp
      src/Native/imaging/grain_mend_grain_field.cpp
      src/Native/imaging/grain_mend_mask_paint.cpp
      src/Native/imaging/grain_mend_review.cpp
      src/Native/imaging/grain_mend_shape.cpp
      src/Native/imaging/grain_mend_structure_lines.cpp
      src/Native/imaging/grain_mend_morphology.cpp
      src/Native/imaging/kernel_accelerator.cpp
      src/Native/imaging/grain_mend_resample.cpp
      src/Native/imaging/grain_mend_speck_detector.cpp
      src/Native/imaging/grain_mend_stitch.cpp
      src/Native/imaging/grain_mend_tile_plan.cpp
      src/Native/imaging/grain_mend_tiled.cpp
      src/Native/imaging/flatbed_frame_bands.cpp
      src/Native/imaging/flatbed_frame_grid_detector.cpp
      src/Native/imaging/flatbed_frame_grid_fit.cpp
      src/Native/imaging/flatbed_frame_profiles.cpp
      src/Native/imaging/flatbed_frame_signal.cpp
      src/Native/imaging/infrared_alignment.cpp
      src/Native/imaging/infrared_alignment_math.cpp
      src/Native/imaging/infrared_baseline.cpp
      src/Native/imaging/infrared_clusters.cpp
      src/Native/imaging/infrared_components.cpp
      src/Native/imaging/infrared_confirmation.cpp
      src/Native/imaging/infrared_defect_alignment.cpp
      src/Native/imaging/infrared_defect_detector.cpp
      src/Native/imaging/infrared_plane_resample.cpp
      src/Native/imaging/infrared_planes.cpp
      src/Native/imaging/icm_icc_converter.cpp
      src/Native/imaging/icm_rgb16_parallel.cpp
      src/Native/imaging/display_color_lut.cpp
      src/Native/imaging/image_transform.cpp
      src/Native/imaging/image_transform_gather.cpp
      src/Native/imaging/perspective_geometry.cpp
      src/Native/imaging/working_image_resample.cpp
    src/Native/imaging/linear_scanner_converter.cpp
      src/Native/imaging/local_dodge_burn.cpp
      src/Native/imaging/local_dodge_burn_blur.cpp
      src/Native/imaging/local_dodge_burn_masks.cpp
      src/Native/imaging/muted_scene_vibrance.cpp
      src/Native/imaging/scene_correction.cpp
      src/Native/imaging/rescue_grade.cpp
      src/Native/imaging/scanner_profile_grade.cpp
      src/Native/imaging/scanner_target_color.cpp
      src/Native/imaging/scanner_target_grade.cpp
      src/Native/imaging/scanner_target_profile.cpp
      src/Native/imaging/scanner_target_rendering.cpp
      src/Native/imaging/scanner_target_response.cpp
    src/Native/imaging/manual_negative_developer.cpp
    src/Native/imaging/channel_range_shape.cpp
    src/Native/imaging/mipmap_downsampler.cpp
    src/Native/imaging/analysis_region.cpp
    src/Native/imaging/neutral_axis_evidence.cpp
    src/Native/imaging/point_curve.cpp
    src/Native/imaging/primary_calibration.cpp
    src/Native/imaging/scanner_tiff_to_working.cpp
    src/Native/imaging/input_gamma_source.cpp
    src/Native/imaging/scanner_to_working.cpp
    src/Native/imaging/tone_curve_measurement.cpp
    src/Native/imaging/tone_mapping.cpp
    src/Native/imaging/area_average.cpp
    src/Native/imaging/channel_clipping_overlay.cpp
    src/Native/imaging/texture_stage.cpp
    src/Native/imaging/texture_stage_effects.cpp
    src/Native/imaging/detail_enhancement.cpp
    src/Native/imaging/working_film_look.cpp
    src/Native/imaging/working_tone_adjuster.cpp
)
target_include_directories(negaflow_imaging
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging/include"
)
target_link_libraries(
    negaflow_imaging
    PUBLIC negaflow_core negaflow_color negaflow_imageio
    PRIVATE negaflow_project_options mscms
)

add_library(negaflow_output STATIC
    src/Native/output/atomic_output_file.cpp
    src/Native/output/dng_linear_export.cpp
    src/Native/output/dng_tiff_block.cpp
    src/Native/output/export_metadata.cpp
    src/Native/output/png_structure_reader.cpp
    src/Native/output/print_sheet_publish.cpp
    src/Native/output/tiff_ifd_allowlist.cpp
    src/Native/output/wic_jpeg_export.cpp
    src/Native/output/wic_jpeg_encode.cpp
    src/Native/output/wic_jpeg_verify.cpp
    src/Native/output/wic_png_export.cpp
    src/Native/output/wic_srgb16_support.cpp
    src/Native/output/wic_tiff_export.cpp
    src/Native/output/wic_tiff_encode.cpp
    src/Native/output/wic_tiff_verify.cpp
    src/Native/output/working_to_srgb16.cpp
)
target_include_directories(negaflow_output
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output/include"
)
target_link_libraries(
    negaflow_output
    PUBLIC negaflow_imaging
    PRIVATE negaflow_project_options mscms windowscodecs shlwapi ole32
)

# The develop-and-export sequence used to live inside the CLI, which meant the C ABI
# could not run the pipeline without a second copy of it. It is a library now so the
# CLI and the shell drive exactly the same code.
add_library(negaflow_pipeline STATIC
    src/Native/pipeline/defect_bake.cpp
    src/Native/pipeline/defect_infrared_stage.cpp
    src/Native/pipeline/defect_recipe_stage.cpp
    src/Native/pipeline/defect_region_stage.cpp
    src/Native/pipeline/develop_export.cpp
    src/Native/pipeline/export/stages/decode.cpp
    src/Native/pipeline/export/support/decoded_source_store.cpp
    src/Native/pipeline/export/support/input_gamma_preview_decode.cpp
    src/Native/pipeline/export/stages/defect.cpp
    src/Native/pipeline/export/stages/finish.cpp
    src/Native/pipeline/export/stages/grade.cpp
    src/Native/pipeline/export/stages/grain.cpp
    src/Native/pipeline/export/stages/invert.cpp
    src/Native/pipeline/export/support/input_gamma_reference.cpp
    src/Native/pipeline/export/stages/look.cpp
    src/Native/pipeline/export/stages/observe.cpp
    src/Native/pipeline/export/stages/publish.cpp
    src/Native/pipeline/export/stages/validate.cpp
    src/Native/pipeline/export/support/frame_cache_budget.cpp
    src/Native/pipeline/export/support/gamut.cpp
    src/Native/pipeline/export/support/outcome.cpp
    src/Native/pipeline/export/support/preview.cpp
    src/Native/pipeline/export/support/preview_proxy.cpp
    src/Native/pipeline/export/support/preview_raw_store.cpp
    src/Native/pipeline/export/support/progress.cpp
    src/Native/pipeline/export/support/stage_trace.cpp
    src/Native/pipeline/film_look_workspace.cpp
    src/Native/pipeline/gpu_accelerator.cpp
    src/Native/pipeline/gpu_accelerator_resident.cpp
    src/Native/pipeline/gpu_accelerator_scene.cpp
    src/Native/pipeline/gpu_accelerator_film_look.cpp
    src/Native/pipeline/gpu_accelerator_color.cpp
    src/Native/pipeline/gpu_accelerator_custom_target.cpp
    src/Native/pipeline/gpu_accelerator_camera_matrix.cpp
    src/Native/pipeline/gpu_accelerator_scratch.cpp
    src/Native/pipeline/gpu_kernel_table.cpp
    src/Native/pipeline/gpu_kernel_table_resident.cpp
    src/Native/pipeline/stage_timing.cpp
)
target_include_directories(negaflow_pipeline
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline/include"
    PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
)
target_link_libraries(
    negaflow_pipeline
    PUBLIC
        negaflow_color
        negaflow_imageio
        negaflow_imaging
        negaflow_output
    PRIVATE
        negaflow_core
        # GPU 媛??吏꾩엯??`gpu_accelerator.cpp`)???곕뒗 ?좎씪???먮━?낅땲??
        # ?섏〈 諛⑺뼢? `gpu -> imaging`, `pipeline -> {imaging, gpu}` ?낅땲?????쒗솚???놁뒿?덈떎.
        negaflow_gpu
        negaflow_project_options
)

add_library(negaflow_native SHARED
    src/Native/abi/negaflow_abi.cpp
    src/Native/abi/adjust/auto_adjust_abi.cpp
    src/Native/abi/detect/flatbed_detect_abi.cpp
    src/Native/abi/detect/grain_mend_detect_abi.cpp
    src/Native/abi/detect/grain_mend_detect_shared.cpp
    src/Native/abi/detect/grain_mend_detect_v1_v3.cpp
    src/Native/abi/detect/infrared_file_detection.cpp
    src/Native/abi/detect/infrared_detect_abi.cpp
    src/Native/abi/export/develop_export_v1_v21.cpp
    src/Native/abi/preview/develop_preview_v1_v10.cpp
    src/Native/abi/preview/develop_preview_v11_v21.cpp
    src/Native/abi/probe/standard_image_probe_abi.cpp
    src/Native/abi/probe/tiff_probe_abi.cpp
    src/Native/abi/output/print_sheet_publish_abi.cpp
    src/Native/abi/pick/film_base_pick_abi.cpp
    src/Native/abi/pick/film_base_pick_v2.cpp
    src/Native/abi/pick/neutral_white_balance_pick_v1.cpp
    src/Native/abi/proof/gamut_check_abi.cpp
    src/Native/abi/proof/display_color_abi.cpp
    src/Native/abi/proof/soft_proof_abi.cpp
    src/Native/abi/request/develop_request_enums.cpp
    src/Native/abi/request/develop_request_shared.cpp
    src/Native/abi/request/develop_request_v1_v4.cpp
    src/Native/abi/request/develop_request_v5_v11.cpp
    src/Native/abi/request/develop_request_v12_v17.cpp
    src/Native/abi/request/develop_request_v18_v19.cpp
    src/Native/abi/request/develop_request_v20_v21.cpp
    src/Native/abi/request/develop_request_v24_v25.cpp
    src/Native/abi/request/develop_request_v26_v34.cpp
    src/Native/abi/request/develop_request_v36.cpp
    src/Native/abi/request/develop_request_v37.cpp
    src/Native/abi/request/develop_request_v38.cpp
    src/Native/abi/request/develop_request_v39.cpp
    src/Native/abi/result/develop_result_prepare_v39.cpp
    src/Native/abi/input_gamma_source_abi.cpp
    src/Native/abi/result/develop_result_prepare_v1_v12.cpp
    src/Native/abi/result/develop_result_prepare_v13_v21.cpp
    src/Native/abi/result/develop_result_prepare_v22_v34.cpp
    src/Native/abi/result/develop_result_write.cpp
    src/Native/abi/run/develop_run_v22.cpp
    src/Native/abi/run/develop_run_v23_v28.cpp
    src/Native/abi/run/develop_run_v29_v34.cpp
    src/Native/abi/run/develop_run_v36.cpp
    src/Native/abi/run/develop_run_v37.cpp
    src/Native/abi/run/develop_run_v38.cpp
    src/Native/abi/run/develop_run_v39.cpp
    src/Native/abi/support/abi_layout.cpp
    src/Native/abi/support/crash_log.cpp
    src/Native/abi/support/abi_text.cpp
    src/Native/abi/support/build_info_abi.cpp
    src/Native/abi/support/limits_abi.cpp
)
target_compile_definitions(negaflow_native PRIVATE NEGAFLOW_NATIVE_EXPORTS)
target_include_directories(negaflow_native
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/abi/include"
    PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/abi"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
)
target_link_libraries(
    negaflow_native
    PRIVATE
        negaflow_core
        negaflow_color
        negaflow_gpu
        negaflow_imageio
        negaflow_imaging
        negaflow_output
        negaflow_pipeline
        negaflow_project_options
)
set_target_properties(negaflow_native PROPERTIES OUTPUT_NAME "Negaflow.Native")

add_executable(negaflow_cli
    src/Cli/main.cpp
    src/Cli/commands/probe_image.cpp
    src/Cli/commands/develop_negative_tiff.cpp
    src/Cli/commands/auto_base_probe.cpp
    src/Cli/commands/rescue_probe.cpp
    src/Cli/commands/pick_film_base.cpp
    src/Cli/commands/develop_timing.cpp
    src/Cli/commands/gpu_transfer_bench.cpp
    src/Cli/commands/grain_mend_detect.cpp
    src/Cli/commands/grain_mend_detect_pipeline.cpp
    src/Cli/commands/Export/developed_export_options.cpp
    src/Cli/commands/Export/developed_export_report.cpp
    src/Cli/commands/Export/export_developed_image_command.cpp
    src/Cli/commands/export_developed_png.cpp
    src/Cli/commands/export_developed_tiff.cpp
    src/Cli/commands/film_look_command_support.cpp
    src/Cli/commands/hash_image.cpp
    src/Cli/commands/prepare_scanner_tiff.cpp
    src/Cli/commands/process_cpu_time.cpp
    src/Cli/commands/working_image_report.cpp
)
target_link_libraries(
    negaflow_cli
    PRIVATE
        negaflow_core
        negaflow_color
        negaflow_gpu
        negaflow_imageio
        negaflow_imaging
        negaflow_output
        negaflow_pipeline
        negaflow_project_options
)
set_target_properties(negaflow_cli PROPERTIES OUTPUT_NAME "negaflow-cli")

if(BUILD_TESTING)
    if(NEGAFLOW_MACOS_GOLDEN_ROOT)
        foreach(fixture_directory IN ITEMS task9-bw-slide task6-metadata-policy
                task8-digital-film-look task7-coreimage-filters)
            if(NOT IS_DIRECTORY "${NEGAFLOW_MACOS_GOLDEN_ROOT}/${fixture_directory}")
                message(FATAL_ERROR "External macOS golden directory is missing: ${NEGAFLOW_MACOS_GOLDEN_ROOT}/${fixture_directory}")
            endif()
        endforeach()
        add_test(NAME native.task9_bw_slide_golden
            COMMAND negaflow_task9_bw_slide_golden_tests "${NEGAFLOW_MACOS_GOLDEN_ROOT}/task9-bw-slide")
        add_test(NAME native.task6_metadata_golden
            COMMAND negaflow_task6_metadata_golden_tests "${NEGAFLOW_MACOS_GOLDEN_ROOT}/task6-metadata-policy")
        add_test(NAME native.working_film_look_golden
            COMMAND negaflow_working_film_look_tests "${NEGAFLOW_MACOS_GOLDEN_ROOT}/task8-digital-film-look")
        add_test(NAME native.texture_stage_golden
            COMMAND negaflow_texture_stage_tests "${NEGAFLOW_MACOS_GOLDEN_ROOT}/task7-coreimage-filters")
        set_tests_properties(native.task9_bw_slide_golden native.task6_metadata_golden
            native.working_film_look_golden native.texture_stage_golden
            PROPERTIES LABELS "external-golden")
    else()
        message(STATUS "External macOS goldens not configured; self-contained tests remain enabled")
    endif()
    add_executable(negaflow_native_tests
        tests/Native.UnitTests/build_info_tests.cpp
    )
    target_link_libraries(
        negaflow_native_tests
        PRIVATE negaflow_core negaflow_native negaflow_project_options
    )

    add_test(NAME native.build_info COMMAND negaflow_native_tests)

    add_executable(negaflow_develop_export_abi_tests
        tests/Native.UnitTests/DevelopExportAbi/main.cpp
        tests/Native.UnitTests/DevelopExportAbi/support.cpp
        tests/Native.UnitTests/DevelopExportAbi/requests.cpp
        tests/Native.UnitTests/DevelopExportAbi/contract_validation.cpp
        tests/Native.UnitTests/DevelopExportAbi/contract_v2_v12.cpp
        tests/Native.UnitTests/DevelopExportAbi/contract_v18_v25.cpp
        tests/Native.UnitTests/DevelopExportAbi/contract_v26_v34.cpp
        tests/Native.UnitTests/DevelopExportAbi/preview_core.cpp
        tests/Native.UnitTests/DevelopExportAbi/preview_export_parity.cpp
        tests/Native.UnitTests/DevelopExportAbi/preview_tone_color.cpp
        tests/Native.UnitTests/DevelopExportAbi/preview_grain_mend.cpp
        tests/Native.UnitTests/DevelopExportAbi/preview_denoise_texture.cpp
        tests/Native.UnitTests/DevelopExportAbi/preview_color_route.cpp
        tests/Native.UnitTests/DevelopExportAbi/run_state.cpp
        tests/Native.UnitTests/DevelopExportAbi/auto_adjust.cpp
        tests/Native.UnitTests/DevelopExportAbi/defect_region.cpp
        tests/Native.UnitTests/DevelopExportAbi/defect_bake.cpp
        tests/Native.UnitTests/DevelopExportAbi/defect_region_preview_scale.cpp
        tests/Native.UnitTests/DevelopExportAbi/soft_proof.cpp
        tests/Native.UnitTests/DevelopExportAbi/probe.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_develop_export_abi_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/DevelopExportAbi"
    )
    target_link_libraries(
        negaflow_develop_export_abi_tests
        PRIVATE negaflow_native negaflow_color negaflow_imaging negaflow_project_options
    )

    add_executable(negaflow_task9_bw_slide_golden_tests
        tests/Native.UnitTests/task9_bw_slide_golden_tests.cpp
    )
    target_link_libraries(
        negaflow_task9_bw_slide_golden_tests
        PRIVATE negaflow_native negaflow_color negaflow_imaging negaflow_project_options
    )

    # Task 1's source TIFF is intentionally outside the repository. The
    # executable takes its source and golden directories as explicit arguments
    # so a machine-local path is never compiled into the product or CTest.
    add_executable(negaflow_task1_pixel_golden_tests
        tests/Native.UnitTests/task1_pixel_golden_tests.cpp
    )
    target_link_libraries(
        negaflow_task1_pixel_golden_tests
        PRIVATE negaflow_native negaflow_color negaflow_imaging negaflow_imageio
            negaflow_project_options
    )

    add_executable(negaflow_task6_metadata_golden_tests
        tests/Native.UnitTests/task6_metadata_golden_tests.cpp
    )
    target_link_libraries(
        negaflow_task6_metadata_golden_tests
        PRIVATE negaflow_output negaflow_project_options
    )

    add_executable(negaflow_infrared_detector_abi_tests
        tests/Native.UnitTests/infrared_detector_abi_tests.cpp
        tests/Native.UnitTests/Diagnostics/infrared_pair_diagnostic.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
        tests/fixtures/tiff/wic_multiframe_tiff_fixture.cpp
    )
    target_include_directories(
        negaflow_infrared_detector_abi_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_infrared_detector_abi_tests
        PRIVATE negaflow_native negaflow_output negaflow_project_options
    )
    add_test(
        NAME native.infrared_detector_abi
        COMMAND negaflow_infrared_detector_abi_tests
    )

    add_executable(negaflow_flatbed_frame_grid_abi_tests
        tests/Native.UnitTests/flatbed_frame_grid_abi_tests.cpp
    )
    target_link_libraries(
        negaflow_flatbed_frame_grid_abi_tests
        PRIVATE negaflow_native negaflow_imageio negaflow_project_options
    )
    add_test(
        NAME native.flatbed_frame_grid_abi
        COMMAND negaflow_flatbed_frame_grid_abi_tests
            "${CMAKE_CURRENT_SOURCE_DIR}/../negaflow-mac/Sources/ScannerKit/Resources/Roll.tiff"
            "${CMAKE_CURRENT_SOURCE_DIR}/../negaflow-mac/Sources/ScannerKit/Resources/Roll_Perforation.tiff"
    )

    add_executable(negaflow_scalar_tests
        tests/Native.UnitTests/scalar_kernel_tests.cpp
    )
    target_include_directories(
        negaflow_scalar_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_scalar_tests
        PRIVATE negaflow_core negaflow_project_options
    )
    add_test(NAME native.scalar_kernels COMMAND negaflow_scalar_tests)

    add_executable(negaflow_tiff_probe_tests
        tests/Native.UnitTests/tiff_probe_tests.cpp
        tests/Native.UnitTests/TiffProbe/tiff_probe_test_bytes.cpp
        tests/Native.UnitTests/TiffProbe/tiff_probe_test_fixtures.cpp
        tests/Native.UnitTests/TiffProbe/tiff_probe_valid_tests.cpp
        tests/Native.UnitTests/TiffProbe/tiff_probe_malformed_tests.cpp
    )
    target_include_directories(
        negaflow_tiff_probe_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/TiffProbe"
    )
    target_link_libraries(
        negaflow_tiff_probe_tests
        PRIVATE negaflow_core negaflow_project_options
    )
    add_test(NAME native.tiff_probe COMMAND negaflow_tiff_probe_tests)

    add_executable(negaflow_image_content_hash_tests
        tests/Native.UnitTests/image_content_hash_tests.cpp
    )
    target_link_libraries(
        negaflow_image_content_hash_tests
        PRIVATE negaflow_imageio negaflow_project_options
    )
    add_test(NAME native.image_content_hash COMMAND negaflow_image_content_hash_tests)

    add_executable(negaflow_image_file_observation_tests
        tests/Native.UnitTests/image_file_observation_tests.cpp
    )
    target_link_libraries(
        negaflow_image_file_observation_tests
        PRIVATE negaflow_imageio negaflow_project_options
    )
    add_test(
        NAME native.image_file_observation
        COMMAND negaflow_image_file_observation_tests
    )

    add_executable(negaflow_output_color_space_tests
        tests/Native.UnitTests/output_color_space_tests.cpp
    )
    target_link_libraries(
        negaflow_output_color_space_tests
        PRIVATE negaflow_color negaflow_project_options
    )
    add_test(NAME native.output_color_space COMMAND negaflow_output_color_space_tests)

    add_executable(negaflow_gamut_check_tests
        tests/Native.UnitTests/gamut_check_tests.cpp
    )
    target_link_libraries(
        negaflow_gamut_check_tests
        PRIVATE negaflow_color negaflow_project_options
    )
    add_test(NAME native.gamut_check COMMAND negaflow_gamut_check_tests)

    add_executable(negaflow_input_gamma_profile_tests tests/Native.UnitTests/input_gamma_profile_tests.cpp)
    target_link_libraries(negaflow_input_gamma_profile_tests PRIVATE negaflow_imaging negaflow_project_options)
    add_test(NAME native.input_gamma_profile COMMAND negaflow_input_gamma_profile_tests)
    add_executable(negaflow_input_gamma_estimator_tests tests/Native.UnitTests/input_gamma_estimator_tests.cpp)
    target_link_libraries(negaflow_input_gamma_estimator_tests PRIVATE negaflow_color negaflow_project_options)
    add_test(NAME native.input_gamma_estimator COMMAND negaflow_input_gamma_estimator_tests)

    add_executable(negaflow_icc_profile_tests
        tests/Native.UnitTests/icc_profile_tests.cpp
    )
    target_link_libraries(
        negaflow_icc_profile_tests
        PRIVATE negaflow_color negaflow_project_options
    )
    add_test(NAME native.icc_profile COMMAND negaflow_icc_profile_tests)

    add_executable(negaflow_soft_proof_tests
        tests/Native.UnitTests/soft_proof_tests.cpp
    )
    target_link_libraries(
        negaflow_soft_proof_tests
        PRIVATE negaflow_color negaflow_project_options
    )
    add_test(NAME native.soft_proof COMMAND negaflow_soft_proof_tests)

    add_executable(negaflow_srgb_transfer_tests
        tests/Native.UnitTests/srgb_transfer_tests.cpp
    )
    target_link_libraries(
        negaflow_srgb_transfer_tests
        PRIVATE negaflow_color negaflow_project_options
    )
    add_test(NAME native.srgb_transfer COMMAND negaflow_srgb_transfer_tests)

    add_executable(negaflow_working_to_srgb16_tests
        tests/Native.UnitTests/working_to_srgb16_tests.cpp
    )
    target_link_libraries(
        negaflow_working_to_srgb16_tests
        PRIVATE negaflow_output negaflow_project_options
    )
    add_test(NAME native.working_to_srgb16 COMMAND negaflow_working_to_srgb16_tests)

    add_executable(negaflow_wic_png_export_tests
        tests/Native.UnitTests/wic_png_export_tests.cpp
    )
    target_link_libraries(
        negaflow_wic_png_export_tests
        PRIVATE negaflow_output negaflow_imaging negaflow_project_options
    )
    target_include_directories(
        negaflow_wic_png_export_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output"
    )
    add_test(NAME native.wic_png_export COMMAND negaflow_wic_png_export_tests)

    add_executable(negaflow_print_sheet_publish_tests
        tests/Native.UnitTests/print_sheet_publish_tests.cpp
    )
    target_link_libraries(
        negaflow_print_sheet_publish_tests
        PRIVATE negaflow_output negaflow_color negaflow_project_options
    )
    target_include_directories(
        negaflow_print_sheet_publish_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output"
    )
    add_test(NAME native.print_sheet_publish COMMAND negaflow_print_sheet_publish_tests)

    add_executable(negaflow_wic_jpeg_export_tests
        tests/Native.UnitTests/wic_jpeg_export_tests.cpp
    )
    target_link_libraries(
        negaflow_wic_jpeg_export_tests
        PRIVATE negaflow_output negaflow_imaging negaflow_project_options
    )
    target_include_directories(
        negaflow_wic_jpeg_export_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output"
    )
    add_test(NAME native.wic_jpeg_export COMMAND negaflow_wic_jpeg_export_tests)

    add_executable(negaflow_wic_tiff_export_tests
        tests/Native.UnitTests/wic_tiff_export_tests.cpp
    )
    target_link_libraries(
        negaflow_wic_tiff_export_tests
        PRIVATE negaflow_output negaflow_project_options
    )
    target_include_directories(
        negaflow_wic_tiff_export_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output"
    )
    add_test(NAME native.wic_tiff_export COMMAND negaflow_wic_tiff_export_tests)

    add_executable(negaflow_dng_tiff_block_tests
        tests/Native.UnitTests/dng_tiff_block_tests.cpp
    )
    target_link_libraries(
        negaflow_dng_tiff_block_tests
        PRIVATE negaflow_output negaflow_project_options
    )
    target_include_directories(
        negaflow_dng_tiff_block_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output"
    )
    add_test(NAME native.dng_tiff_block COMMAND negaflow_dng_tiff_block_tests)

    add_executable(negaflow_dng_linear_export_tests
        tests/Native.UnitTests/dng_linear_export_tests.cpp
    )
    target_link_libraries(
        negaflow_dng_linear_export_tests
        PRIVATE negaflow_output negaflow_project_options
    )
    target_include_directories(
        negaflow_dng_linear_export_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output"
    )
    add_test(NAME native.dng_linear_export COMMAND negaflow_dng_linear_export_tests)

    # ??臾띠쓬? `aaedfe7` ?먯꽌 God object 瑜?履쇨컻硫?`ManualNegative/` 濡??섎돇?덈뒗???ш린?? # ?깅줉?섏? ?딆븘 洹몃븣遺??留곹겕媛 源⑥졇 ?덉뿀?듬땲?? ?ㅻⅨ 遺꾪븷 臾띠쓬怨?媛숈? 諛⑹떇?쇰줈 ?듬땲??
    add_executable(negaflow_manual_negative_developer_tests
        tests/Native.UnitTests/manual_negative_developer_tests.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_test_support.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_vibrance_tests.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_preset_tests.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_develop_tests.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_auto_base_tests.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_failure_tests.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_input_gamma_tests.cpp
        tests/Native.UnitTests/ManualNegative/manual_negative_channel_range_tests.cpp
    )
    target_include_directories(
        negaflow_manual_negative_developer_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/ManualNegative"
    )
    target_link_libraries(
        negaflow_manual_negative_developer_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.manual_negative_developer COMMAND negaflow_manual_negative_developer_tests)

    add_executable(negaflow_film_base_picker_tests
        tests/Native.UnitTests/film_base_picker_tests.cpp
    )
    target_link_libraries(
        negaflow_film_base_picker_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.film_base_picker COMMAND negaflow_film_base_picker_tests)

    add_executable(negaflow_neutral_white_balance_picker_tests
        tests/Native.UnitTests/neutral_white_balance_picker_tests.cpp
    )
    target_link_libraries(
        negaflow_neutral_white_balance_picker_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.neutral_white_balance_picker COMMAND negaflow_neutral_white_balance_picker_tests)

    add_executable(negaflow_auto_negative_base_rebate_tests
        tests/Native.UnitTests/auto_negative_base_rebate_tests.cpp
    )
    target_link_libraries(
        negaflow_auto_negative_base_rebate_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    # 구조길의 조각들은 공개 헤더가 아닙니다. 계약을 조각마다 걸어 두려면 그 헤더가 필요합니다.
    target_include_directories(
        negaflow_auto_negative_base_rebate_tests
        PRIVATE src/Native/imaging
    )
    add_test(
        NAME native.auto_negative_base_rebate
        COMMAND negaflow_auto_negative_base_rebate_tests
    )

    add_executable(negaflow_film_base_measurement_diagnostics_tests
        tests/Native.UnitTests/film_base_measurement_diagnostics_tests.cpp
    )
    target_link_libraries(
        negaflow_film_base_measurement_diagnostics_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.film_base_measurement_diagnostics
        COMMAND negaflow_film_base_measurement_diagnostics_tests
    )

    add_executable(negaflow_gpu_device_tests
        tests/Native.UnitTests/gpu_device_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_device_tests
        PRIVATE negaflow_gpu negaflow_project_options
    )
    add_test(NAME native.gpu_device COMMAND negaflow_gpu_device_tests)

    add_executable(negaflow_gpu_working_image_tests
        tests/Native.UnitTests/gpu_working_image_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_working_image_tests
        PRIVATE negaflow_gpu negaflow_core negaflow_project_options
    )
    target_include_directories(negaflow_gpu_working_image_tests PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/gpu")
    add_test(NAME native.gpu_working_image COMMAND negaflow_gpu_working_image_tests)

    add_executable(negaflow_gpu_tone_kernel_tests
        tests/Native.UnitTests/gpu_tone_kernel_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_tone_kernel_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_tone_kernels COMMAND negaflow_gpu_tone_kernel_tests)

    add_executable(negaflow_gpu_color_kernel_tests
        tests/Native.UnitTests/gpu_color_kernel_tests.cpp
        tests/Native.UnitTests/GpuColorKernels/gpu_color_kernel_test_support.cpp
        tests/Native.UnitTests/GpuColorKernels/gpu_color_grade_tests.cpp
        tests/Native.UnitTests/GpuColorKernels/gpu_color_mixer_tests.cpp
        tests/Native.UnitTests/GpuColorKernels/gpu_primary_calibration_tests.cpp
        tests/Native.UnitTests/GpuColorKernels/gpu_bw_toning_tests.cpp
        tests/Native.UnitTests/GpuColorKernels/gpu_digital_bw_film_tests.cpp
    )
    target_include_directories(
        negaflow_gpu_color_kernel_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/GpuColorKernels"
    )
    target_link_libraries(
        negaflow_gpu_color_kernel_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_color_kernels COMMAND negaflow_gpu_color_kernel_tests)

    add_executable(negaflow_gpu_negative_invert_tests
        tests/Native.UnitTests/gpu_negative_invert_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_negative_invert_tests
        PRIVATE negaflow_gpu negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_negative_invert COMMAND negaflow_gpu_negative_invert_tests)

    add_executable(negaflow_gpu_stage_kernel_tests
        tests/Native.UnitTests/gpu_stage_kernel_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_stage_kernel_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_stage_kernels COMMAND negaflow_gpu_stage_kernel_tests)

    add_executable(negaflow_gpu_local_contrast_tests
        tests/Native.UnitTests/gpu_local_contrast_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_local_contrast_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_local_contrast COMMAND negaflow_gpu_local_contrast_tests)

    add_executable(negaflow_gpu_neighborhood_tests
        tests/Native.UnitTests/gpu_neighborhood_tests.cpp
        tests/Native.UnitTests/GpuNeighborhood/gpu_neighborhood_test_support.cpp
        tests/Native.UnitTests/GpuNeighborhood/gpu_box_blur_tests.cpp
        tests/Native.UnitTests/GpuNeighborhood/gpu_gaussian_tests.cpp
        tests/Native.UnitTests/GpuNeighborhood/gpu_median3_tests.cpp
        tests/Native.UnitTests/GpuNeighborhood/gpu_mip_halve_tests.cpp
        tests/Native.UnitTests/GpuNeighborhood/gpu_guided_filter_tests.cpp
    )
    target_include_directories(
        negaflow_gpu_neighborhood_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/GpuNeighborhood"
    )
    target_link_libraries(
        negaflow_gpu_neighborhood_tests
        PRIVATE negaflow_gpu negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_neighborhood COMMAND negaflow_gpu_neighborhood_tests)

    # 크래시 기록기를 같이 넣습니다. 이 시험은 2026-08-19 에 27회 중 3회
    # SegFault 로 죽었는데, 시험 실행 파일은 `negaflow_native` 를 링크하지 않아
    # DLL 안의 VEH 기록기가 없었습니다. 그래서 스택을 한 번도 못 잡았습니다.
    # 다시 죽으면 이번에는 `%LOCALAPPDATA%/Negaflow/Logs/native-crash.txt` 에
    # 남고, `scripts/symbolize-rva.ps1 -Module <이 exe>` 로 함수·줄을 봅니다.
    add_executable(negaflow_gpu_film_scan_tests
        tests/Native.UnitTests/gpu_film_scan_tests.cpp
        tests/Native.UnitTests/GpuFilmScan/gpu_film_scan_chain.cpp
        src/Native/abi/support/crash_log.cpp
    )
    target_include_directories(
        negaflow_gpu_film_scan_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/GpuFilmScan"
    )
    target_link_libraries(
        negaflow_gpu_film_scan_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_film_scan COMMAND negaflow_gpu_film_scan_tests)

    add_executable(negaflow_gpu_digital_halation_tests
        tests/Native.UnitTests/gpu_digital_halation_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_digital_halation_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_digital_halation COMMAND negaflow_gpu_digital_halation_tests)

    add_executable(negaflow_gpu_digital_film_grain_tests
        tests/Native.UnitTests/gpu_digital_film_grain_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_digital_film_grain_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(
        NAME native.gpu_digital_film_grain
        COMMAND negaflow_gpu_digital_film_grain_tests)

    add_executable(negaflow_gpu_digital_film_color_preset_tests
        tests/Native.UnitTests/gpu_digital_film_color_preset_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_digital_film_color_preset_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(
        NAME native.gpu_digital_film_color_preset
        COMMAND negaflow_gpu_digital_film_color_preset_tests)

    add_executable(negaflow_gpu_film_emulation_cube_tests
        tests/Native.UnitTests/gpu_film_emulation_cube_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_film_emulation_cube_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(
        NAME native.gpu_film_emulation_cube
        COMMAND negaflow_gpu_film_emulation_cube_tests)

    add_executable(negaflow_gpu_film_emulation_acutance_tests
        tests/Native.UnitTests/gpu_film_emulation_acutance_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_film_emulation_acutance_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(
        NAME native.gpu_film_emulation_acutance
        COMMAND negaflow_gpu_film_emulation_acutance_tests)

    add_executable(negaflow_gpu_vibrance_tests
        tests/Native.UnitTests/gpu_vibrance_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_vibrance_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_vibrance COMMAND negaflow_gpu_vibrance_tests)

    add_executable(negaflow_gpu_scanner_target_grade_tests
        tests/Native.UnitTests/gpu_scanner_target_grade_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_scanner_target_grade_tests
        PRIVATE negaflow_pipeline negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(
        NAME native.gpu_scanner_target_grade
        COMMAND negaflow_gpu_scanner_target_grade_tests)

    add_executable(negaflow_gpu_noritsu_texture_tests
        tests/Native.UnitTests/gpu_noritsu_texture_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_noritsu_texture_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.gpu_noritsu_texture
        COMMAND negaflow_gpu_noritsu_texture_tests)

    add_executable(negaflow_gpu_texture_grain_tests
        tests/Native.UnitTests/gpu_texture_grain_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_texture_grain_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.gpu_texture_grain
        COMMAND negaflow_gpu_texture_grain_tests)

    add_executable(negaflow_gpu_channel_clipping_overlay_tests
        tests/Native.UnitTests/gpu_channel_clipping_overlay_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_channel_clipping_overlay_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.gpu_channel_clipping_overlay
        COMMAND negaflow_gpu_channel_clipping_overlay_tests)

    add_executable(negaflow_gpu_area_average_tests
        tests/Native.UnitTests/gpu_area_average_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_area_average_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.gpu_area_average
        COMMAND negaflow_gpu_area_average_tests)

    add_executable(negaflow_gpu_mip_halve_product_tests
        tests/Native.UnitTests/gpu_mip_halve_product_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_mip_halve_product_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.gpu_mip_halve_product
        COMMAND negaflow_gpu_mip_halve_product_tests)

    add_executable(negaflow_gpu_bw_film_look_tests
        tests/Native.UnitTests/gpu_bw_film_look_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_bw_film_look_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.gpu_bw_film_look
        COMMAND negaflow_gpu_bw_film_look_tests)

    add_executable(negaflow_gpu_scratch_angle_tests
        tests/Native.UnitTests/gpu_scratch_angle_tests.cpp
    )
    target_include_directories(
        negaflow_gpu_scratch_angle_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
    )
    target_link_libraries(
        negaflow_gpu_scratch_angle_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.gpu_scratch_angle
        COMMAND negaflow_gpu_scratch_angle_tests)

    add_executable(negaflow_gpu_morphology_tests
        tests/Native.UnitTests/gpu_morphology_tests.cpp
    )
    target_include_directories(
        negaflow_gpu_morphology_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
    )
    target_link_libraries(
        negaflow_gpu_morphology_tests
        PRIVATE negaflow_gpu negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(NAME native.gpu_morphology COMMAND negaflow_gpu_morphology_tests)

    add_executable(negaflow_gpu_morphology_product_tests
        tests/Native.UnitTests/gpu_morphology_product_tests.cpp
    )
    target_include_directories(
        negaflow_gpu_morphology_product_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
    )
    target_link_libraries(
        negaflow_gpu_morphology_product_tests
        PRIVATE negaflow_pipeline negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(
        NAME native.gpu_morphology_product
        COMMAND negaflow_gpu_morphology_product_tests)

    add_executable(negaflow_gpu_accelerator_tests
        tests/Native.UnitTests/gpu_accelerator_tests.cpp
    )
    target_include_directories(
        negaflow_gpu_accelerator_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
    )
    target_link_libraries(
        negaflow_gpu_accelerator_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_imaging negaflow_color negaflow_core
            negaflow_project_options
    )
    add_test(NAME native.gpu_accelerator COMMAND negaflow_gpu_accelerator_tests)

    add_executable(negaflow_gpu_film_look_stage_tests
        tests/Native.UnitTests/gpu_film_look_stage_tests.cpp
    )
    target_link_libraries(
        negaflow_gpu_film_look_stage_tests
        PRIVATE negaflow_pipeline negaflow_imaging negaflow_core negaflow_project_options
    )
    add_test(
        NAME native.gpu_film_look_stage
        COMMAND negaflow_gpu_film_look_stage_tests)

    add_executable(negaflow_tone_pipeline_tests
        tests/Native.UnitTests/tone_pipeline_tests.cpp
    )
    target_include_directories(
        negaflow_tone_pipeline_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_tone_pipeline_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.tone_pipeline COMMAND negaflow_tone_pipeline_tests)

    add_executable(negaflow_point_curve_tests
        tests/Native.UnitTests/point_curve_tests.cpp
    )
    target_include_directories(
        negaflow_point_curve_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_point_curve_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.point_curve COMMAND negaflow_point_curve_tests)

    add_executable(negaflow_color_mixer_tests
        tests/Native.UnitTests/color_mixer_tests.cpp
    )
    target_include_directories(
        negaflow_color_mixer_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_color_mixer_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.color_mixer COMMAND negaflow_color_mixer_tests)

    add_executable(negaflow_color_grading_tests
        tests/Native.UnitTests/color_grading_tests.cpp
    )
    target_include_directories(
        negaflow_color_grading_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_color_grading_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.color_grading COMMAND negaflow_color_grading_tests)

    add_executable(negaflow_color_slider_parity_tests
        tests/Native.UnitTests/color_slider_parity_tests.cpp
    )
    target_link_libraries(
        negaflow_color_slider_parity_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.color_slider_parity COMMAND negaflow_color_slider_parity_tests)

    add_executable(negaflow_custom_color_target_tests tests/Native.UnitTests/custom_color_target_tests.cpp)
    target_link_libraries(negaflow_custom_color_target_tests PRIVATE negaflow_imaging negaflow_project_options)
    add_test(NAME native.custom_color_target COMMAND negaflow_custom_color_target_tests)
    add_executable(negaflow_gpu_custom_color_target_tests tests/Native.UnitTests/gpu_custom_color_target_tests.cpp)
    target_link_libraries(negaflow_gpu_custom_color_target_tests PRIVATE negaflow_pipeline negaflow_project_options)
    add_test(NAME native.gpu_custom_color_target COMMAND negaflow_gpu_custom_color_target_tests)
    set_tests_properties(native.gpu_custom_color_target PROPERTIES SKIP_RETURN_CODE 77)
    add_executable(negaflow_gpu_camera_matrix_tests tests/Native.UnitTests/gpu_camera_matrix_tests.cpp)
    target_link_libraries(negaflow_gpu_camera_matrix_tests PRIVATE negaflow_pipeline negaflow_project_options)
    add_test(NAME native.gpu_camera_matrix COMMAND negaflow_gpu_camera_matrix_tests)
    set_tests_properties(native.gpu_camera_matrix PROPERTIES SKIP_RETURN_CODE 77)

    add_executable(negaflow_primary_calibration_tests
        tests/Native.UnitTests/primary_calibration_tests.cpp
    )
    target_include_directories(
        negaflow_primary_calibration_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_primary_calibration_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.primary_calibration
        COMMAND negaflow_primary_calibration_tests
    )

    add_executable(negaflow_film_emulation_color_tests
        tests/Native.UnitTests/film_emulation_color_tests.cpp
    )
    target_include_directories(
        negaflow_film_emulation_color_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_film_emulation_color_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.film_emulation_color
        COMMAND negaflow_film_emulation_color_tests
    )

    add_executable(negaflow_film_emulation_acutance_tests
        tests/Native.UnitTests/film_emulation_acutance_tests.cpp
    )
    target_include_directories(
        negaflow_film_emulation_acutance_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_film_emulation_acutance_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.film_emulation_acutance
        COMMAND negaflow_film_emulation_acutance_tests
    )

    add_executable(negaflow_working_film_look_tests
        tests/Native.UnitTests/working_film_look_tests.cpp
    )
    target_include_directories(
        negaflow_working_film_look_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_working_film_look_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.working_film_look
        COMMAND negaflow_working_film_look_tests
    )

    add_executable(negaflow_grain_mend_tests
        tests/Native.UnitTests/grain_mend_tests.cpp
        tests/Native.UnitTests/GrainMend/grain_mend_test_support.cpp
        tests/Native.UnitTests/GrainMend/grain_mend_repair_tests.cpp
        tests/Native.UnitTests/GrainMend/grain_mend_protection_tests.cpp
        tests/Native.UnitTests/GrainMend/grain_mend_detection_tests.cpp
        tests/Native.UnitTests/GrainMend/grain_mend_review_tests.cpp
        tests/Native.UnitTests/GrainMend/grain_mend_contract_tests.cpp
    )
    target_include_directories(
        negaflow_grain_mend_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/GrainMend"
    )
    target_link_libraries(
        negaflow_grain_mend_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.grain_mend COMMAND negaflow_grain_mend_tests)

    add_executable(negaflow_flatbed_frame_grid_tests
        tests/Native.UnitTests/flatbed_frame_grid_detector_tests.cpp
    )
    target_link_libraries(
        negaflow_flatbed_frame_grid_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.flatbed_frame_grid
        COMMAND negaflow_flatbed_frame_grid_tests
    )

    add_executable(negaflow_defect_component_repair_tests
        tests/Native.UnitTests/defect_component_repair_tests.cpp
    )
    target_link_libraries(
        negaflow_defect_component_repair_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.defect_component_repair
        COMMAND negaflow_defect_component_repair_tests
    )

    add_executable(negaflow_defect_region_stage_tests
        tests/Native.UnitTests/defect_region_stage_tests.cpp
    )
    target_link_libraries(
        negaflow_defect_region_stage_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.defect_region_stage
        COMMAND negaflow_defect_region_stage_tests
    )

    add_executable(negaflow_defect_infrared_stage_tests
        tests/Native.UnitTests/defect_infrared_stage_tests.cpp
    )
    target_link_libraries(
        negaflow_defect_infrared_stage_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.defect_infrared_stage
        COMMAND negaflow_defect_infrared_stage_tests
    )

    add_executable(negaflow_infrared_defect_detector_tests
        tests/Native.UnitTests/infrared_defect_detector_tests.cpp
    )
    target_link_libraries(
        negaflow_infrared_defect_detector_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    target_include_directories(
        negaflow_infrared_defect_detector_tests
        PRIVATE src/Native/imaging
    )
    add_test(
        NAME native.infrared_defect_detector
        COMMAND negaflow_infrared_defect_detector_tests
    )

    add_executable(negaflow_defect_clone_stamp_tests
        tests/Native.UnitTests/defect_clone_stamp_tests.cpp
    )
    target_link_libraries(
        negaflow_defect_clone_stamp_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    target_include_directories(
        negaflow_defect_clone_stamp_tests
        PRIVATE src/Native/imaging
    )
    add_test(
        NAME native.defect_clone_stamp
        COMMAND negaflow_defect_clone_stamp_tests
    )

    add_executable(negaflow_defect_heal_brush_tests
        tests/Native.UnitTests/defect_heal_brush_tests.cpp
    )
    target_link_libraries(
        negaflow_defect_heal_brush_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.defect_heal_brush
        COMMAND negaflow_defect_heal_brush_tests
    )

    # The pinned FILM-R corpus is downloaded on demand and is not shipped. This
    # executable is intentionally not a default CTest because its 44 pairs are
    # about 438 MB and belong at image-quality checkpoints only.
    add_executable(negaflow_grain_mend_corpus_tests
        tests/Native.UnitTests/grain_mend_corpus_tests.cpp
    )
    target_link_libraries(
        negaflow_grain_mend_corpus_tests
        PRIVATE
            negaflow_imaging
            negaflow_project_options
            windowscodecs
            ole32
    )

    add_executable(negaflow_film_scan_denoise_tests
        tests/Native.UnitTests/film_scan_denoise_tests.cpp
    )
    target_link_libraries(
        negaflow_film_scan_denoise_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.film_scan_denoise
        COMMAND negaflow_film_scan_denoise_tests
    )

    add_executable(negaflow_local_dodge_burn_tests
        tests/Native.UnitTests/local_dodge_burn_tests.cpp
    )
    target_link_libraries(
        negaflow_local_dodge_burn_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.local_dodge_burn
        COMMAND negaflow_local_dodge_burn_tests
    )

    add_executable(negaflow_color_model_tests
        tests/Native.UnitTests/color_model_tests.cpp
    )
    target_link_libraries(
        negaflow_color_model_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.color_model
        COMMAND negaflow_color_model_tests
    )

    add_executable(negaflow_scene_correction_tests
        tests/Native.UnitTests/scene_correction_tests.cpp
    )
    target_link_libraries(
        negaflow_scene_correction_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.scene_correction COMMAND negaflow_scene_correction_tests)

    add_executable(negaflow_rescue_grade_tests
        tests/Native.UnitTests/rescue_grade_tests.cpp
    )
    target_link_libraries(
        negaflow_rescue_grade_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.rescue_grade COMMAND negaflow_rescue_grade_tests)

    add_executable(negaflow_scanner_profile_grade_tests
        tests/Native.UnitTests/scanner_profile_grade_tests.cpp
    )
    target_link_libraries(
        negaflow_scanner_profile_grade_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.scanner_profile_grade
        COMMAND negaflow_scanner_profile_grade_tests
    )

    add_executable(negaflow_scanner_target_grade_tests
        tests/Native.UnitTests/scanner_target_grade_tests.cpp
    )
    target_link_libraries(
        negaflow_scanner_target_grade_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.scanner_target_grade
        COMMAND negaflow_scanner_target_grade_tests
    )

    add_executable(negaflow_texture_stage_tests
        tests/Native.UnitTests/texture_stage_tests.cpp
        tests/Native.UnitTests/TextureStage/texture_stage_test_support.cpp
        tests/Native.UnitTests/TextureStage/texture_stage_control_tests.cpp
        tests/Native.UnitTests/TextureStage/texture_stage_golden_tests.cpp
        tests/Native.UnitTests/TextureStage/detail_enhancement_tests.cpp
    )
    target_include_directories(
        negaflow_texture_stage_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/TextureStage"
    )
    target_link_libraries(
        negaflow_texture_stage_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.texture_stage
        COMMAND negaflow_texture_stage_tests
    )

    add_executable(negaflow_bw_toning_tests
        tests/Native.UnitTests/bw_toning_tests.cpp
    )
    target_link_libraries(
        negaflow_bw_toning_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.bw_toning COMMAND negaflow_bw_toning_tests)

    add_executable(negaflow_camera_scan_measurement_tests
        tests/Native.UnitTests/camera_scan_measurement_tests.cpp
    )
    target_link_libraries(
        negaflow_camera_scan_measurement_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.camera_scan_measurement COMMAND negaflow_camera_scan_measurement_tests)

    add_executable(negaflow_camera_scan_pipeline_region_tests
        tests/Native.UnitTests/camera_scan_pipeline_region_tests.cpp
    )
    target_include_directories(
        negaflow_camera_scan_pipeline_region_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
    )
    target_link_libraries(
        negaflow_camera_scan_pipeline_region_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.camera_scan_pipeline_region
        COMMAND negaflow_camera_scan_pipeline_region_tests
    )

    add_executable(negaflow_analysis_region_tests
        tests/Native.UnitTests/analysis_region_tests.cpp
    )
    target_link_libraries(
        negaflow_analysis_region_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.analysis_region COMMAND negaflow_analysis_region_tests)

    add_executable(negaflow_image_transform_tests
        tests/Native.UnitTests/image_transform_tests.cpp
    )
    target_link_libraries(
        negaflow_image_transform_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.image_transform COMMAND negaflow_image_transform_tests)

    add_executable(negaflow_working_image_resample_tests
        tests/Native.UnitTests/working_image_resample_tests.cpp
    )
    target_link_libraries(
        negaflow_working_image_resample_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.working_image_resample
        COMMAND negaflow_working_image_resample_tests
    )

    add_executable(negaflow_preview_proxy_cache_tests
        tests/Native.UnitTests/preview_proxy_cache_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    add_executable(negaflow_preview_scene_measurement_memo_tests
        tests/Native.UnitTests/preview_scene_measurement_memo_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_preview_scene_measurement_memo_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
    )
    target_link_libraries(
        negaflow_preview_scene_measurement_memo_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.preview_scene_measurement_memo
        COMMAND negaflow_preview_scene_measurement_memo_tests
    )
    add_executable(negaflow_negative_output_tone_routing_tests
        tests/Native.UnitTests/negative_output_tone_routing_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_negative_output_tone_routing_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_negative_output_tone_routing_tests
        PRIVATE negaflow_pipeline negaflow_imageio negaflow_project_options
    )
    add_test(
        NAME native.negative_output_tone_routing
        COMMAND negaflow_negative_output_tone_routing_tests
    )
    add_executable(negaflow_decoded_source_store_tests tests/Native.UnitTests/decoded_source_store_tests.cpp)
    target_include_directories(negaflow_decoded_source_store_tests PRIVATE src/Native/pipeline)
    target_link_libraries(negaflow_decoded_source_store_tests PRIVATE negaflow_pipeline negaflow_project_options)
    add_test(NAME native.decoded_source_store COMMAND negaflow_decoded_source_store_tests)
    target_include_directories(
        negaflow_preview_proxy_cache_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_preview_proxy_cache_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.preview_proxy_cache
        COMMAND negaflow_preview_proxy_cache_tests
    )

    add_executable(negaflow_preview_gpu_parity_tests
        tests/Native.UnitTests/preview_gpu_parity_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_preview_gpu_parity_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_preview_gpu_parity_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.preview_gpu_parity
        COMMAND negaflow_preview_gpu_parity_tests
    )
    set_tests_properties(native.preview_gpu_parity PROPERTIES SKIP_RETURN_CODE 77)

    add_executable(negaflow_print_proxy_base_tests
        tests/Native.UnitTests/print_proxy_base_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_print_proxy_base_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_print_proxy_base_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.print_proxy_base
        COMMAND negaflow_print_proxy_base_tests
    )

    add_executable(negaflow_memory_budget_tests
        tests/Native.UnitTests/memory_budget_tests.cpp
    )
    target_include_directories(
        negaflow_memory_budget_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
    )
    target_link_libraries(
        negaflow_memory_budget_tests
        PRIVATE
            negaflow_pipeline
            negaflow_gpu
            negaflow_imageio
            negaflow_imaging
            negaflow_output
            negaflow_core
            negaflow_project_options
    )
    add_test(
        NAME native.memory_budget
        COMMAND negaflow_memory_budget_tests
    )

    add_executable(negaflow_preview_raw_store_tests
        tests/Native.UnitTests/preview_raw_store_tests.cpp
        tests/Native.UnitTests/grain_mend_memory_probe.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_preview_raw_store_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
    )
    target_link_libraries(
        negaflow_preview_raw_store_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.preview_raw_store
        COMMAND negaflow_preview_raw_store_tests
    )

    add_executable(negaflow_gpu_resident_budget_tests
        tests/Native.UnitTests/gpu_resident_budget_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_gpu_resident_budget_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_gpu_resident_budget_tests
        PRIVATE negaflow_pipeline negaflow_gpu negaflow_project_options
    )
    add_test(
        NAME native.gpu_resident_budget
        COMMAND negaflow_gpu_resident_budget_tests
    )

    add_executable(negaflow_scanner_target_slider_order_tests
        tests/Native.UnitTests/scanner_target_slider_order_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_scanner_target_slider_order_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_scanner_target_slider_order_tests
        PRIVATE negaflow_pipeline negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.scanner_target_slider_order
        COMMAND negaflow_scanner_target_slider_order_tests
    )

    add_executable(negaflow_preview_auto_levels_stress_tests
        tests/Native.UnitTests/preview_auto_levels_stress_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_preview_auto_levels_stress_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/pipeline"
    )
    target_link_libraries(
        negaflow_preview_auto_levels_stress_tests
        PRIVATE negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME native.preview_auto_levels_stress
        COMMAND negaflow_preview_auto_levels_stress_tests
    )

    add_executable(negaflow_digital_film_material_tests
        tests/Native.UnitTests/digital_film_material_tests.cpp
    )
    target_link_libraries(
        negaflow_digital_film_material_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.digital_film_material
        COMMAND negaflow_digital_film_material_tests
    )

    add_executable(negaflow_digital_bw_film_look_tests
        tests/Native.UnitTests/digital_bw_film_look_tests.cpp
    )
    target_link_libraries(
        negaflow_digital_bw_film_look_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(
        NAME native.digital_bw_film_look
        COMMAND negaflow_digital_bw_film_look_tests
    )

    add_executable(negaflow_film_look_command_support_tests
        tests/Native.UnitTests/film_look_command_support_tests.cpp
        src/Cli/commands/film_look_command_support.cpp
    )
    target_include_directories(
        negaflow_film_look_command_support_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Cli/commands"
    )
    target_link_libraries(
        negaflow_film_look_command_support_tests
        PRIVATE negaflow_imaging negaflow_pipeline negaflow_project_options
    )
    add_test(
        NAME cli.film_look_command_support
        COMMAND negaflow_film_look_command_support_tests
    )

    add_executable(negaflow_auto_adjust_tests
        tests/Native.UnitTests/auto_adjust_tests.cpp
    )
    target_link_libraries(
        negaflow_auto_adjust_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.auto_adjust COMMAND negaflow_auto_adjust_tests)

    add_executable(negaflow_auto_tone_closed_loop_tests
        tests/Native.UnitTests/auto_tone_closed_loop_tests.cpp
    )
    target_link_libraries(
        negaflow_auto_tone_closed_loop_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.auto_tone_closed_loop COMMAND negaflow_auto_tone_closed_loop_tests)

    add_executable(negaflow_channel_headroom_tests
        tests/Native.UnitTests/channel_headroom_tests.cpp
    )
    target_link_libraries(
        negaflow_channel_headroom_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.channel_headroom COMMAND negaflow_channel_headroom_tests)

    add_executable(negaflow_display_gamut_map_tests
        tests/Native.UnitTests/display_gamut_map_tests.cpp
    )
    target_link_libraries(
        negaflow_display_gamut_map_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.display_gamut_map COMMAND negaflow_display_gamut_map_tests)

    add_executable(negaflow_pixel_buffer_tests
        tests/Native.UnitTests/pixel_buffer_tests.cpp
    )
    target_link_libraries(
        negaflow_pixel_buffer_tests
        PRIVATE negaflow_core negaflow_project_options
    )
    add_test(NAME native.pixel_buffer COMMAND negaflow_pixel_buffer_tests)

    add_executable(negaflow_defect_encoded_plane_tests
        tests/Native.UnitTests/defect_encoded_plane_tests.cpp
    )
    target_include_directories(
        negaflow_defect_encoded_plane_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
    )
    target_link_libraries(
        negaflow_defect_encoded_plane_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.defect_encoded_plane COMMAND negaflow_defect_encoded_plane_tests)

    add_executable(negaflow_parallel_rows_tests
        tests/Native.UnitTests/parallel_rows_tests.cpp
    )
    target_link_libraries(
        negaflow_parallel_rows_tests
        PRIVATE negaflow_core negaflow_project_options
    )
    add_test(NAME native.parallel_rows COMMAND negaflow_parallel_rows_tests)

    add_executable(negaflow_process_cpu_time_tests
        tests/Native.UnitTests/process_cpu_time_tests.cpp
        src/Cli/commands/process_cpu_time.cpp
    )
    target_include_directories(
        negaflow_process_cpu_time_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Cli/commands"
    )
    target_link_libraries(
        negaflow_process_cpu_time_tests
        PRIVATE negaflow_project_options
    )
    add_test(NAME native.process_cpu_time COMMAND negaflow_process_cpu_time_tests)

    add_executable(negaflow_working_image_report_tests
        tests/Native.UnitTests/working_image_report_tests.cpp
        src/Cli/commands/working_image_report.cpp
    )
    target_include_directories(
        negaflow_working_image_report_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/src/Cli/commands"
    )
    target_link_libraries(
        negaflow_working_image_report_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    add_test(NAME native.working_image_report COMMAND negaflow_working_image_report_tests)

    add_executable(negaflow_scanner_to_working_tests
        tests/Native.UnitTests/scanner_to_working_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_scanner_to_working_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
    )
    target_link_libraries(
        negaflow_scanner_to_working_tests
        PRIVATE negaflow_imaging negaflow_project_options
    )
    # The reference macOS checkout owns this scan; it is read, never written. The path
    # used to be one segment short, which silently degraded every real-TIFF test to its
    # synthetic-only branch ??the checks looked like they were running and were not.
    set(
        NEGAFLOW_SOURCE_TIFF_FIXTURE
        "${CMAKE_CURRENT_SOURCE_DIR}/../negaflow-mac/Sources/ScannerKit/Resources/Frame.tiff"
    )
    if(EXISTS "${NEGAFLOW_SOURCE_TIFF_FIXTURE}")
        add_test(
            NAME native.scanner_to_working
            COMMAND negaflow_scanner_to_working_tests "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
    else()
        add_test(NAME native.scanner_to_working COMMAND negaflow_scanner_to_working_tests)
    endif()

    add_executable(negaflow_output_icc_transform_tests
        tests/Native.UnitTests/output_icc_transform_tests.cpp
    )
    target_include_directories(
        negaflow_output_icc_transform_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/output"
    )
    target_link_libraries(
        negaflow_output_icc_transform_tests
        PRIVATE negaflow_output negaflow_imaging negaflow_color negaflow_project_options
    )
    add_test(NAME native.output_icc_transform COMMAND negaflow_output_icc_transform_tests)

    add_executable(negaflow_display_color_lut_tests
        tests/Native.UnitTests/display_color_lut_tests.cpp
    )
    target_link_libraries(
        negaflow_display_color_lut_tests
        PRIVATE negaflow_imaging negaflow_color negaflow_project_options
    )
    add_test(NAME native.display_color_lut COMMAND negaflow_display_color_lut_tests)

    add_executable(negaflow_colorsync_icm_parity_tests
        tests/Native.UnitTests/colorsync_icm_parity_tests.cpp
    )
    target_include_directories(
        negaflow_colorsync_icm_parity_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imaging"
    )
    target_link_libraries(
        negaflow_colorsync_icm_parity_tests
        PRIVATE negaflow_imaging negaflow_color negaflow_core negaflow_project_options bcrypt
    )
    add_test(
        NAME native.colorsync_icm_parity
        COMMAND negaflow_colorsync_icm_parity_tests
    )

    add_executable(negaflow_colorsync_icm_develop_impact_tests
        tests/Native.UnitTests/colorsync_icm_develop_impact_tests.cpp
    )
    target_include_directories(
        negaflow_colorsync_icm_develop_impact_tests
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_colorsync_icm_develop_impact_tests
        PRIVATE negaflow_imaging negaflow_color negaflow_project_options
    )
    add_test(
        NAME native.colorsync_icm_develop_impact
        COMMAND negaflow_colorsync_icm_develop_impact_tests
    )

    add_executable(negaflow_scanner_stream_parity
        tests/Native.IntegrationTests/scanner_stream_parity.cpp
    )
    target_link_libraries(
        negaflow_scanner_stream_parity
        PRIVATE negaflow_imaging negaflow_project_options
    )
    if(EXISTS "${NEGAFLOW_SOURCE_TIFF_FIXTURE}")
        add_test(
            NAME native.scanner_stream_parity
            COMMAND negaflow_scanner_stream_parity "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
        set_tests_properties(
            native.scanner_stream_parity
            PROPERTIES PASS_REGULAR_EXPRESSION "\"exact_pixels_equal\":true"
        )
    endif()

    add_executable(negaflow_conformance
        tests/Native.ConformanceTests/scalar_conformance.cpp
    )
    target_include_directories(
        negaflow_conformance
        PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/v1"
    )
    target_link_libraries(
        negaflow_conformance
        PRIVATE negaflow_imaging negaflow_project_options
    )
    set_target_properties(negaflow_conformance PROPERTIES OUTPUT_NAME "negaflow-conformance")
    add_test(NAME native.scalar_conformance COMMAND negaflow_conformance)
    set_tests_properties(
        native.scalar_conformance
        PROPERTIES PASS_REGULAR_EXPRESSION "\"status\":\"ok\""
    )

    add_test(NAME cli.build_info COMMAND negaflow_cli --build-info)
    set_tests_properties(
        cli.build_info
        PROPERTIES PASS_REGULAR_EXPRESSION "\"status\":\"ok\""
    )
    add_test(
        NAME cli.negative_invert
        COMMAND negaflow_cli --negative-invert 0.72 0.72 1.55 color
    )
    set_tests_properties(
        cli.negative_invert
        PROPERTIES PASS_REGULAR_EXPRESSION "\"algorithm_version\":\"shoulder-print-response-v4\""
    )

    add_executable(negaflow_native_camera_raw_tests tests/Native.UnitTests/native_camera_raw_tests.cpp)
    target_link_libraries(negaflow_native_camera_raw_tests PRIVATE negaflow_pipeline negaflow_gpu negaflow_project_options)
    add_test(NAME native.camera_native_raw COMMAND negaflow_native_camera_raw_tests
        "${CMAKE_CURRENT_SOURCE_DIR}/../negaflow-mac/Tests/ChromabaseTests/Fixtures/CameraNativeRaw.dng")

    add_executable(negaflow_libraw_preview_reduce_tests
        tests/Native.UnitTests/libraw_preview_reduce_tests.cpp
    )
    target_link_libraries(
        negaflow_libraw_preview_reduce_tests
        PRIVATE negaflow_imageio negaflow_project_options
    )
    add_test(
        NAME native.libraw_preview_reduce
        COMMAND negaflow_libraw_preview_reduce_tests
    )

    add_executable(negaflow_linear_dng_mapped_tests
        tests/Native.UnitTests/linear_dng_mapped_tests.cpp
    )
    target_link_libraries(
        negaflow_linear_dng_mapped_tests
        PRIVATE negaflow_imageio negaflow_project_options
    )
    add_test(
        NAME native.linear_dng_mapped
        COMMAND negaflow_linear_dng_mapped_tests
    )

    add_executable(negaflow_wic_tiff_decoder_tests
        tests/Native.UnitTests/wic_tiff_decoder_tests.cpp
        tests/Native.UnitTests/WicTiffDecoder/wic_tiff_decoder_test_support.cpp
        tests/Native.UnitTests/WicTiffDecoder/wic_tiff_decoder_lzw_tests.cpp
        tests/Native.UnitTests/WicTiffDecoder/wic_tiff_decoder_stream_tests.cpp
        tests/Native.UnitTests/WicTiffDecoder/tiff_file_bytes_tests.cpp
        tests/fixtures/tiff/synthetic_wic_tiff.cpp
    )
    target_include_directories(
        negaflow_wic_tiff_decoder_tests
        PRIVATE
            "${CMAKE_CURRENT_SOURCE_DIR}/src/Native/imageio"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures/tiff"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/Native.UnitTests/WicTiffDecoder"
    )
    target_link_libraries(
        negaflow_wic_tiff_decoder_tests
        PRIVATE negaflow_imageio negaflow_project_options
    )
    if(EXISTS "${NEGAFLOW_SOURCE_TIFF_FIXTURE}")
        add_test(
            NAME native.wic_tiff_decode
            COMMAND negaflow_wic_tiff_decoder_tests "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
        add_test(
            NAME cli.probe_tiff
            COMMAND negaflow_cli --probe-tiff "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
        set_tests_properties(
            cli.probe_tiff
            PROPERTIES PASS_REGULAR_EXPRESSION "\"operation\":\"probe_tiff\""
        )
        add_test(
            NAME cli.decode_tiff_wic
            COMMAND negaflow_cli --decode-tiff-wic "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
        set_tests_properties(
            cli.decode_tiff_wic
            PROPERTIES PASS_REGULAR_EXPRESSION "\"operation\":\"decode_tiff_wic\""
        )
        add_test(
            NAME cli.prepare_scanner_tiff
            COMMAND negaflow_cli --prepare-scanner-tiff "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
        set_tests_properties(
            cli.prepare_scanner_tiff
            PROPERTIES PASS_REGULAR_EXPRESSION "\"operation\":\"prepare_scanner_tiff\""
        )
        add_test(
            NAME cli.sha256_image
            COMMAND negaflow_cli --sha256-image "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
        set_tests_properties(
            cli.sha256_image
            PROPERTIES PASS_REGULAR_EXPRESSION "\"operation\":\"sha256_image\""
        )
        add_test(
            NAME cli.develop_negative_tiff
            COMMAND negaflow_cli --develop-negative-tiff
                "${NEGAFLOW_SOURCE_TIFF_FIXTURE}" 0.72 0.32 0.15 color
        )
        set_tests_properties(
            cli.develop_negative_tiff
            PROPERTIES PASS_REGULAR_EXPRESSION
                "\"algorithm_version\":\"shoulder-print-response-v4\".*\"statistics_full_frame_scan_count\":2"
        )
        add_test(
            NAME cli.develop_negative_tiff_tone
            COMMAND negaflow_cli --develop-negative-tiff
                "${NEGAFLOW_SOURCE_TIFF_FIXTURE}" 0.72 0.32 0.15 color
                0.75 0.35 0.30 -0.25 0.20 0.40
        )
        set_tests_properties(
            cli.develop_negative_tiff_tone
            PROPERTIES PASS_REGULAR_EXPRESSION
                "\"pixel_fingerprint_algorithm\":\"fnv1a64-rgba32f-bits-le-v1\".*\"statistics_full_frame_scan_count\":3"
        )
        add_test(
            NAME cli.develop_negative_tiff_film_look
            COMMAND negaflow_cli --develop-negative-tiff
                "${NEGAFLOW_SOURCE_TIFF_FIXTURE}" 0.72 0.32 0.15 color
                film_scan velvia_50 0.73
        )
        set_tests_properties(
            cli.develop_negative_tiff_film_look
            PROPERTIES PASS_REGULAR_EXPRESSION
                # A film scan runs the Film Look as identity, so it adds no
                # statistics pass: scanner-to-working and develop only.
                "\"film_look_arguments_explicit\":true.*\"film_look_route\":\"identity\".*\"film_color_applied\":false.*\"film_acutance_applied\":false.*\"statistics_full_frame_scan_count\":2"
        )
        add_test(
            NAME cli.develop_negative_tiff_tone_film_look
            COMMAND negaflow_cli --develop-negative-tiff
                "${NEGAFLOW_SOURCE_TIFF_FIXTURE}" 0.72 0.32 0.15 color
                0.75 0.35 0.30 -0.25 0.20 0.40
                film_scan velvia_50 0.73
        )
        set_tests_properties(
            cli.develop_negative_tiff_tone_film_look
            PROPERTIES PASS_REGULAR_EXPRESSION
                # Tone adds the one extra pass; the identity Film Look adds none.
                "\"film_look_arguments_explicit\":true.*\"film_look_route\":\"identity\".*\"film_color_applied\":false.*\"film_acutance_applied\":false.*\"tone_arguments_explicit\":true.*\"statistics_full_frame_scan_count\":3"
        )
        add_test(
            NAME native.develop_export_abi
            COMMAND negaflow_develop_export_abi_tests "${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
        )
        add_test(
            NAME cli.export_developed_tiff_film_look
            COMMAND ${CMAKE_COMMAND}
                "-DCLI=$<TARGET_FILE:negaflow_cli>"
                "-DSOURCE=${NEGAFLOW_SOURCE_TIFF_FIXTURE}"
                "-DOUTPUT_DIR=${CMAKE_CURRENT_BINARY_DIR}/verification/$<CONFIG>"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/tests/CMake/verify_developed_tiff_film_look.cmake"
        )
    else()
        add_test(NAME native.wic_tiff_decode COMMAND negaflow_wic_tiff_decoder_tests)
        # Without the local fixture the ABI still gets its argument and refusal
        # contract checked; only the full develop is skipped.
        add_test(
            NAME native.develop_export_abi
            COMMAND negaflow_develop_export_abi_tests
        )
    endif()
endif()
