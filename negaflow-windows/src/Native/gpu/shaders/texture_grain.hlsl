// TextureStage 그레인 — macOS `filmGrain`, CPU 판은 `imaging/texture_stage_effects.cpp` `apply_grain`.
// 난수장은 `grain_field.hlsli` 입니다. [0,1] 밖의 값은 자르지 않습니다.

#include "tone_shared.hlsli"
#include "grain_field.hlsli"

cbuffer TextureGrainConstants : register(b0) {
    uint2 Extent;
    float2 Padding0;
    // `strength * 0.055` — CPU 가 화소 루프 밖에서 곱한 값입니다. 여기서 다시 곱하지 마십시오.
    float Amount;
    // 입자 한 칸의 화소 수입니다.
    float Cell;
    float2 Padding1;
};

[numthreads(8, 8, 1)]
void TextureGrainMain(uint3 id : SV_DispatchThreadID) {
    if (id.x >= Extent.x || id.y >= Extent.y) {
        return;
    }
    uint2 coordinate = id.xy;
    float4 source = Source[coordinate];
    float y = dot(source.rgb, LumaCoefficients);
    float t0 = saturate((y - 0.02) / (0.16 - 0.02));
    float t1 = saturate((y - 0.82) / (1.0 - 0.82));
    float w = (t0 * t0 * (3.0 - 2.0 * t0)) * (1.0 - (t1 * t1 * (3.0 - 2.0 * t1)));
    float grain = GrainField(id.xy, Cell, 3u) * Amount * w;
    Destination[coordinate] = float4(source.rgb + grain, source.a);
}
