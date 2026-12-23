// 미뤄 둔 카메라 색 변환(카메라 RGB → 선형 sRGB)입니다. RAW 음화와 필름 스캐너의 선형 DNG 는
// 반전 뒤에 이 행렬을 겁니다.
//
// CPU 판 : `imaging/scanner_to_working.cpp` `apply_deferred_camera_transform`
//
// `precise` 는 드라이버가 곱셈과 덧셈을 한 명령으로 합치지 못하게 막습니다. CPU 판은 `/fp:precise` 로
// 합치지 않으므로, 합치면 마지막 자리가 달라집니다.

Texture2D<float4> Source : register(t0);
RWTexture2D<float4> Destination : register(u0);

cbuffer CameraMatrixConstants : register(b0) {
    uint2 Extent;
    float2 Padding0;
    float4 Row0;
    float4 Row1;
    float4 Row2;
};

[numthreads(8, 8, 1)]
void CameraMatrixMain(uint3 id : SV_DispatchThreadID) {
    if (id.x >= Extent.x || id.y >= Extent.y) {
        return;
    }
    uint2 coordinate = id.xy;
    float4 source = Source[coordinate];
    precise float red = Row0.x * source.r + Row0.y * source.g + Row0.z * source.b;
    precise float green = Row1.x * source.r + Row1.y * source.g + Row1.z * source.b;
    precise float blue = Row2.x * source.r + Row2.y * source.g + Row2.z * source.b;
    Destination[coordinate] = float4(red, green, blue, source.a);
}
