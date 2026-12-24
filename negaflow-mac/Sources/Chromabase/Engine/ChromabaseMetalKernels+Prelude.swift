import CoreImage

// 모든 커널 라이브러리가 앞에 붙이는 공용 헤더·인라인 헬퍼. 커널은 여기에 두지 않는다 —
// 한 라이브러리에 stitchable 커널이 둘 이상 있으면 Core Image 가 체인 프로그램을 혼동한다.
extension ChromabaseMetalKernels {
    static let prelude = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    // ── 그레인 난수장 ──
    // 화소가 아니라 필름면에 붙은 난수장이다. `cell` 은 입자 한 칸의 화소 수(긴 변 / 6000 × 크기)이고
    // `pixel` 은 왼쪽 위에서 센 화소 번호다. 칸 값은 좌표 해시라 다시 그려도, 타일로 나눠도 같고
    // 윈도우 엔진(`grain_field.h`)과 화소까지 같다.
    inline uint grainHash(uint x, uint y, uint channel) {
        uint value = x * 0x9e3779b9u ^ y * 0x85ebca6bu ^ channel * 0xc2b2ae35u ^ 0x27d4eb2fu;
        value ^= value >> 16u;
        value *= 0x7feb352du;
        value ^= value >> 15u;
        value *= 0x846ca68bu;
        value ^= value >> 16u;
        return value;
    }
    inline float grainNode(uint x, uint y, uint channel) {
        return float(grainHash(x, y, channel) >> 8u) / 16777215.0 - 0.5;
    }
    // 칸 사이는 2차 B-스플라인으로 잇는다. 쌍선형은 칸 한가운데에서 분산이 4분의 1로 떨어져 바둑판
    // 무늬가 남는다. 한 칸이 1화소보다 작으면 여러 입자의 평균이 되므로 진폭이 칸 크기만큼 준다 —
    // 화면용 축소본과 내보낸 파일을 같은 크기로 볼 때 거칠기가 같다.
    inline float grainField(float2 pixel, float cell, uint channel) {
        float2 u = pixel / max(cell, 1.0) + 0.5;
        float2 base = floor(u);
        float2 t = u - base;
        float2 near = 0.5 * (1.0 - t) * (1.0 - t);
        float2 far = 0.5 * t * t;
        float2 middle = 1.0 - near - far;
        uint x = uint(base.x);
        uint y = uint(base.y);
        float top = near.x * grainNode(x, y, channel)
            + middle.x * grainNode(x + 1u, y, channel) + far.x * grainNode(x + 2u, y, channel);
        float center = near.x * grainNode(x, y + 1u, channel)
            + middle.x * grainNode(x + 1u, y + 1u, channel) + far.x * grainNode(x + 2u, y + 1u, channel);
        float bottom = near.x * grainNode(x, y + 2u, channel)
            + middle.x * grainNode(x + 1u, y + 2u, channel) + far.x * grainNode(x + 2u, y + 2u, channel);
        return (near.y * top + middle.y * center + far.y * bottom) * min(cell, 1.0);
    }
    // 왼쪽 위에서 센 화소 번호. frame = (minX, maxY).
    inline float2 grainPixel(float2 position, float2 frame) {
        return floor(float2(position.x - frame.x, frame.y - position.y));
    }

    // ── HSL 헬퍼 (Color Mixer / Calibration 공용) ──
    inline float3 rgb2hsl(float3 c) {
        float maxc = max(c.r, max(c.g, c.b));
        float minc = min(c.r, min(c.g, c.b));
        float l = (maxc + minc) * 0.5;
        float h = 0.0, s = 0.0;
        float d = maxc - minc;
        if (d > 1e-5) {
            s = l > 0.5 ? d / (2.0 - maxc - minc) : d / (maxc + minc);
            if (maxc == c.r)      h = (c.g - c.b) / d + (c.g < c.b ? 6.0 : 0.0);
            else if (maxc == c.g) h = (c.b - c.r) / d + 2.0;
            else                  h = (c.r - c.g) / d + 4.0;
            h /= 6.0;
        }
        return float3(h, s, l);
    }

    inline float hue2rgb(float p, float q, float t) {
        if (t < 0.0) t += 1.0;
        if (t > 1.0) t -= 1.0;
        if (t < 1.0 / 6.0) return p + (q - p) * 6.0 * t;
        if (t < 1.0 / 2.0) return q;
        if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6.0;
        return p;
    }

    inline float3 hsl2rgb(float3 hsl) {
        float h = hsl.x, s = hsl.y, l = hsl.z;
        if (s < 1e-5) return float3(l);
        float q = l < 0.5 ? l * (1.0 + s) : l + s - l * s;
        float p = 2.0 * l - q;
        return float3(hue2rgb(p, q, h + 1.0 / 3.0), hue2rgb(p, q, h), hue2rgb(p, q, h - 1.0 / 3.0));
    }

    // Exposure is scene-linear and can legitimately produce values outside [0, 1]. Tone masks and
    // smoothstep curves below are display-referred, so bring only their input into that domain while
    // preserving luma and hue. Per-channel hard clipping here would create colored highlight bands.
    inline float3 toneSafeUnitRGB(float3 rgb) {
        float y = clamp(dot(rgb, float3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
        float3 chroma = rgb - float3(y);
        float tr = chroma.r > 1e-5 ? (1.0 - y) / chroma.r : (chroma.r < -1e-5 ? (-y) / chroma.r : 1.0);
        float tg = chroma.g > 1e-5 ? (1.0 - y) / chroma.g : (chroma.g < -1e-5 ? (-y) / chroma.g : 1.0);
        float tb = chroma.b > 1e-5 ? (1.0 - y) / chroma.b : (chroma.b < -1e-5 ? (-y) / chroma.b : 1.0);
        float t = clamp(min(1.0, min(tr, min(tg, tb))), 0.0, 1.0);
        return clamp(float3(y) + t * chroma, 0.0, 1.0);
    }

    // 휘도 y 를 고정한 채 chroma 를 몇 배까지 키울 수 있는지. 가장 먼저 0 또는 1 에 닿는 채널이
    // 정한다. [0,1] 안의 화소는 1 이상을, 이미 밖에 나간 화소는 1 미만을 돌려준다. chroma 가
    // 0 에 가까워 어느 배율로도 경계에 닿지 않으면 아주 큰 값이다. 휘도 자체가 (0,1) 밖이면
    // 경계까지의 거리를 정의할 수 없으므로 0 이다(호출 쪽은 "더 키우지 않음"으로 읽는다).
    // toneSafeUnitRGB 는 같은 계산에 상한 1 을 씌운 것이라 따로 둔다.
    inline float chromaScaleHeadroom(float y, float3 chroma) {
        if (y <= 0.0 || y >= 1.0) { return 0.0; }
        float t = 1.0e9;
        for (int i = 0; i < 3; i++) {
            float c = chroma[i];
            if (c > 1e-5) { t = min(t, (1.0 - y) / c); }
            else if (c < -1e-5) { t = min(t, -y / c); }
        }
        return t;
    }

    inline float srgbEncodeLuma(float v) {
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
    }

    inline float srgbDecodeLuma(float v) {
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
    }

    // 휘도 목표를 화소에 싣는다. 어둡게 할 때는 채널 비율을 보존한다 — 같은 값을 빼면 가장 작은
    // 채널이 먼저 0 에 닿아 암부의 약한 색이 원색으로 폭주한다(R/B 1.2 → 대비 +1 에서 131).
    // 밝힐 때는 기존처럼 같은 값을 더한다(끝점 앵커·옅은 리프트 질감 유지). 더한 결과의 한
    // 채널이 1 을 넘으면 그 채널만 잘라 내지 않는다 — 채널별로 자르면 목표 휘도에 못 미치고
    // (하이라이트+화이트 +1 의 밝은 청록: 목표 0.952 에 0.921) 남은 두 채널의 비율이 깨져 색조가
    // 돈다. 대신 목표 휘도를 지킨 채 chroma 만 1 에 맞게 줄인다. 더해도 [0,1] 안에 머무는
    // 화소는 이전과 같다. 입력 rgb 는 [0,1] 안이어야 한다(호출 쪽이 toneSafeUnitRGB 로 맞춘다).
    inline float3 withLuma(float3 rgb, float y, float newY) {
        if (newY < y && y > 1e-6) { return rgb * (newY / y); }
        float3 lifted = rgb + float3(newY - y);
        if (all(lifted <= float3(1.0))) { return lifted; }
        float3 chroma = rgb - float3(y);   // 같은 값을 더해도 휘도 기준 chroma 는 변하지 않는다
        float t = min(1.0, chromaScaleHeadroom(newY, chroma));
        return float3(newY) + chroma * t;
    }

    // 톤 커브가 목표 휘도를 실은 결과. 톤은 toneSafeUnitRGB 로 [0,1] 에 접은 색 `safe` 위에서 정하고,
    // 접으면서 덜어 낸 chroma 는 뒤에 되돌린다 — 되돌리지 않으면 슬라이더를 조금만 움직여도 sRGB 밖
    // 색(Display P3·Adobe RGB 로 내보낼 색)이 통째로 사라진다. 어둡게 할 때는 withLuma 처럼 그 몫도
    // 휘도비로 줄인다. 휘도가 1 을 넘는 몫은 되돌리지 않는다(톤이 정한 흰색을 지킨다).
    inline float3 applyToneLuma(float3 rgb, float3 safe, float y, float newY) {
        float3 folded = (rgb - dot(rgb, float3(0.2126, 0.7152, 0.0722))) - (safe - y);
        float scale = newY < y ? newY / max(y, 1e-6) : 1.0;
        return clamp(withLuma(safe, y, newY), 0.0, 1.0) + folded * scale;
    }

    // ── 디지털 소스 전용 필름 시뮬레이션 ──
    //
    // 아래 커널들은 isDigitalSource 경로에서만 호출된다. 필름 스캔은 이미 이 물리를 픽셀에
    // 담고 있으므로 같은 응답을 두 번 얹지 않는다.

    /// 부드러운 상한. t≥0 에서 limit 로 단조 수렴하되 t≪limit 구간의 기울기 1을 보존한다.
    /// n 이 작을수록 완만하게 눕는다(= 관용도가 넓은 유제).
    inline float softLimit(float t, float limit, float n) {
        if (limit <= 1e-6) return 0.0;
        float r = max(t, 0.0) / limit;
        return t / pow(1.0 + pow(r, n), 1.0 / n);
    }

    inline float3 softLimit3(float3 t, float limit, float n) {
        return float3(softLimit(t.x, limit, n), softLimit(t.y, limit, n), softLimit(t.z, limit, n));
    }

    inline float3 digitalLinearToSRGB(float3 c) {
        float3 lo = c * 12.92;
        float3 hi = 1.055 * pow(max(c, float3(0.0)), float3(1.0 / 2.4)) - 0.055;
        return select(hi, lo, c <= float3(0.0031308));
    }

    inline float3 digitalSRGBToLinear(float3 c) {
        float3 lo = c / 12.92;
        float3 hi = pow(max((c + 0.055) / 1.055, float3(0.0)), float3(2.4));
        return select(hi, lo, c <= float3(0.04045));
    }

    // ── 사용자 색 슬라이더 공용 (Color Mixer / Calibration / Color Grading) ──

    // Oklab (Björn Ottosson, 2020). 밝기 L 과 색(a, b)을 나눠, 색조만 돌리고 밝기는 남긴다.
    inline float3 linearToOklab(float3 c) {
        float3 lms = float3(
            dot(c, float3(0.4122214708, 0.5363325363, 0.0514459929)),
            dot(c, float3(0.2119034982, 0.6806995451, 0.1073969566)),
            dot(c, float3(0.0883024619, 0.2817188376, 0.6299787005)));
        lms = pow(max(lms, float3(1e-12)), float3(1.0 / 3.0));
        return float3(
            dot(lms, float3(0.2104542553, 0.7936177850, -0.0040720468)),
            dot(lms, float3(1.9779984951, -2.4285922050, 0.4505937099)),
            dot(lms, float3(0.0259040371, 0.7827717662, -0.8086757660)));
    }

    inline float3 oklabToLinear(float3 lab) {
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

    // 색조만 `target` 의 것으로 바꾸고 밝기(Oklab L)와 채도(C)는 `rgb` 의 것을 지킨다. HSL 에서 색조를
    // 돌리면 순노랑이 주황이 되며 L* 가 97 → 75 로 떨어진다. 그 색조에서 낼 수 없는 채도면 회색 축의
    // 한 점을 향해 줄인다. RGB 입방체는 볼록해서 안쪽 점에서 쏜 선은 경계를 한 번만 지난다 — 화소가
    // 조금 바뀌면 결과도 조금 바뀐다. 회색 점은 밝기를 지키는 쪽과 채도를 지키는 쪽 사이다
    // (Ottosson "Gamut clipping", adaptive L0, α = 0.5). 입력은 [0,1] 안이다.
    inline float3 rotateHueKeepingLightness(float3 rgb, float3 target) {
        float3 lab = linearToOklab(rgb);
        float2 aim = linearToOklab(target).yz;
        float chroma = length(lab.yz);
        float3 wanted = oklabToLinear(float3(lab.x, aim / max(length(aim), 1e-6) * chroma));
        float distance = lab.x - 0.5;
        float edge = 0.5 + abs(distance) + 0.5 * chroma;
        float fold = edge - sqrt(max(edge * edge - 2.0 * abs(distance), 0.0));
        float anchor = 0.5 * (1.0 + (distance < 0.0 ? -fold : fold));
        float gray = clamp(anchor * anchor * anchor, 0.0, 1.0);
        float3 ray = wanted - gray;
        float reach = 1.0;
        for (int i = 0; i < 3; i++) {
            if (ray[i] > 1e-7) { reach = min(reach, (1.0 - gray) / ray[i]); }
            else if (ray[i] < -1e-7) { reach = min(reach, -gray / ray[i]); }
        }
        return clamp(gray + ray * reach, 0.0, 1.0);
    }

    // 휘도 y 를 지키며 chroma 를 키울 때의 실제 배율. 어느 채널이 0 또는 1 에 닿는 배율에 점근한다
    // (chromaScaleBounded 커널의 설명 참고). 줄이는 쪽은 그대로다.
    inline float boundedChromaFactor(float y, float3 chroma, float factor, float kneeFraction) {
        if (factor <= 1.0) { return factor; }
        float limit = max(chromaScaleHeadroom(y, chroma), 1.0);
        float knee = 1.0 + kneeFraction * (limit - 1.0);
        if (factor <= knee) { return factor; }
        float room = limit - knee;
        return room > 1e-6 ? knee + room * (1.0 - exp(-(factor - knee) / room)) : knee;
    }

    // 색조를 믿을 수 있는 정도. sRGB 인코딩 채널 차이로 잰다 — HSL 채도로 재면 순백·순흑 근처에서
    // 분모가 0 에 가까워져 코드값 4 짜리 차이도 "채도 높음" 이 된다.
    inline float hueConfidence(float3 encoded) {
        float spread = max(encoded.r, max(encoded.g, encoded.b)) - min(encoded.r, min(encoded.g, encoded.b));
        return smoothstep(0.02, 0.12, spread);
    }

    // 세 원색(0/120/240°) 슬라이더를 한 색조에서 섞은 값. x = 색조, y = 채도.
    inline float2 calibrationShift(float hue, float3 hueAdjust, float3 satAdjust) {
        float centers[3] = {0.0, 0.333333, 0.666667};
        float total = 0.0;
        float2 shift = float2(0.0);
        for (int i = 0; i < 3; i++) {
            float distance = abs(hue - centers[i]);
            distance = min(distance, 1.0 - distance);
            float w = max(0.0, 1.0 - distance / 0.22);
            total += w;
            shift += w * float2(hueAdjust[i], satAdjust[i]);
        }
        return total > 1e-4 ? shift / total : shift;
    }

    inline float digitalHueDegrees(float3 c) {
        float mx = max(c.r, max(c.g, c.b));
        float mn = min(c.r, min(c.g, c.b));
        float d = mx - mn;
        if (d <= 1e-6) return 0.0;
        float h;
        if (mx == c.r)      h = (c.g - c.b) / d;
        else if (mx == c.g) h = 2.0 + (c.b - c.r) / d;
        else                h = 4.0 + (c.r - c.g) / d;
        h *= 60.0;
        return h < 0.0 ? h + 360.0 : h;
    }

    // 6색 앵커(R,Y,G,C,B,M)를 hue 원형 선형보간.
    inline float digitalHueBand(float hue, float4 a, float4 b) {
        float anchors[6] = { a.x, a.y, a.z, a.w, b.x, b.y };
        float seg = hue / 60.0;
        float base = floor(seg);
        int i = int(base) % 6;
        int j = (i + 1) % 6;
        float f = seg - base;
        return anchors[i] * (1.0 - f) + anchors[j] * f;
    }
    """
}
