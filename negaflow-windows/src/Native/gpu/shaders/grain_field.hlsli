// 그레인 난수장 — `imaging/include/negaflow/imaging/grain_field.h`, macOS `grainField` 와 같은 식입니다.
// 해시는 uint32 라 CPU 와 비트 단위로 같습니다. `Cell` 은 입자 한 칸의 화소 수입니다.
uint GrainHash(uint x, uint y, uint channel) {
    uint value = x * 0x9e3779b9u ^ y * 0x85ebca6bu ^
                 channel * 0xc2b2ae35u ^ 0x27d4eb2fu;
    value ^= value >> 16u;
    value *= 0x7feb352du;
    value ^= value >> 15u;
    value *= 0x846ca68bu;
    value ^= value >> 16u;
    return value;
}

float GrainNode(uint x, uint y, uint channel) {
    return float(GrainHash(x, y, channel) >> 8u) / 16777215.0 - 0.5;
}

float GrainField(uint2 pixel, float cell, uint channel) {
    float2 u = float2(pixel) / max(cell, 1.0) + 0.5;
    float2 base = floor(u);
    float2 t = u - base;
    float2 nearWeight = 0.5 * (1.0 - t) * (1.0 - t);
    float2 farWeight = 0.5 * t * t;
    float2 middleWeight = 1.0 - nearWeight - farWeight;
    uint2 node = uint2(base);
    float3 rows;
    [unroll]
    for (uint row = 0u; row < 3u; ++row) {
        rows[row] = nearWeight.x * GrainNode(node.x, node.y + row, channel) +
                    middleWeight.x * GrainNode(node.x + 1u, node.y + row, channel) +
                    farWeight.x * GrainNode(node.x + 2u, node.y + row, channel);
    }
    return dot(rows, float3(nearWeight.y, middleWeight.y, farWeight.y)) * min(cell, 1.0);
}
