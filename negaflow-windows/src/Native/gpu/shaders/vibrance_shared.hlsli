#ifndef NEGAFLOW_VIBRANCE_SHARED_HLSLI
#define NEGAFLOW_VIBRANCE_SHARED_HLSLI

// CPU 판: `imaging/vibrance_math.h`. macOS 판: `vibranceKeepingLuma` 커널.
// `tone_shared.hlsli` 의 `BoundedChromaScale` 과 `LumaCoefficients` 를 먼저 포함해야 합니다.

// `vibrance_factor` 와 같습니다.
float VibranceFactor(float3 color, float amount) {
    float high = max(color.r, max(color.g, color.b));
    float low = min(color.r, min(color.g, color.b));
    float grayness = clamp(low / max(high, 1.0e-6), 0.0, 1.0);
    float warmth = clamp((color.r - color.g) / max(high - low, 1.0e-6), 0.0, 1.0);
    float strength = amount > 0.0
        ? 2.3 * sqrt(grayness) * (1.0 - (0.6 * warmth))
        : 0.75 * (1.0 - (0.36 * warmth)) * (1.0 - (0.26 * grayness));
    return 1.0 + (amount * strength);
}

// `apply_vibrance_to_channels` 와 같습니다.
float3 ApplyVibrance(float3 color, float amount) {
    float luma = dot(color, LumaCoefficients);
    float3 chroma = color - luma;
    return luma + (chroma * BoundedChromaScale(VibranceFactor(color, amount), luma, chroma));
}

#endif  // NEGAFLOW_VIBRANCE_SHARED_HLSLI
