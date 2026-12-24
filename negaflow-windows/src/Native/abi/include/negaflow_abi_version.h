#pragma once

#include <stdint.h>

/* Minor rises when exports are added; major would rise on a breaking change.
   0.2 added nf_develop_export_v1, 0.3 nf_get_tone_limits_v1,
   0.4 nf_get_negative_limits_v1, 0.5 nf_develop_preview_v1, 0.6 base-mode v2
   preview/export, 0.8 expanded automatic base provenance, and 0.9 Basic Tone v3
   preview/export, 0.14 GrainMend strength v8 preview/export, and 0.15
   FilmScanDenoise v9 preview/export, 0.16 Texture v10 preview/export, and 0.17
   B&W toning plus ImageTransform v11 preview/export, 0.18 variable Local
   Dodge/Burn v12, ColorModel v13, scene-correction v14, 0.21 DevelopTarget v15,
   0.22 scanner profile ID v16, 0.23 explicit film polarity v17, and 0.24 bounded
   ordered defect-region edits v18, 0.25 source-bound defect recipes v19, and
   0.26 ordered Clone Stamp recipe transport v20, and 0.27 ordered Brush
   recipe transport v21, and 0.28 caller-owned run state v22 for cooperative
   cancellation and progress, 0.29 automatic tone and white balance, 0.30 soft
   proof on preview, 0.31 persisted IR attenuation replay, 0.32 IR item
   boundaries, 0.33 paired visible/IR detection, 0.34 paired TIFF ingestion, and
   0.35 flatbed frame-grid detection, 0.36 output sharpening, and 0.37 TIFF
   source metadata probing, 0.38 creative primary-calibration v27 preview/export, and
   0.39 JPEG/PNG source metadata probing, 0.40 JPEG export quality/DPI v28,
   and 0.41 linear-light long-edge export scaling v29, and 0.42 GrainMend
   review detector tuning, 0.43 GrainMend optional micro-speck review
   detection, and 0.44 TIFF compression plus PNG/TIFF DPI output metadata, and 0.45
   eight-bit PNG/TIFF publication with output dither, 0.46 output colour space, 0.47 export metadata policy,
   and 0.48 preserve-alpha export, 0.49 transient background preview caching, and
   0.50 exact GrainMend review ownership and accepted-region handles, and 0.51
   explicit append-prefix identity for incremental full-resolution Defects preview, and 0.52
   the process-wide memory budget: nf_set_gpu_cache_limit_v1, nf_get_gpu_cache_info_v1,
   nf_get_memory_report_v1, and nf_sync_display_cache_v1.
   The managed loader
   refuses anything below the minor it actually calls, so an older engine fails at load
   instead of at the first missing entry point. */
#define NF_ABI_VERSION_MAJOR 0U
// 0.53 adds the Custom 18 develop-target vocabulary without changing request layouts.
// 0.54 appends the 56x24 and 65x24 flatbed frame formats and the dimension-sized flatbed
// detectors nf_detect_flatbed_frame_grid_dimensions_v1 / nf_detect_flatbed_frame_edges_dimensions_v1.
// 0.55 adds the neutral-aware automatic tone refinement nf_auto_tone_refine_v2, nf_auto_tone_channel_excess_v1,
// nf_auto_tone_channel_limits_v1 and nf_auto_tone_scene_key_v1.
// 0.56 adds nf_make_room_v1, called before the shell allocates a large managed buffer.
#define NF_ABI_VERSION_MINOR 56U
#define NF_ABI_VERSION ((NF_ABI_VERSION_MAJOR << 16U) | NF_ABI_VERSION_MINOR)
