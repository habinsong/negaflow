import CoreImage

// 톤·색 조정, 반전, 표시 경계 커널.
// 커널마다 독립 Metal 라이브러리로 컴파일된다(ChromabaseMetalKernels 참고).
extension ChromabaseMetalKernels {
    static let toneKernelSources: [MetalKernelSource] = [
        MetalKernelSource(name: "negativeLinear", body: """
    [[stitchable]] float4 negativeLinear(coreimage::sample_t src, float3 base,
                                        float3 scale, float grayDensity, float toeDensity, float knee) {
        float3 density = log10(base / max(src.rgb, 1e-5)) * scale;
        float3 straight = 0.18 * pow(10.0, density - grayDensity);
        float3 toe = sign(density) * knee * pow(max(abs(density) / toeDensity, 1e-12), toeDensity * log(10.0));
        return float4(select(straight, toe, density < float3(toeDensity)), src.a);
    }
    """),
        MetalKernelSource(name: "negativeOutputTone", body: """
    [[stitchable]] float4 negativeOutputTone(coreimage::sample_t src, float gain,
                                            float shadowKnee, float highlightKnee, float black) {
        float3 rgb = max(src.rgb * gain, float3(0.0));
        float3 distance = 1.0 - rgb / shadowKnee;
        float3 toe = rgb + black * distance * distance;
        float room = 1.0 - highlightKnee;
        float3 delta = max(rgb - highlightKnee, float3(0.0));
        float3 shoulder = highlightKnee + room * delta / (delta + room);
        float3 mapped = select(rgb, toe, rgb < float3(shadowKnee));
        mapped = select(mapped, shoulder, rgb > float3(highlightKnee));
        return float4(mapped, src.a);
    }
    """),
        MetalKernelSource(name: "colorMixerHSL", body: """
    // 필름 룩 프리셋의 HSL 밴드 조정. 프리셋은 감마로 바꾼 값을 넘긴다. 사용자 슬라이더는
    // colorMixerPerceptual 이다.
    [[stitchable]] float4 colorMixerHSL(
        coreimage::sample_t src,
        float4 hueA, float4 hueB, float4 satA, float4 satB, float4 lumA, float4 lumB
    ) {
        float3 hsl = rgb2hsl(clamp(src.rgb, 0.0, 1.0));
        float centers[8] = {0.0, 0.083333, 0.166667, 0.333333, 0.5, 0.666667, 0.75, 0.833333};
        float hueAdj[8] = {hueA.x, hueA.y, hueA.z, hueA.w, hueB.x, hueB.y, hueB.z, hueB.w};
        float satAdj[8] = {satA.x, satA.y, satA.z, satA.w, satB.x, satB.y, satB.z, satB.w};
        float lumAdj[8] = {lumA.x, lumA.y, lumA.z, lumA.w, lumB.x, lumB.y, lumB.z, lumB.w};
        float bw = 0.14;
        float wsum = 0.0, hueShift = 0.0, satF = 0.0, lumF = 0.0;
        for (int i = 0; i < 8; i++) {
            float dd = abs(hsl.x - centers[i]);
            dd = min(dd, 1.0 - dd);
            float w = max(0.0, 1.0 - dd / bw);
            wsum += w; hueShift += w * hueAdj[i]; satF += w * satAdj[i]; lumF += w * lumAdj[i];
        }
        if (wsum > 1e-4) { hueShift /= wsum; satF /= wsum; lumF /= wsum; }
        float gate = smoothstep(0.04, 0.18, hsl.y);   // 무채색(회색)은 hue 미정 → 보호
        hsl.x = fract(hsl.x + hueShift * 0.0833 * gate + 1.0);  // ±30°
        hsl.y = clamp(hsl.y * (1.0 + satF * gate), 0.0, 1.0);
        hsl.z = clamp(hsl.z + lumF * 0.16 * gate, 0.0, 1.0);
        return float4(clamp(hsl2rgb(hsl), 0.0, 1.0), src.a);
    }
    """),
        MetalKernelSource(name: "colorMixerPerceptual", body: """
    // Color Mixer 사용자 슬라이더 — 8색(빨강~자홍) 각각 색조/채도/광도. hueA/B 처럼 8밴드를 float4 2개로 묶음.
    // 색을 고르는 기준은 sRGB 인코딩 값의 HSL 색조다(선형 값의 색상환은 sRGB 주황 30° 를 13° 에 둔다).
    //   밴드  : 이웃한 두 색 중심 사이를 잇는 선형 보간. 중심 색에는 그 슬라이더가 100% 걸린다.
    //   색조  : ±30°. 밝기와 채도는 그대로다(rotateHueKeepingLightness).
    //   채도  : 휘도를 지키는 chroma 배율(boundedChromaFactor). −1 이면 같은 휘도의 회색이다.
    //   광도  : 인코딩 HSL 밝기를 남은 거리의 32% 까지 옮긴다(가운데 밝기에서 ±0.16). 거리에 비례하므로
    //           어두운 색이 검정으로 뭉개지지 않는다.
    // [0,1] 밖으로 나간 몫(광색역 음수, 1.0 넘는 하이라이트)은 보정 뒤 다시 더한다.
    [[stitchable]] float4 colorMixerPerceptual(
        coreimage::sample_t src,
        float4 hueA, float4 hueB, float4 satA, float4 satB, float4 lumA, float4 lumB
    ) {
        float3 bounded = clamp(src.rgb, 0.0, 1.0);
        float3 encoded = digitalLinearToSRGB(bounded);
        float gate = hueConfidence(encoded);
        if (gate <= 0.0) { return src; }
        float3 hsl = rgb2hsl(encoded);
        float centers[9] = {0.0, 1.0 / 12.0, 1.0 / 6.0, 1.0 / 3.0, 0.5, 2.0 / 3.0, 0.75, 5.0 / 6.0, 1.0};
        float hueAdj[8] = {hueA.x, hueA.y, hueA.z, hueA.w, hueB.x, hueB.y, hueB.z, hueB.w};
        float satAdj[8] = {satA.x, satA.y, satA.z, satA.w, satB.x, satB.y, satB.z, satB.w};
        float lumAdj[8] = {lumA.x, lumA.y, lumA.z, lumA.w, lumB.x, lumB.y, lumB.z, lumB.w};
        int low = 0;
        while (low < 7 && hsl.x >= centers[low + 1]) { low += 1; }
        int high = (low + 1) % 8;
        float along = clamp((hsl.x - centers[low]) / (centers[low + 1] - centers[low]), 0.0, 1.0);
        float turn = mix(hueAdj[low], hueAdj[high], along) * gate / 12.0;
        float depth = mix(satAdj[low], satAdj[high], along) * gate;
        float light = mix(lumAdj[low], lumAdj[high], along) * gate * 0.32;

        float3 rgb = bounded;
        if (abs(turn) > 1e-6) {
            rgb = rotateHueKeepingLightness(rgb, digitalSRGBToLinear(hsl2rgb(float3(fract(hsl.x + turn + 1.0), hsl.yz))));
        }
        if (abs(depth) > 1e-6) {
            float y = dot(rgb, float3(0.2126, 0.7152, 0.0722));
            float3 chroma = rgb - y;
            rgb = y + chroma * boundedChromaFactor(y, chroma, 1.0 + depth, 0.75);
        }
        if (abs(light) > 1e-6) {
            float3 moved = rgb2hsl(digitalLinearToSRGB(clamp(rgb, 0.0, 1.0)));
            moved.z += light * (light < 0.0 ? moved.z : 1.0 - moved.z);
            rgb = digitalSRGBToLinear(clamp(hsl2rgb(moved), 0.0, 1.0));
        }
        return float4(rgb + (src.rgb - bounded), src.a);
    }
    """),
        MetalKernelSource(name: "colorGrade", body: """
    // 필름 룩 프리셋의 어두운/중간/밝은 영역 색조(chroma 주입)+광도. shadow.rgb=hueColor*sat,
    // shadow.a=lum. bb=(blending, balance). 프리셋은 감마로 바꾼 값을 넘긴다. 사용자 슬라이더는
    // colorGradePerceptual 이다.
    [[stitchable]] float4 colorGrade(
        coreimage::sample_t src,
        float4 shadow, float4 mid, float4 high, float2 bb
    ) {
        float3 ycoef = float3(0.2126, 0.7152, 0.0722);
        float y = dot(src.rgb, ycoef);
        float blending = bb.x, balance = bb.y;
        float pivot = clamp(0.5 + balance * 0.30, 0.15, 0.85);
        float wdt = mix(0.10, 0.50, blending);
        float sh = 1.0 - smoothstep(pivot - wdt, pivot + wdt, y);
        float hi = smoothstep(pivot - wdt, pivot + wdt, y);
        float md = clamp(1.0 - abs(y - pivot) / max(wdt, 0.001), 0.0, 1.0);
        float3 shc = shadow.rgb - dot(shadow.rgb, ycoef);
        float3 mdc = mid.rgb - dot(mid.rgb, ycoef);
        float3 hic = high.rgb - dot(high.rgb, ycoef);
        float3 rgb = src.rgb;
        rgb += sh * (shc * 0.75 + shadow.a * 0.22);
        rgb += md * (mdc * 0.75 + mid.a * 0.22);
        rgb += hi * (hic * 0.75 + high.a * 0.22);
        return float4(clamp(rgb, 0.0, 1.0), src.a);
    }
    """),
        MetalKernelSource(name: "colorGradePerceptual", body: """
    // Color Grading 사용자 슬라이더. 영역은 sRGB 인코딩 휘도로 가른다(선형 휘도로 가르면 중간 회색이
    // Shadows 100% 다). 광도를 먼저 옮기고 그 위에 색을 입힌다.
    //
    // 광도: 어두운 영역 → 중간 → 밝은 영역 순서로 앞 단계의 결과에 차례로 건다. 단계마다 기울기가
    // 0 보다 크므로 어떤 조합에서도 톤이 뒤집히지 않는다. 영역 폭의 하한 0.36 과 중간 봉우리의 높이는
    // 그 조건에서 나온다(높이 × 1.552 / 폭 < 1). 어두운 영역을 내리는 쪽은 검정에, 밝은 영역을 올리는
    // 쪽은 흰색에 다가갈수록 줄어 끝에서 뭉개지지 않는다.
    //
    // 색: 휘도를 바꾸지 않는다. 회색 축에서 낼 수 있는 만큼으로 접으므로 검정과 흰색은 그대로이고,
    // 어두운 영역의 광도를 올리거나 밝은 영역의 광도를 내려야 그 자리에 색이 든다.
    inline float gradeBump(float t, float pivot, float width) {
        float reach = t < pivot ? min(width, pivot) : min(width, 1.0 - pivot);
        float u = clamp((t - pivot) / reach, -1.0, 1.0);
        float s = 1.5 * u - 0.5 * u * u * u;
        return 1.0 - s * s;
    }
    [[stitchable]] float4 colorGradePerceptual(
        coreimage::sample_t src,
        float4 shadow, float4 mid, float4 high, float2 bb
    ) {
        float3 ycoef = float3(0.2126, 0.7152, 0.0722);
        float3 bounded = clamp(src.rgb, 0.0, 1.0);
        float3 encoded = digitalLinearToSRGB(bounded);
        float y = dot(encoded, ycoef);
        float pivot = clamp(0.5 + bb.y * 0.30, 0.15, 0.85);
        float width = mix(0.10, 0.50, bb.x);

        float toneWidth = max(width, 0.36);
        float t = y;
        float region = 1.0 - smoothstep(pivot - toneWidth, pivot + toneWidth, t);
        t += 0.22 * shadow.a * region * (shadow.a < 0.0 ? min(1.0, t / 0.4) : 1.0);
        t += min(0.22, min(pivot, 1.0 - pivot) / 1.6) * mid.a * gradeBump(t, pivot, toneWidth);
        region = smoothstep(pivot - toneWidth, pivot + toneWidth, t);
        t += 0.22 * high.a * region * (high.a > 0.0 ? min(1.0, (1.0 - t) / 0.4) : 1.0);
        t = clamp(t, 0.0, 1.0);
        float3 lit = t >= y
            ? 1.0 - (1.0 - encoded) * ((1.0 - t) / max(1.0 - y, 1e-6))
            : encoded * (t / max(y, 1e-6));

        float bright = smoothstep(pivot - width, pivot + width, y);
        float middle = 4.0 * bright * (1.0 - bright);
        float3 tint = 0.75 * (
            (1.0 - bright) * (shadow.rgb - dot(shadow.rgb, ycoef)) +
            middle * (mid.rgb - dot(mid.rgb, ycoef)) +
            bright * (high.rgb - dot(high.rgb, ycoef)));
        float3 rgb = digitalSRGBToLinear(clamp(lit, 0.0, 1.0));
        float room = min(chromaScaleHeadroom(t, tint), 1.0e4);
        float knee = 0.75 * room, rest = room - knee;
        float amount = knee >= 1.0 ? 1.0 : (rest > 1e-6 ? knee + rest * (1.0 - exp(-(1.0 - knee) / rest)) : knee);
        float3 chroma = lit + tint * amount - t;
        float3 tinted = digitalSRGBToLinear(clamp(t + chroma * min(1.0, chromaScaleHeadroom(t, chroma)), 0.0, 1.0));
        float before = dot(rgb, ycoef), after = dot(tinted, ycoef);
        rgb = after > before
            ? tinted * (before / max(after, 1e-9))
            : 1.0 - (1.0 - tinted) * ((1.0 - before) / max(1.0 - after, 1e-9));
        return float4(rgb + (src.rgb - bounded), src.a);
    }
    """),
        MetalKernelSource(name: "bwToning", body: """
    [[stitchable]] float4 bwToning(coreimage::sample_t src, float3 shadowTint, float3 highlightTint, float2 control) {
        float3 ycoef = float3(0.2126, 0.7152, 0.0722);
        float y = clamp(dot(src.rgb, ycoef), 0.0, 1.0);
        float strength = clamp(control.x, 0.0, 1.0);
        float mode = control.y;

        float shadowReach = mix(0.68, 0.92, mode);
        float highlightReach = mix(0.38, 0.76, mode);
        float shadowWeight = (1.0 - smoothstep(0.18, shadowReach, y));
        float highlightWeight = smoothstep(1.0 - highlightReach, 0.98, y);
        float crossover = smoothstep(0.22, 0.86, y);
        float3 tint = mix(shadowTint, highlightTint, crossover);

        float tintY = max(dot(tint, ycoef), 0.001);
        float3 toned = y * (tint / tintY);
        float toneMask = clamp(shadowWeight * mix(0.95, 0.68, mode) + highlightWeight * mix(0.30, 0.72, mode), 0.0, 1.0);
        float amount = strength * mix(0.18, 0.36, mode) * toneMask;

        float density = mix(
            1.0 - 0.060 * strength * shadowWeight,
            1.0 - 0.026 * strength * smoothstep(0.36, 0.92, y),
            mode
        );
        float3 rgb = mix(float3(y), toned, amount) * density;
        return float4(clamp(rgb, 0.0, 1.0), src.a);
    }
    """),
        MetalKernelSource(name: "calibrationPrimaries", body: """
    // 필름 룩 프리셋의 R(0°)/G(120°)/B(240°) 원색 색조 회전 + 채도 배율(넓은 밴드). 프리셋은 감마로
    // 바꾼 값을 넘긴다. 사용자 슬라이더는 calibrationPerceptual 이다.
    [[stitchable]] float4 calibrationPrimaries(coreimage::sample_t src, float3 hue, float3 sat) {
        float3 hsl = rgb2hsl(clamp(src.rgb, 0.0, 1.0));
        float2 shift = calibrationShift(hsl.x, hue, sat);
        float gate = smoothstep(0.03, 0.16, hsl.y);
        hsl.x = fract(hsl.x + shift.x * 0.08 * gate + 1.0);
        hsl.y = clamp(hsl.y * (1.0 + shift.y * gate), 0.0, 1.0);
        return float4(clamp(hsl2rgb(hsl), 0.0, 1.0), src.a);
    }
    """),
        MetalKernelSource(name: "calibrationPerceptual", body: """
    // Calibration 사용자 슬라이더. 색조와 채도의 식은 colorMixerPerceptual 과 같고 밴드만 넓다.
    [[stitchable]] float4 calibrationPerceptual(coreimage::sample_t src, float3 hue, float3 sat) {
        float3 bounded = clamp(src.rgb, 0.0, 1.0);
        float3 encoded = digitalLinearToSRGB(bounded);
        float gate = hueConfidence(encoded);
        if (gate <= 0.0) { return src; }
        float3 hsl = rgb2hsl(encoded);
        float2 shift = calibrationShift(hsl.x, hue, sat) * gate;
        float3 rgb = bounded;
        if (abs(shift.x) > 1e-6) {
            rgb = rotateHueKeepingLightness(
                rgb, digitalSRGBToLinear(hsl2rgb(float3(fract(hsl.x + shift.x * 0.08 + 1.0), hsl.yz))));
        }
        if (abs(shift.y) > 1e-6) {
            float y = dot(rgb, float3(0.2126, 0.7152, 0.0722));
            float3 chroma = rgb - y;
            rgb = y + chroma * boundedChromaFactor(y, chroma, 1.0 + shift.y, 0.75);
        }
        return float4(rgb + (src.rgb - bounded), src.a);
    }
    """),
        MetalKernelSource(name: "channelPowerGain", body: """
    // 채널별 거듭제곱·게인(자동 색상). c' = gain·c^exponent — 중립축 적합(ln c = α + β·ln Ȳ)을
    // 정확히 뒤집는다. 0 이하 값은 그대로 둔다(거듭제곱이 정의되지 않는다).
    // 증거가 덮는 채널 범위 [low, high] 밖은 경계에서의 보정 배율을 그대로 곱한다 — 감마 항을
    // 외삽하지 않는다(c' = c · gain · t^(exponent−1), t = clamp(c, low, high)). 범위 안은 위 식과 같다.
    [[stitchable]] float4 channelPowerGain(coreimage::sample_t src, float3 exponent, float3 gain,
                                           float3 low, float3 high) {
        float3 c = max(src.rgb, float3(1e-12));
        float3 t = clamp(c, low, high);
        float3 corrected = c * gain * pow(t, exponent - 1.0);
        return float4(select(src.rgb, corrected, src.rgb > float3(0.0)), src.a);
    }
    """),
        MetalKernelSource(name: "exposureShoulder", body: """
    // 노출 EV>0. 확산 화이트(knee) 아래는 정확히 gain 배, 그 위 휘도는 1.0 에 점근하는 지수
    // 숄더로 접는다(C1 연속). blend 는 0(EV 0, 항등)에서 1(마스터 헤드룸 소진)로 오른다.
    // 휘도 비로 RGB 를 함께 늘려 색비(화이트밸런스)를 유지하고, gamut 초과 채도는 출력 경계의
    // hue 보존 soft-clip 이 맡는다. EV<=0 은 이 커널을 쓰지 않는다(순수 선형 곱).
    [[stitchable]] float4 exposureShoulder(coreimage::sample_t src, float gain, float knee, float blend) {
        float3 rgb = src.rgb * gain;
        float y = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        if (y <= knee) { return float4(rgb, src.a); }
        float room = 1.0 - knee;
        float shoulder = 1.0 - room * exp(-(y - knee) / room);
        return float4(rgb * (mix(y, shoulder, blend) / y), src.a);
    }
    """),
        MetalKernelSource(name: "chromaScaleBounded", body: """
    // 채도·색 깊이 배율. 휘도(Rec.709)를 앵커로 chroma 를 factor 배 하되, 키우는 쪽(factor>1)은
    // 어느 채널이 0 또는 1 에 닿는 배율(limit)을 넘지 못하게 접는다. 선형 배율만 쓰면 채도가
    // 높은 화소의 한 채널이 범위 밖으로 나가 뒤 단계에서 채널별로 잘리고, 그 채널의 비율이
    // 깨져 색조가 돌아간다.
    //   factor <= knee : 그대로 factor (knee = 1 + kneeFraction·(limit−1))
    //   factor  > knee : knee + room·(1 − exp(−(factor−knee)/room)), room = limit − knee
    // 접히는 구간은 knee 에서 기울기 1 로 이어지고 limit 에 점근하므로 슬라이더는 단조이며
    // 경계에 정확히 닿지는 않는다. 이미 경계 밖인 화소(limit 1)는 더 키우지 않는다. 줄이는
    // 쪽(factor<=1)은 경계 안에서 안전하므로 손대지 않는다. 휘도는 항상 보존한다.
    // sample 은 곱해진 알파를 포함하므로 색을 먼저 되돌린 뒤 계산하고 다시 곱한다.
    [[stitchable]] float4 chromaScaleBounded(coreimage::sample_t src, float factor, float kneeFraction) {
        float alpha = src.a;
        if (alpha <= 1e-6) { return src; }
        float3 rgb = src.rgb / alpha;
        float y = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        float3 chroma = rgb - float3(y);
        float scale = boundedChromaFactor(y, chroma, factor, kneeFraction);
        return float4((float3(y) + chroma * scale) * alpha, alpha);
    }
    """),
        MetalKernelSource(name: "vibranceKeepingLuma", body: """
    // 비브런스. 채도가 낮은 색을 먼저 바꾸고 붉은 쪽(피부)은 덜 바꾼다. Rec.709 휘도를 지키고, 키우는
    // 쪽은 chromaScaleBounded 와 같은 끝 보호를 쓴다. Windows `vibrance_factor` 와 같은 식이다.
    [[stitchable]] float4 vibranceKeepingLuma(coreimage::sample_t src, float amount, float kneeFraction) {
        float alpha = src.a;
        if (alpha <= 1e-6) { return src; }
        float3 rgb = src.rgb / alpha;
        float high = max(rgb.r, max(rgb.g, rgb.b));
        float low = min(rgb.r, min(rgb.g, rgb.b));
        float grayness = clamp(low / max(high, 1e-6), 0.0, 1.0);
        float warmth = clamp((rgb.r - rgb.g) / max(high - low, 1e-6), 0.0, 1.0);
        float strength = amount > 0.0
            ? 2.3 * sqrt(grayness) * (1.0 - 0.6 * warmth)
            : 0.75 * (1.0 - 0.36 * warmth) * (1.0 - 0.26 * grayness);
        float y = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        float3 chroma = rgb - float3(y);
        float scale = boundedChromaFactor(y, chroma, 1.0 + amount * strength, kneeFraction);
        return float4((float3(y) + chroma * scale) * alpha, alpha);
    }
    """),
        MetalKernelSource(name: "basicTone", body: """
    // Basic Tone — photometric 렌더(적정 미드 = linear 0.18 = sRGB 0.46) 기준.
    // 마스크·델타·대비 피벗은 **sRGB 감마 도메인**(지각 균등)에서 정의하고, 목표 luma 를
    // linear 로 되돌려 `withLuma` 로 싣는다(밝힘은 additive, 어둡힘은 채널비 보존).
    // 2026-07-18 재캘리브레이션: 과거 마스크는 옛 로그-직결 렌더(미드 linear 0.5~0.6)의
    // linear 좌표라, photometric 미드(0.18)에서 Shadows 마스크 = 1.0, Blacks = 0.65 로
    // 미드를 통째로 침범하고 Contrast 피벗(linear 0.5 = sRGB 0.74)이 미드를 일방적으로
    // 눌렀다. AutoAdjust.autoTone 의 역산은 이 마스크·계수와 반드시 동기 유지(BasicToneModel).
    //
    // 2026-11-08 단조 합성: 단계마다 앞 단계의 출력에 차례로 건다(대비 → 농도 → 명부 → 암부 → 흰색 →
    // 검정). 각 단계는 그 자체로 단조인 사상이라 합성도 단조이고, 어떤 슬라이더 조합에서도 톤이
    // 뒤집히지 않는다. 예전에는 마스크를 모두 원래 휘도에서 재서 더했는데, 마스크 경계 기울기 × 계수가
    // 1 을 넘는 곳에서 뒤집혔다 — 암부 −1(인코딩 0.023), 흰색 −2(0.046), 무작위 조합 400개 중 158개가
    // 1 코드값 넘게 역전(최대 0.11). 단조 조건(|계수 × 마스크 기울기| < 1)을 지키려고:
    //   · 암부 상단 경계 0.32→0.30(+1 에서 기울기 1.07 → 0.94)
    //   · 암부를 내리는 쪽은 검정에서부터 넓게 오르는 마스크(smoothstep 0~0.20)
    //   · 흰색·검정 ±1 을 넘는 몫은 같은 단계를 한 번 더 건다(단계 하나는 |값| ≤ 1)
    //   · 검정을 내리는 쪽은 0~0.03 을 선형으로 오르는 마스크와 0 바닥(뭉개지되 뒤집히지 않는다)
    // 검정 한 단계(|amount| ≤ 1). 올리는 쪽은 smoothstep 0~0.03 상승(기울기가 양수라 단조), 내리는 쪽은
    // t − c·min(1, t/0.03)·fall: 0~0.03 기울기 1 − c/0.03 이 음수가 되는 만큼은 0 에 붙는다.
    inline float basicToneBlacks(float t, float amount) {
        float fall = 1.0 - smoothstep(0.14, 0.30, t);
        if (amount >= 0.0) { return t + amount * 0.06 * smoothstep(0.0, 0.03, t) * fall; }
        return max(t + amount * 0.06 * min(1.0, max(t, 0.0) / 0.03) * fall, 0.0);
    }
    [[stitchable]] float4 basicTone(
        coreimage::sample_t src,
        float contrastAmount,
        float densityAmount,
        float highlightAmount,
        float shadowAmount,
        float whitesAmount,
        float blacksAmount
    ) {
        float3 ycoef = float3(0.2126, 0.7152, 0.0722);
        float3 sourceRGB = toneSafeUnitRGB(src.rgb);
        float y = dot(sourceRGB, ycoef);
        float target = srgbEncodeLuma(clamp(y, 0.0, 1.0));

        // Contrast: photometric 미드(sRGB 0.46) 피벗의 파워 대비 — 끝점(0/1)·피벗 고정.
        // 양수 지수 2^(c·0.9)(최대 1.87), 음수 2^(c·0.7)(최소 0.62 — 소프트). 음수는 지수<1 이
        // 검정 부근을 들어올리므로 저역 가드(smoothstep 0.12~0.30)로 절대 검정~딥섀도를
        // 원본에 앵커한다(계약: Contrast −1 이 절대 검정을 회색으로 띄우면 안 된다).
        float contrast = clamp(contrastAmount, -1.0, 1.0);
        if (abs(contrast) > 1e-4) {
            float pivot = 0.46;
            float e = pow(2.0, contrast * (contrast > 0.0 ? 0.9 : 0.7));
            float curved = target < pivot
                ? pivot * pow(target / pivot, e)
                : 1.0 - (1.0 - pivot) * pow((1.0 - target) / (1.0 - pivot), e);
            float blend = contrast > 0.0 ? 1.0 : smoothstep(0.12, 0.30, target);
            target = mix(target, curved, blend);
        }

        // Density: 미드톤 농도(+ 가 어둡게) — 미드(0.46) 중심 대역(full 0.36~0.58). 기울기 0.83.
        float density = clamp(densityAmount, -1.0, 1.0);
        target -= density * 0.10 * smoothstep(0.18, 0.36, target) * (1.0 - smoothstep(0.58, 0.76, target));

        // Highlights: 일반 현상 도구 규약 — 값을 올리면 명부가 밝아진다(내리면 recovery). 기울기 0.6.
        float highlight = clamp(highlightAmount, -1.0, 1.0);
        target += highlight * 0.10 * smoothstep(0.55, 0.80, target);

        // Shadows: 가시 암부(sRGB 0.08~0.30 full)를 들어올리되 절대 검정(<0.02)은 앵커,
        // 미드(0.46)에는 도달 전에 0 으로 테이퍼 — 미드 침범 금지. 내리는 쪽은 검정에서부터 오른다.
        float shadow = clamp(shadowAmount, -1.0, 1.0);
        float shadowRise = shadow > 0.0 ? smoothstep(0.02, 0.08, target) : smoothstep(0.0, 0.20, target);
        target += shadow * 0.10 * shadowRise * (1.0 - smoothstep(0.30, 0.46, target));

        // Whites: 최상단 백점 영역. 범위는 DevelopToneRange.whites(±2) — ±1 을 넘는 몫은 같은 단계를
        // 한 번 더 건다(단계 하나의 기울기 0.75).
        float whites = clamp(whitesAmount, -2.0, 2.0);
        float whitesFirst = clamp(whites, -1.0, 1.0);
        target += whitesFirst * 0.12 * smoothstep(0.68, 0.92, target);
        target += (whites - whitesFirst) * 0.12 * smoothstep(0.68, 0.92, target);

        // Blacks: 흑점 제어 — 순검정 바로 위 띠(full 0.03~0.14), y=0 앵커. 범위 ±2(±1 씩 두 단계).
        float blacks = clamp(blacksAmount, -2.0, 2.0);
        float blacksFirst = clamp(blacks, -1.0, 1.0);
        target = basicToneBlacks(target, blacksFirst);
        target = basicToneBlacks(target, blacks - blacksFirst);

        float newY = srgbDecodeLuma(clamp(target, 0.0, 1.0));
        return float4(applyToneLuma(src.rgb, sourceRGB, y, newY), src.a);
    }
    """),
        MetalKernelSource(name: "parametricToneCurve", body: """
    // 파라메트릭 톤 커브 — 인코딩 휘도 위의 단조 3차 Hermite(ParametricToneCurve.value 와 같은 식).
    // 매듭 x0=0·x5=1 은 고정이고 안쪽 네 개(knotX, knotY)와 여섯 기울기(tangentLow = m0..m2,
    // tangentHigh = m3..m5)는 CPU 가 장면 백분위와 슬라이더로 한 번 계산해 넘긴다.
    [[stitchable]] float4 parametricToneCurve(
        coreimage::sample_t src,
        float4 knotX,
        float4 knotY,
        float3 tangentLow,
        float3 tangentHigh
    ) {
        float3 ycoef = float3(0.2126, 0.7152, 0.0722);
        float3 sourceRGB = toneSafeUnitRGB(src.rgb);
        float y = dot(sourceRGB, ycoef);
        float g = srgbEncodeLuma(clamp(y, 0.0, 1.0));

        float x0 = 0.0, x1 = knotX.x, y0 = 0.0, y1 = knotY.x, m0 = tangentLow.x, m1 = tangentLow.y;
        if (g >= knotX.x) { x0 = knotX.x; x1 = knotX.y; y0 = knotY.x; y1 = knotY.y; m0 = tangentLow.y; m1 = tangentLow.z; }
        if (g >= knotX.y) { x0 = knotX.y; x1 = knotX.z; y0 = knotY.y; y1 = knotY.z; m0 = tangentLow.z; m1 = tangentHigh.x; }
        if (g >= knotX.z) { x0 = knotX.z; x1 = knotX.w; y0 = knotY.z; y1 = knotY.w; m0 = tangentHigh.x; m1 = tangentHigh.y; }
        if (g >= knotX.w) { x0 = knotX.w; x1 = 1.0; y0 = knotY.w; y1 = 1.0; m0 = tangentHigh.y; m1 = tangentHigh.z; }
        float h = x1 - x0;
        float t = clamp((g - x0) / h, 0.0, 1.0);
        float t2 = t * t, t3 = t2 * t;
        float curved = (2.0 * t3 - 3.0 * t2 + 1.0) * y0 + (t3 - 2.0 * t2 + t) * h * m0
            + (-2.0 * t3 + 3.0 * t2) * y1 + (t3 - t2) * h * m1;
        float target = srgbDecodeLuma(clamp(curved, 0.0, 1.0));
        return float4(applyToneLuma(src.rgb, sourceRGB, y, target), src.a);
    }
    """),
        MetalKernelSource(name: "filmGrain", body: """
    // 필름 그레인 — 평균 0 노이즈를 휘도 가중으로 더한다. 미드톤에서 가장 크고 순검정·순백에서 사라진다.
    // [0,1] 밖의 값(sRGB 밖 색, 확장 명부)은 자르지 않는다. frame = (minX, maxY).
    [[stitchable]] float4 filmGrain(coreimage::sample_t src, float2 frame, float cell, float amount,
                                    coreimage::destination dest) {
        float y = dot(src.rgb, float3(0.2126, 0.7152, 0.0722));
        float w = smoothstep(0.02, 0.16, y) * (1.0 - smoothstep(0.82, 1.0, y));
        float noise = grainField(grainPixel(dest.coord(), frame), cell, 3u);
        return float4(src.rgb + float3(noise * amount * w), src.a);
    }
    """),
        MetalKernelSource(name: "halationSource", body: """
    // 헐레이션을 일으키는 명부만 남긴다. 휘도 0.48 에서 시작해 0.73 부터 전부 통과한다.
    [[stitchable]] float4 halationSource(coreimage::sample_t src) {
        float mask = clamp((dot(src.rgb, float3(0.2126, 0.7152, 0.0722)) - 0.5) * 4.0 + 0.08, 0.0, 1.0);
        return float4(src.rgb * mask, src.a);
    }
    """),
        MetalKernelSource(name: "halationScreen", body: """
    // 번진 명부를 붉게 물들여 스크린으로 얹는다. 1 을 넘는 명부는 스크린 식에서 어두워지므로 여백을
    // 0 으로 본다.
    [[stitchable]] float4 halationScreen(coreimage::sample_t src, coreimage::sample_t glow, float strength) {
        float3 warm = max(glow.rgb, float3(0.0)) * float3(0.85, 0.40, 0.18) * strength;
        return float4(src.rgb + warm * (1.0 - clamp(src.rgb, 0.0, 1.0)), src.a);
    }
    """),
        MetalKernelSource(name: "vignetteExposure", body: """
    // 비네트는 가장자리의 노출이다. geometry = (중심 x, 중심 y, 짧은 변, 값). 어둡게 하는 쪽은 배율을
    // 그대로 곱하고, 밝게 하는 쪽은 휘도 1 에서 배율이 1 이 되게 해 흰색을 넘기지 않는다. 두 쪽 모두
    // 검정은 검정으로 남는다.
    [[stitchable]] float4 vignetteExposure(coreimage::sample_t src, float4 geometry,
                                           coreimage::destination dest) {
        float2 offset = dest.coord() - geometry.xy;
        float edge = smoothstep(0.34, 0.72, length(offset) / geometry.z);
        float amount = 0.42 * abs(geometry.w) * edge;
        float y = clamp(dot(src.rgb, float3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
        float scale = geometry.w > 0.0 ? 1.0 - amount : 1.0 / (1.0 - amount * (1.0 - y));
        return float4(src.rgb * scale, src.a);
    }
    """),
        MetalKernelSource(name: "gamutSoftClip", body: """
    // Constant-hue gamut soft-clip. 채도/톤 부스트가 채널을 [0,1] 밖으로 밀면, 채널별 하드
    // 클립이 채널 비율을 깨뜨려 hue가 틀어진다(명부 노랑, 암부/미드 보라, 채널별 크러시).
    // 대신 luma는 보존한 채 chroma만 줄여(중립으로 desaturate) gamut 안으로 들인다.
    [[stitchable]] float4 gamutSoftClip(coreimage::sample_t src) {
        return float4(toneSafeUnitRGB(src.rgb), src.a);
    }
    """),
        MetalKernelSource(name: "naturalToneSpline5", body: """
    // 5 매듭 자연 3차 스플라인 톤 커브를 **받은 값에 직접** 건다. 매듭 x = (0, xs.xyz, 1),
    // y = (xs.w, ys.xyz, ys.w), 2차 미분 = (0, ms.xyz, 0). CIToneCurve 처럼 제곱근 위에서
    // 계산하지 않는다 — sRGB 인코딩 값에 CIToneCurve 를 걸면 감마가 두 번 걸린다.
    // [0,1] 밖은 끝값으로 고정한다(윈도우 `scanner_profile_grade.cpp` `tone_curve`).
    inline float naturalToneSplineChannel(float v, float4 xs, float4 ys, float4 ms) {
        if (v <= 0.0) { return xs.w; }
        if (v >= 1.0) { return ys.w; }
        float x[5] = {0.0, xs.x, xs.y, xs.z, 1.0};
        float y[5] = {xs.w, ys.x, ys.y, ys.z, ys.w};
        float m[5] = {0.0, ms.x, ms.y, ms.z, 0.0};
        int s = 0;
        while (s + 1 < 4 && v > x[s + 1]) { s += 1; }
        float w = x[s + 1] - x[s];
        float a = (x[s + 1] - v) / w;
        float b = 1.0 - a;
        return a * y[s] + b * y[s + 1] + ((a * a * a - a) * m[s] + (b * b * b - b) * m[s + 1]) * w * w / 6.0;
    }
    [[stitchable]] float4 naturalToneSpline5(coreimage::sample_t src, float4 xs, float4 ys, float4 ms) {
        return float4(
            naturalToneSplineChannel(src.r, xs, ys, ms),
            naturalToneSplineChannel(src.g, xs, ys, ms),
            naturalToneSplineChannel(src.b, xs, ys, ms),
            src.a);
    }
    """),
        MetalKernelSource(name: "targetGamutSoftClip", body: """
    // 같은 접기를 **목적 색공간의 선형 기본색**에서 한다. 선형 sRGB → 목적 공간(m0~m2) →
    // toneSafeUnitRGB → 선형 sRGB(i0~i2). 한 커널 안에서 float 로 오가므로 중간 정밀도를 잃지
    // 않는다. Display P3·Adobe RGB 로 내보낼 때 sRGB 밖이지만 그 공간 안인 색은 그대로 남는다.
    [[stitchable]] float4 targetGamutSoftClip(
        coreimage::sample_t src,
        float4 m0, float4 m1, float4 m2,
        float4 i0, float4 i1, float4 i2
    ) {
        float3 target = float3(dot(m0.xyz, src.rgb), dot(m1.xyz, src.rgb), dot(m2.xyz, src.rgb));
        float3 folded = toneSafeUnitRGB(target);
        return float4(dot(i0.xyz, folded), dot(i1.xyz, folded), dot(i2.xyz, folded), src.a);
    }
    """),
        MetalKernelSource(name: "negativeInvert", body: """
    // NegativeInversion 고정 인화 응답(NegativeInversion.swift CPU 참조와 동일).
    // Dmin 정규화 밀도 d 에 H&D 숄더형 단일 해석 곡선을 적용한다:
    //   log10(P) = yCeil − amplitude·exp(−(rate·d)^shape)
    // 장면 percentile을 읽지 않으므로 같은 필름 밀도는 프레임 내용과 무관하게 항상 같은 값이
    // 된다. 베이스보다 밝은 비필름 입력(백라이트/퍼포레이션, 음의 밀도)은 로그 출력 공간에서
    // 토우 점대칭 연속 y(−|d|) = 2·log10(toe) − y(|d|) — 단조 보존, 토우 아래 유한 양수
    // (정확히 0 픽셀·평탄면이 구조적으로 없다 — 히스토그램 0 벽 방지).
    [[stitchable]] float4 negativeInvert(
        coreimage::sample_t src,
        float4 dmin,       // 채널별 베이스 투과율 (w 미사용)
        float4 dmaxNorm,   // 채널별 측정/프리셋/명목 밀도 범위 (w 미사용)
        float4 response    // x=yCeil, y=amplitude, z=rate, w=shape
    ) {
        float3 t = max(src.rgb, 1e-5);
        float3 d = log10(dmin.xyz / t) / max(dmaxNorm.xyz, float3(1e-6));
        // pow(0, shape) 는 fast-math 에서 NaN 위험 — 하한 1e-12 로 같은 극한값을 보장한다.
        float3 arg = pow(max(response.z * abs(d), float3(1e-12)), float3(response.w));
        float3 y = float3(response.x) - response.y * exp(-arg);
        float3 toeY = float3(response.x - response.y);
        float3 mirrored = 2.0 * toeY - y;
        float3 outY = select(mirrored, y, d >= float3(0.0));
        return float4(pow(float3(10.0), outY), src.a);
    }
    """),
        MetalKernelSource(name: "highlightDesaturate", body: """
    // 명부 chroma desaturation (HIGHLIGHT_TONE_REDESIGN.md §5 옵션 C).
    // per-channel 반전/AutoLevels 가 명부에서 채널 비율을 틀어 남긴 "명부 따뜻함"(중립이어야 할
    // 밝은 회색이 R>B 로 노랗게, 측정 R-B≈10~13)을 제거한다. luma 는 보존하고, y 가 startY 위로
    // 갈수록 chroma 를 0(중립 white)으로 수렴시킨다. 이미 채도가 낮은(거의 중립) 명부일수록 강하게
    // 당기되, 채도가 높은 명부(노을·네온 등 의도된 색)는 desat 을 약하게 둬 탈색을 막는다
    // (lowChromaBias: 고채도 보호). 명부에서 rgb 비율을 중립으로 수렴시키는 표준 하이라이트 탈채도.
    [[stitchable]] float4 highlightDesaturate(coreimage::sample_t src, float strength, float startY) {
        float3 ycoef = float3(0.2126, 0.7152, 0.0722);
        float y = clamp(dot(src.rgb, ycoef), 0.0, 1.0);
        float3 chroma = src.rgb - float3(y);
        float sat = length(chroma);
        float hiMask = smoothstep(startY, 1.0, y);
        // 고채도(의도된 색)는 보호: 채도가 클수록 desat 약화. 중립 부근(작은 sat)만 강하게 중립화.
        float lowChromaBias = 1.0 - smoothstep(0.06, 0.22, sat);
        float desat = hiMask * strength * lowChromaBias;
        float3 rgb = clamp(float3(y) + chroma * (1.0 - desat), 0.0, 1.0);
        return float4(rgb, src.a);
    }
    """),
        MetalKernelSource(name: "ditherAdd", body: """
    // 8bit 양자화 banding dithering. sRGB 인코딩된 src 에 ±0.5/255(8bit 1스텝 이내) 노이즈를
    // 더한다. noise 는 [0,1] white noise. alpha 는 src 그대로 보존(LinearDodge 의 알파 합성 버그
    // 회피). banding 경계 픽셀만 인접 양자화 스텝으로 분산되고 디테일/평균 톤은 보존된다.
    [[stitchable]] float4 ditherAdd(coreimage::sample_t src, coreimage::sample_t noise) {
        // 샘플은 premultiplied 다. 잡음에도 알파를 곱해야 투명한 곳(원근 보정의 빈 곳)에 색이 생기지
        // 않는다. 불투명한 화소는 예전과 같다.
        float3 d = (noise.rgb - float3(0.5)) / 255.0;
        return float4(src.rgb + d * src.a, src.a);
    }
    """),
        MetalKernelSource(name: "channelClippingOverlay", body: """
    // Preview-only RGB channel clipping overlay. Core Image samples and kernel outputs are
    // premultiplied, so warning colors are multiplied by the overlay opacity before return.
    // A channel exactly at the SDR boundary is clipped by definition (<= 0 or >= 1).
    [[stitchable]] float4 channelClippingOverlay(coreimage::sample_t src) {
        if (src.a <= 1e-6) return float4(0.0);
        float3 rgb = src.rgb / src.a;
        bool shadow = any(rgb <= float3(0.0));
        bool highlight = any(rgb >= float3(1.0));
        if (!shadow && !highlight) return float4(0.0);

        constexpr float opacity = 0.62;
        constexpr float3 shadowColor = float3(0.055, 0.24, 0.82);
        constexpr float3 highlightColor = float3(0.90, 0.07, 0.055);
        constexpr float3 mixedColor = float3(0.64, 0.10, 0.70);
        float3 color = shadow && highlight ? mixedColor : (highlight ? highlightColor : shadowColor);
        return float4(color * opacity, opacity);
    }
    """),
    ]
}
