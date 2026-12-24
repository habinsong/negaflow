// macOS `ChromabaseMetalKernels.swift:151` `[[stitchable]] float4 calibrationPrimaries(...)`.
// Windows CPU 판은 `imaging/primary_calibration.cpp` `apply_primary_calibration` 이고,
// 이 셰이더는 그것과 화소값이 같아야 합니다(동치 시험 허용 오차 1e-5).
//
// 컬러 믹서(밴드 8개)와 모양은 같지만 **상수가 다릅니다** — 원색 3개, 폭 0.22, 게이트
// 0.03~0.16, 색상 스케일 0.08. 믹서 쪽 값을 여기 끌어다 쓰지 마십시오.
// 광도 조정도 없습니다(믹서에만 있습니다).

#include "tone_shared.hlsli"
#include "hsl_shared.hlsli"
#include "perceptual_color.hlsli"

#define NEGAFLOW_PRIMARY_COUNT 3

cbuffer PrimaryCalibrationConstants : register(b0) {
    uint2 Extent;
    float2 Padding0;
    // HLSL 상수 버퍼 배열은 원소마다 16바이트 정렬입니다. `.x` 만 씁니다.
    float4 HueControls[NEGAFLOW_PRIMARY_COUNT];
    float4 SaturationControls[NEGAFLOW_PRIMARY_COUNT];
};

// `imaging/primary_calibration.cpp` 의 constexpr 과 같은 값이어야 합니다.
static const float NegaflowPrimaryCenters[NEGAFLOW_PRIMARY_COUNT] = {0.0, 0.333333, 0.666667};
static const float NegaflowPrimaryBandWidth = 0.22;
static const float NegaflowPrimaryHueShiftScale = 0.08;
static const float NegaflowPrimaryGateLow = 0.03;
static const float NegaflowPrimaryGateHigh = 0.16;
static const float NegaflowPrimaryIdentityEpsilon = 1.0e-4;

// 세 원색 슬라이더를 한 색조에서 섞은 값입니다. x = 색조, y = 채도(CPU `primary_shift`).
float2 PrimaryShift(float hue) {
    float weightSum = 0.0;
    float2 shift = float2(0.0, 0.0);
    [unroll]
    for (int index = 0; index < NEGAFLOW_PRIMARY_COUNT; ++index) {
        float distance = abs(hue - NegaflowPrimaryCenters[index]);
        distance = min(distance, 1.0 - distance);
        float weight = max(0.0, 1.0 - (distance / NegaflowPrimaryBandWidth));
        weightSum += weight;
        shift += weight * float2(HueControls[index].x, SaturationControls[index].x);
    }
    return weightSum > NegaflowPrimaryIdentityEpsilon ? shift / weightSum : shift;
}

// 필름 룩 프리셋입니다(CPU `apply_preset_pixel`).
float3 PresetCalibration(float3 source) {
    float3 hsl = NegaflowRgbToHsl(saturate(source));
    float2 shift = PrimaryShift(hsl.x);
    float gate = smoothstep(NegaflowPrimaryGateLow, NegaflowPrimaryGateHigh, hsl.y);
    hsl.x = WrapHue(hsl.x + (shift.x * NegaflowPrimaryHueShiftScale * gate));
    hsl.y = clamp(hsl.y * (1.0 + (shift.y * gate)), 0.0, 1.0);
    return clamp(NegaflowHslToRgb(hsl), 0.0, 1.0);
}

// 사용자 슬라이더입니다(CPU `apply_slider_pixel`).
float3 SliderCalibration(float3 source) {
    float3 bounded = saturate(source);
    float3 encoded = EncodeUnit(bounded);
    float gate = HueConfidence(encoded);
    if (gate <= 0.0) {
        return source;
    }
    float3 hsl = NegaflowRgbToHsl(encoded);
    float2 shift = PrimaryShift(hsl.x) * gate;
    float3 rgb = bounded;
    if (abs(shift.x) > 1.0e-6) {
        rgb = RotateHueKeepingLightness(
            rgb,
            DecodeUnit(NegaflowHslToRgb(
                float3(WrapHue(hsl.x + shift.x * NegaflowPrimaryHueShiftScale), hsl.yz))));
    }
    if (abs(shift.y) > 1.0e-6) {
        rgb = ScaleChroma(rgb, 1.0 + shift.y);
    }
    return rgb + (source - bounded);
}

[numthreads(8, 8, 1)]
void PrimaryCalibrationMain(uint3 id : SV_DispatchThreadID) {
    if (id.x >= Extent.x || id.y >= Extent.y) {
        return;
    }
    float4 source = Source[id.xy];
    // 플래그는 `HueControls[0].y` 입니다.
    float3 rgb;
    [branch]
    if (HueControls[0].y > 0.5) {
        rgb = SliderCalibration(source.rgb);
    } else {
        rgb = PresetCalibration(source.rgb);
    }
    Destination[id.xy] = float4(rgb, source.a);
}
