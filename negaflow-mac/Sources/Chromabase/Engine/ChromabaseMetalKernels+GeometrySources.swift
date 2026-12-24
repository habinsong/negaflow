extension ChromabaseMetalKernels {
    static let geometryKernelSources: [MetalKernelSource] = [
        // 알파 칸이 없는 CGImage 를 곧바로 늘리면 뒤따르는 필터가 틀린 값을 읽는다(ImageDownscale).
        MetalKernelSource(name: "passThrough", body: """
    [[stitchable]] float4 passThrough(coreimage::sample_t s) { return s; }
    """),
        MetalKernelSource(name: "geometryResample", body: """
    // 원근·수평 보정을 한 번에 읽는다(ImageTransformResample). 좌표는 중심 원점·y 아래 화소다.
    // Windows `image_transform_resample.h`·`preview_display_encode.hlsl` 과 같은 식이다.
    static float4 geometryBicubic(coreimage::sampler src, float2 size, float2 p) {
        float2 q = p - 0.5;
        float2 base = floor(q);
        float2 t = q - base;
        float2 t2 = t * t, t3 = t2 * t;
        float2 w[4] = { -0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1.0,
                        -1.5 * t3 + 2.0 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2 };
        float4 sum = float4(0.0), low = float4(INFINITY), high = float4(-INFINITY);
        for (int j = 0; j < 4; ++j) {
            for (int i = 0; i < 4; ++i) {
                float2 c = clamp(base + float2(i - 1, j - 1), float2(0.0), size - 1.0);
                float4 s = src.sample(src.transform(float2(c.x + 0.5, size.y - (c.y + 0.5))));
                sum += s * (w[i].x * w[j].y);
                if (i == 1 || i == 2) {
                    if (j == 1 || j == 2) { low = min(low, s); high = max(high, s); }
                }
            }
        }
        // 링잉 제한: 가장 가까운 네 화소의 범위를 벗어나지 않는다.
        return clamp(sum, low, high);
    }

    // sizes = (원본 폭, 원본 높이, 출력 폭, 출력 높이)
    // options = (한 변 분할 수, 빈 곳: 0 없음 / 1 투명 / 2 흰색)
    [[stitchable]] float4 geometryResample(coreimage::sampler src, float3 row0, float3 row1, float3 row2,
                                           float4 sizes, float2 options, coreimage::destination dest) {
        float2 size = sizes.xy;
        float2 d = dest.coord();
        float3 o = float3(d.x - 0.5 * sizes.z, 0.5 * sizes.w - d.y, 1.0);
        float4 empty = options.y > 1.5 ? float4(1.0) : float4(0.0);
        float z = dot(row2, o);
        if (z <= 1e-9) { return empty; }
        float2 u = float2(dot(row0, o), dot(row1, o)) / z;
        // 출력 한 화소를 옮겼을 때 원본에서 움직이는 거리
        float2 dx = (float2(row0.x, row1.x) - u * row2.x) / z;
        float2 dy = (float2(row0.y, row1.y) - u * row2.y) / z;
        float2 p = u + 0.5 * size;
        float coverage = 1.0;
        if (options.y > 0.5) {
            float2 slope = max(float2(length(float2(dx.x, dy.x)), length(float2(dx.y, dy.y))), 1e-9);
            float2 inside = clamp(0.5 + min(p, size - p) / slope, 0.0, 1.0);
            coverage = inside.x * inside.y;
            if (coverage <= 0.0) { return empty; }
        }
        // 줄어드는 자리는 원본 화소가 이미 적분한 폭을 뺀 만큼만 더 적분한다.
        float2 scale = float2(length(dx), length(dy));
        float2 width = sqrt(max(1.0 - 1.0 / max(scale * scale, 1.0), 0.0));
        int n = int(options.x);
        float4 color = float4(0.0);
        for (int j = 0; j < n; ++j) {
            for (int i = 0; i < n; ++i) {
                float2 offset = ((float2(i, j) + 0.5) / float(n) - 0.5) * width;
                color += geometryBicubic(src, size, p + dx * offset.x + dy * offset.y);
            }
        }
        color /= float(n * n);
        return mix(empty, color, coverage);
    }
    """)
    ]
}
