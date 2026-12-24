// macOS `ChromabaseMetalKernels.swift:101` `[[stitchable]] float4 colorGrade(...)`.
// Windows CPU 판은 `imaging/color_grading.cpp` `apply_color_grading` 이고, 이 셰이더는
// 그것과 화소값이 같아야 합니다(동치 시험 허용 오차 1e-5).
//
// macOS 는 색조(tint)를 그대로 넘겨 화소마다 `shc = shadow.rgb - dot(shadow.rgb, ycoef)` 를
// 다시 계산합니다. Windows CPU 는 그 값을 `prepare_region` 으로 **한 번만** 계산해 둡니다 —
// 화소마다 같은 값이라 결과는 같고 계산은 적습니다. 이 셰이더는 Windows CPU 를 따릅니다.
// 오프셋·피벗·폭은 `imaging::prepare_color_grading` 이 만든 것을 그대로 받습니다.
// **여기서 다시 계산하지 마십시오** — 두 벌이 되면 조용히 갈라집니다.

#include "tone_shared.hlsli"
#include "hsl_shared.hlsli"
#include "perceptual_color.hlsli"

cbuffer ColorGradeConstants : register(b0) {
    uint2 Extent;
    float2 Padding0;
    float3 ShadowOffset;
    float Pivot;
    float3 MidtoneOffset;
    float Width;
    float3 HighlightOffset;
    // 1 이면 사용자 슬라이더, 0 이면 필름 룩 프리셋입니다.
    float Perceptual;
    // 어두운·중간·밝은 영역의 광도 슬라이더입니다.
    float3 ZoneLuminance;
    float Padding1;
};

// 필름 룩 프리셋입니다(CPU `apply_preset_pixel`).
float3 PresetGrade(float3 source) {
    float sourceLuma = dot(source, LumaCoefficients);
    float transition = smoothstep(Pivot - Width, Pivot + Width, sourceLuma);
    // CPU 판은 `width` 로 그대로 나눕니다. `width = 0.10 + 0.40*blending` 이라 항상 0.10 이상이므로
    // macOS 의 `max(wdt, 0.001)` 가드는 이 정의역에서 아무 값도 바꾸지 않습니다.
    float midtoneWeight = clamp(1.0 - (abs(sourceLuma - Pivot) / Width), 0.0, 1.0);

    // CPU 판과 같은 순서로 더합니다 — 그림자 → 미드톤 → 명부.
    float3 rgb = source;
    rgb += (1.0 - transition) * ShadowOffset;
    rgb += midtoneWeight * MidtoneOffset;
    rgb += transition * HighlightOffset;
    return clamp(rgb, 0.0, 1.0);
}

float GradeBump(float tone, float width) {
    float reach = tone < Pivot ? min(width, Pivot) : min(width, 1.0 - Pivot);
    float u = clamp((tone - Pivot) / reach, -1.0, 1.0);
    float s = 1.5 * u - 0.5 * u * u * u;
    return 1.0 - s * s;
}

// 사용자 슬라이더입니다. 식과 이유는 CPU `apply_slider_pixel` 에 있습니다.
float3 SliderGrade(float3 source) {
    float3 bounded = saturate(source);
    float3 encoded = EncodeUnit(bounded);
    float y = dot(encoded, LumaCoefficients);

    float toneWidth = max(Width, 0.36);
    float t = y;
    t += 0.22 * ZoneLuminance.x * (1.0 - smoothstep(Pivot - toneWidth, Pivot + toneWidth, t)) *
        (ZoneLuminance.x < 0.0 ? min(1.0, t / 0.4) : 1.0);
    t += min(0.22, min(Pivot, 1.0 - Pivot) / 1.6) * ZoneLuminance.y * GradeBump(t, toneWidth);
    t += 0.22 * ZoneLuminance.z * smoothstep(Pivot - toneWidth, Pivot + toneWidth, t) *
        (ZoneLuminance.z > 0.0 ? min(1.0, (1.0 - t) / 0.4) : 1.0);
    t = clamp(t, 0.0, 1.0);
    float3 lit = t >= y
        ? 1.0 - (1.0 - encoded) * ((1.0 - t) / max(1.0 - y, 1.0e-6))
        : encoded * (t / max(y, 1.0e-6));

    float bright = smoothstep(Pivot - Width, Pivot + Width, y);
    float middle = 4.0 * bright * (1.0 - bright);
    float3 tint = (1.0 - bright) * ShadowOffset + middle * MidtoneOffset + bright * HighlightOffset;
    float room = min(ChromaScaleHeadroom(t, tint), 1.0e4);
    float knee = BoundedChromaKneeFraction * room;
    float rest = room - knee;
    float amount = 1.0;
    if (knee < 1.0) {
        amount = rest > 1.0e-6 ? knee + rest * (1.0 - exp(-(1.0 - knee) / rest)) : knee;
    }
    float3 chroma = lit + tint * amount - t;
    float3 tinted = DecodeUnit(saturate(t + chroma * min(1.0, ChromaScaleHeadroom(t, chroma))));
    float before = dot(DecodeUnit(saturate(lit)), LumaCoefficients);
    float after = dot(tinted, LumaCoefficients);
    float3 rgb = after > before
        ? tinted * (before / max(after, 1.0e-9))
        : 1.0 - (1.0 - tinted) * ((1.0 - before) / max(1.0 - after, 1.0e-9));
    return rgb + (source - bounded);
}

[numthreads(8, 8, 1)]
void ColorGradeMain(uint3 id : SV_DispatchThreadID) {
    if (id.x >= Extent.x || id.y >= Extent.y) {
        return;
    }
    float4 source = Source[id.xy];
    float3 rgb;
    [branch]
    if (Perceptual > 0.5) {
        rgb = SliderGrade(source.rgb);
    } else {
        rgb = PresetGrade(source.rgb);
    }
    Destination[id.xy] = float4(rgb, source.a);
}
