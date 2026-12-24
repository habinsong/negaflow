// macOS `ChromabaseMetalKernels.swift:74` `[[stitchable]] float4 colorMixerHSL(...)`.
// Windows CPU 판은 `imaging/color_mixer.cpp` `apply_color_mixer` 이고, 이 셰이더는 그것과
// 화소값이 같아야 합니다(동치 시험 허용 오차 1e-5).
//
// 밴드 8개(빨강·주황·노랑·초록·하늘·파랑·보라·자홍)마다 색상/채도/광도를 따로 밉니다.
// macOS 는 밴드를 `float4` 두 개로 묶어 넘기지만, 여기서는 배열 그대로 넘깁니다 —
// HLSL 상수 버퍼의 배열은 원소마다 16바이트를 차지하므로 CPU 쪽 구조체도 그렇게 맞춥니다.
//
// **상수를 여기에 박지 마십시오.** 밴드 중심·폭·게이트·스케일은 전부 CPU 와 같은 값이어야 하고,
// 지금은 셰이더 안에 있지만 CPU 쪽 `color_mixer.cpp` 의 constexpr 과 **하나라도 다르면**
// 동치 시험이 잡습니다. 바꿀 일이 생기면 양쪽을 같이 바꾸십시오.

#include "tone_shared.hlsli"
#include "hsl_shared.hlsli"
#include "perceptual_color.hlsli"

#define NEGAFLOW_COLOR_MIXER_BANDS 8

cbuffer ColorMixerConstants : register(b0) {
    uint2 Extent;
    float2 Padding0;
    // HLSL 상수 버퍼 배열은 원소마다 16바이트 정렬입니다. `.x` 만 씁니다.
    float4 HueControls[NEGAFLOW_COLOR_MIXER_BANDS];
    float4 SaturationControls[NEGAFLOW_COLOR_MIXER_BANDS];
    float4 LuminanceControls[NEGAFLOW_COLOR_MIXER_BANDS];
};

// `imaging/color_mixer.cpp` 의 constexpr 과 같은 값이어야 합니다.
// 사용자 슬라이더의 밴드 중심입니다. 끝의 1 은 다시 빨강입니다.
static const float SliderCenters[NEGAFLOW_COLOR_MIXER_BANDS + 1] = {
    0.0, 1.0 / 12.0, 1.0 / 6.0, 1.0 / 3.0, 0.5, 2.0 / 3.0, 0.75, 5.0 / 6.0, 1.0
};
// 아래는 필름 룩 프리셋의 값입니다.
static const float NegaflowBandCenters[NEGAFLOW_COLOR_MIXER_BANDS] = {
    0.0, 0.083333, 0.166667, 0.333333, 0.5, 0.666667, 0.75, 0.833333
};
static const float NegaflowBandWidth = 0.14;
static const float NegaflowHueShiftScale = 0.0833;
static const float NegaflowLuminanceShiftScale = 0.16;
static const float NegaflowGateLow = 0.04;
static const float NegaflowGateHigh = 0.18;
static const float NegaflowIdentityEpsilon = 1.0e-4;

// 필름 룩 프리셋의 믹서입니다(CPU `apply_preset_pixel`).
float3 PresetMixer(float3 source) {
    float3 hsl = NegaflowRgbToHsl(saturate(source));

    float weightSum = 0.0;
    float hueShift = 0.0;
    float saturationFactor = 0.0;
    float luminanceFactor = 0.0;
    [unroll]
    for (int index = 0; index < NEGAFLOW_COLOR_MIXER_BANDS; ++index) {
        float distance = abs(hsl.x - NegaflowBandCenters[index]);
        distance = min(distance, 1.0 - distance);
        float weight = max(0.0, 1.0 - (distance / NegaflowBandWidth));
        weightSum += weight;
        hueShift += weight * HueControls[index].x;
        saturationFactor += weight * SaturationControls[index].x;
        luminanceFactor += weight * LuminanceControls[index].x;
    }
    if (weightSum > NegaflowIdentityEpsilon) {
        hueShift /= weightSum;
        saturationFactor /= weightSum;
        luminanceFactor /= weightSum;
    }

    float gate = smoothstep(NegaflowGateLow, NegaflowGateHigh, hsl.y);
    hsl.x = WrapHue(hsl.x + (hueShift * NegaflowHueShiftScale * gate));
    hsl.y = clamp(hsl.y * (1.0 + (saturationFactor * gate)), 0.0, 1.0);
    hsl.z = clamp(hsl.z + (luminanceFactor * NegaflowLuminanceShiftScale * gate), 0.0, 1.0);
    return clamp(NegaflowHslToRgb(hsl), 0.0, 1.0);
}

// 사용자 슬라이더입니다(CPU `apply_slider_pixel`).
float3 SliderMixer(float3 source) {
    float3 bounded = saturate(source);
    float3 encoded = EncodeUnit(bounded);
    float gate = HueConfidence(encoded);
    if (gate <= 0.0) {
        return source;
    }
    float3 hsl = NegaflowRgbToHsl(encoded);
    uint low = 0u;
    [unroll]
    for (uint index = 1u; index < NEGAFLOW_COLOR_MIXER_BANDS; ++index) {
        if (hsl.x >= SliderCenters[index]) {
            low = index;
        }
    }
    uint high = (low + 1u) % NEGAFLOW_COLOR_MIXER_BANDS;
    float along = saturate(
        (hsl.x - SliderCenters[low]) / (SliderCenters[low + 1u] - SliderCenters[low]));
    float turn = lerp(HueControls[low].x, HueControls[high].x, along) * gate / 12.0;
    float depth = lerp(SaturationControls[low].x, SaturationControls[high].x, along) * gate;
    float light = lerp(LuminanceControls[low].x, LuminanceControls[high].x, along) * gate * 0.32;

    float3 rgb = bounded;
    if (abs(turn) > 1.0e-6) {
        rgb = RotateHueKeepingLightness(
            rgb, DecodeUnit(NegaflowHslToRgb(float3(WrapHue(hsl.x + turn), hsl.yz))));
    }
    if (abs(depth) > 1.0e-6) {
        rgb = ScaleChroma(rgb, 1.0 + depth);
    }
    if (abs(light) > 1.0e-6) {
        float3 moved = NegaflowRgbToHsl(EncodeUnit(saturate(rgb)));
        moved.z += light * (light < 0.0 ? moved.z : 1.0 - moved.z);
        rgb = DecodeUnit(saturate(NegaflowHslToRgb(moved)));
    }
    return rgb + (source - bounded);
}

[numthreads(8, 8, 1)]
void ColorMixerMain(uint3 id : SV_DispatchThreadID) {
    if (id.x >= Extent.x || id.y >= Extent.y) {
        return;
    }
    float4 source = Source[id.xy];
    // 플래그는 `HueControls[0].y` 에 실립니다 — 머리 16바이트는 디스패치가 범위로 덮어씁니다.
    float3 rgb;
    [branch]
    if (HueControls[0].y > 0.5) {
        rgb = SliderMixer(source.rgb);
    } else {
        rgb = PresetMixer(source.rgb);
    }
    Destination[id.xy] = float4(rgb, source.a);
}
