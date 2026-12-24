#ifndef NEGAFLOW_PERCEPTUAL_COLOR_HLSLI
#define NEGAFLOW_PERCEPTUAL_COLOR_HLSLI

// 컬러 믹서와 캘리브레이션의 사용자 슬라이더가 함께 쓰는 색 계산입니다. CPU 판은
// `imaging/perceptual_color.h`, macOS 는 `ChromabaseMetalKernels+Prelude.swift` 이고 식과 이유는
// CPU 판에 적혀 있습니다. 먼저 `tone_shared.hlsli` 와 `hsl_shared.hlsli` 를 넣으십시오.

float3 EncodeUnit(float3 rgb) {
    return float3(LinearToSrgbEncoded(rgb.r), LinearToSrgbEncoded(rgb.g), LinearToSrgbEncoded(rgb.b));
}

float3 DecodeUnit(float3 rgb) {
    return float3(SrgbEncodedToLinear(rgb.r), SrgbEncodedToLinear(rgb.g), SrgbEncodedToLinear(rgb.b));
}

float3 LinearToOklab(float3 rgb) {
    float3 lms = float3(
        dot(rgb, float3(0.4122214708, 0.5363325363, 0.0514459929)),
        dot(rgb, float3(0.2119034982, 0.6806995451, 0.1073969566)),
        dot(rgb, float3(0.0883024619, 0.2817188376, 0.6299787005)));
    lms = pow(max(lms, 1.0e-12), 1.0 / 3.0);
    return float3(
        dot(lms, float3(0.2104542553, 0.7936177850, -0.0040720468)),
        dot(lms, float3(1.9779984951, -2.4285922050, 0.4505937099)),
        dot(lms, float3(0.0259040371, 0.7827717662, -0.8086757660)));
}

float3 OklabToLinear(float3 lab) {
    float3 lms = float3(
        lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z,
        lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z,
        lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z);
    lms = lms * lms * lms;
    return float3(
        dot(lms, float3(4.0767416621, -3.3077115913, 0.2309699292)),
        dot(lms, float3(-1.2684380046, 2.6097574011, -0.3413193965)),
        dot(lms, float3(-0.0041960863, -0.7034186147, 1.7076147010)));
}

// CPU `rotate_hue_keeping_lightness`.
float3 RotateHueKeepingLightness(float3 rgb, float3 target) {
    float3 lab = LinearToOklab(rgb);
    float2 aim = LinearToOklab(target).yz;
    float chroma = length(lab.yz);
    float3 wanted = OklabToLinear(float3(lab.x, aim * (chroma / max(length(aim), 1.0e-6))));
    float distance = lab.x - 0.5;
    float edge = 0.5 + abs(distance) + 0.5 * chroma;
    float fold = edge - sqrt(max(edge * edge - 2.0 * abs(distance), 0.0));
    float anchor = 0.5 * (1.0 + (distance < 0.0 ? -fold : fold));
    float gray = clamp(anchor * anchor * anchor, 0.0, 1.0);
    float3 ray = wanted - gray;
    float reach = 1.0;
    [unroll]
    for (int index = 0; index < 3; ++index) {
        if (ray[index] > 1.0e-7) {
            reach = min(reach, (1.0 - gray) / ray[index]);
        } else if (ray[index] < -1.0e-7) {
            reach = min(reach, -gray / ray[index]);
        }
    }
    return clamp(gray + ray * reach, 0.0, 1.0);
}

// CPU `scale_chroma`.
float3 ScaleChroma(float3 rgb, float factor) {
    float luma = dot(rgb, LumaCoefficients);
    float3 chroma = rgb - luma;
    return luma + chroma * BoundedChromaScale(factor, luma, chroma);
}

// CPU `hue_confidence`.
float HueConfidence(float3 encoded) {
    float spread = max(encoded.r, max(encoded.g, encoded.b)) - min(encoded.r, min(encoded.g, encoded.b));
    return smoothstep(0.02, 0.12, spread);
}

// CPU `wrap_hue`. `frac` 은 음수 입력에서 결과가 달라 쓰지 않습니다.
float WrapHue(float hue) {
    float shifted = hue + 1.0;
    return shifted - floor(shifted);
}

#endif  // NEGAFLOW_PERCEPTUAL_COLOR_HLSLI
