// 밀도 의존 그레인입니다. macOS `digitalFilmGrainDensity`, CPU 판은 `imaging/digital_film_grain.cpp`
// `apply_digital_film_grain_material` 입니다. 난수장은 `grain_field.hlsli` 입니다.

#include "tone_shared.hlsli"
#include "grain_field.hlsli"

cbuffer DigitalFilmGrainConstants : register(b0) {
    uint2 Extent;
    float2 Padding0;
    // `profile.amplitude * clamp(strength, 0, 1)` 을 CPU 가 float 로 내린 값입니다.
    // CPU 판도 화소 루프 안에서 `static_cast<float>(amplitude)` 를 곱합니다.
    float Amplitude;
    float ChromaRatio;
    // 입자 한 칸의 화소 수입니다.
    float Cell;
    float Padding1;
};

// 밀도 도메인에서 더합니다 — 필름 그레인은 가산 오버레이가 아니라 곱셈 변조라
// macOS 주석이 명시합니다. 여기서 도메인을 바꾸면 암부에서 수십 배로 보입니다.
float ApplyChannel(float source, float noise) {
    float value = max(source, 1.0e-5);
    float density = -log10(value / 0.18);
    float physical = sqrt(max(density, 0.0) + 0.02);
    float t = (density - 1.0) / 1.15;
    float perceptual = exp(-(t * t));
    float amount = Amplitude * physical * perceptual;
    return 0.18 * pow(10.0, -(density + noise * amount));
}

[numthreads(8, 8, 1)]
void DigitalFilmGrainMain(uint3 id : SV_DispatchThreadID) {
    if (id.x >= Extent.x || id.y >= Extent.y) {
        return;
    }
    uint2 coordinate = id.xy;
    float4 source = Source[coordinate];
    float3 noise = float3(
        GrainField(id.xy, Cell, 0u),
        GrainField(id.xy, Cell, 1u),
        GrainField(id.xy, Cell, 2u));
    // 채도 비율. 1 이면 채널이 따로 놀고 0 이면 휘도 노이즈만 남습니다.
    float luma = (noise.x + noise.y + noise.z) / 3.0;
    noise = luma + (noise - luma) * ChromaRatio;
    Destination[coordinate] = float4(
        ApplyChannel(source.r, noise.x),
        ApplyChannel(source.g, noise.y),
        ApplyChannel(source.b, noise.z),
        source.a);
}
