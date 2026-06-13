#include <metal_stdlib>
using namespace metal;

// オーロラ 1 レイヤー（ガウシアンで透けるソフトな帯）。
// env は x 全域で「常に正・最小値を持つ滑らかなうねり」なので途切れない。
// bandAmp は音の振幅（その x 位置の周波数帯レベル）で、帯を上下に広げる。
static half4 auroraLayer(float2 uv, float time, float3 ca, float3 cb,
                         float intensity, float bandAmp, float seed, float alphaScale) {
    float env = 0.55;
    env += sin(uv.x * 6.2831 + time * 1.10 + seed) * 0.22;
    env += sin(uv.x * 9.00  - time * 0.80 + seed * 2.0) * 0.13;
    env += sin(uv.x * 15.0  + time * 1.60 + seed) * 0.08;
    env = max(env, 0.12);

    // 帯の半分高さ: 細い線(base) + 微小うねり + 音の振幅。
    // ★ 最大音量(audio=1)で halfH=0.45 → 中心±0.45 = 高さの 90% まで伸びる。
    //   そこで上限クランプして突き抜け・潰れを防ぐ。
    float audio = clamp(bandAmp, 0.0, 1.0);
    float halfH = 0.025 + env * 0.035 + audio * 0.50;
    halfH = min(halfH, 0.48);

    float dist = abs(uv.y - 0.5);
    float g = dist / max(halfH, 0.001);
    float a = exp(-g * g * 1.4) * alphaScale;

    float hue = uv.x * 0.7 + time * 0.08 + seed;
    half3 col = mix(half3(ca), half3(cb), half(0.5 + 0.5 * sin(hue * 6.2831)));

    return half4(col * half(a), half(a));
}

// スペクトルを横位置でサンプル（隣接ビン線形補間）。左=低域→右=高域。
static float sampleSpectrum(device const float *spectrum, int count, float x) {
    if (count <= 0) return 0.0;
    if (count == 1) return spectrum[0];
    float fx = clamp(x, 0.0, 0.99999) * float(count - 1);
    int i0 = int(fx);
    int i1 = min(i0 + 1, count - 1);
    float frac = fx - float(i0);
    return mix(spectrum[i0], spectrum[i1], frac);
}

// オーロラ波形（音反応）。
// spectrum[] = 対数間隔バンド振幅(左=低域→右=高域)。x 位置でそのバンドの高さを出すので
// 横方向で形が変わる（スペクトラムアナライザ的）。一律の音量加算はしない＝ただ太くならない。
// 色 c1/c2/c3 はパレット。intensity は再生中の基礎的な動き。
[[ stitchable ]] half4 auroraWave(float2 position, half4 color, float2 size,
                                  float time, float3 c1, float3 c2, float3 c3,
                                  float intensity,
                                  device const float *spectrum, int spectrumCount) {
    float2 uv = position / size;

    // 低域=左 → 高域=右 になるよう x を反転してサンプル。
    float sx = 1.0 - uv.x;
    float bandAmp = sampleSpectrum(spectrum, spectrumCount, sx);
    float detail  = sampleSpectrum(spectrum, spectrumCount,
                                   sx + 0.5 / float(max(spectrumCount, 1)));
    bandAmp = bandAmp * 0.85 + detail * 0.15;

    // 無音帯でも生きてるように、全幅に流れる多重うねりを底に敷く。
    // 横方向の周波数を複数重ねるので、低域(左)が静かでも平坦にならない。
    float amb = 0.30
              + 0.20 * sin(time * 1.30 + uv.x * 7.0)
              + 0.13 * sin(time * 0.80 - uv.x * 3.2 + 1.7)
              + 0.09 * sin(time * 2.10 + uv.x * 12.0);
    amb = max(amb, 0.10) * (0.45 + 0.55 * intensity);
    bandAmp = max(bandAmp, amb * 0.28);

    half4 l1 = auroraLayer(uv, time,        c1, c2, intensity, bandAmp,        0.0, 0.55);
    half4 l2 = auroraLayer(uv, time * 0.85, c2, c3, intensity, bandAmp * 0.85, 2.3, 0.45);
    half4 l3 = auroraLayer(uv, time * 1.20, c1, c3, intensity, bandAmp * 0.70, 4.1, 0.30);

    half3 col = l1.rgb + l2.rgb + l3.rgb;
    half a = clamp(l1.a + l2.a + l3.a, half(0.0), half(0.85));

    // 両端を滑らかにフェード（プツッと切れる感を消す）
    float edge = smoothstep(0.0, 0.12, uv.x) * smoothstep(1.0, 0.88, uv.x);
    col *= half(edge);
    a   *= half(edge);

    return half4(col, a);
}

// ============================================================================
// Bleed: 画面の縁(四辺)から内側へにじむオーロラ。
//   再生が始まると上端から下へ liquid に広がり(reveal 0→1)、
//   静かなパートは細く呼吸、サビ(energy 大)で一気に bloom 膨張して白金が差す。
//   energy / reveal は Swift 側でエンベロープ済みの 0..1 を渡す。
// ============================================================================
// 1 辺の寄与を加算する。各辺を独立に足すので、角では隣の辺と滑らかに重なり
// 「斜めの継ぎ目」が出ない（min による最近接切替を使わない）。
static void addBleedEdge(float dNorm, float posAlong, float time,
                         float3 c1, float3 c2, float3 c3, float energy, float breath,
                         device const float *spectrum, int spectrumCount,
                         thread half3 &colSum, thread float &aSum) {
    float amp = sampleSpectrum(spectrum, spectrumCount, clamp(posAlong, 0.0, 1.0));
    float thickness = 0.0050 + breath * 0.0020 + energy * 0.0040 + amp * 0.0120;
    float g = dNorm / max(thickness, 0.0008);
    float glow = exp(-g);                       // 柔らかい指数減衰
    float hue = posAlong * 2.0 + time * 0.06;
    float w1 = 0.5 + 0.5 * sin(hue * 6.2831);
    float w2 = 0.5 + 0.5 * sin(hue * 6.2831 + 2.094);
    float w3 = 0.5 + 0.5 * sin(hue * 6.2831 + 4.188);
    half3 col = half3(c1) * half(w1) + half3(c2) * half(w2) + half3(c3) * half(w3);
    float a = glow * (0.20 + 0.42 * amp + 0.13 * energy);
    colSum += col * half(a);
    aSum += a;
}

[[ stitchable ]] half4 bleedEdge(float2 position, half4 color, float2 size,
                                 float time, float3 c1, float3 c2, float3 c3,
                                 float energy, float reveal,
                                 float eT, float eB, float eL, float eR,
                                 device const float *spectrum, int spectrumCount) {
    float2 uv = position / size;                 // 0..1
    float minDim = min(size.x, size.y);
    float breath = 0.5 + 0.5 * sin(time * 1.4);

    // ★ 各辺を独立に計算して加算する。角では隣り合う辺のグローが滑らかに重なって
    //   丸く溶けるので、min による最近接切替が生む「斜めの継ぎ目」が出ない。
    //   各辺の posAlong（辺に沿った位置）でスペクトルをサンプル＝波形がその辺を走る。
    half3 colSum = half3(0.0);
    float aSum = 0.0;
    if (eT > 0.5) addBleedEdge(uv.y * size.y / minDim,         uv.x,       time, c1, c2, c3, energy, breath, spectrum, spectrumCount, colSum, aSum);
    if (eB > 0.5) addBleedEdge((1.0 - uv.y) * size.y / minDim, 1.0 - uv.x, time, c1, c2, c3, energy, breath, spectrum, spectrumCount, colSum, aSum);
    if (eL > 0.5) addBleedEdge(uv.x * size.x / minDim,         1.0 - uv.y, time, c1, c2, c3, energy, breath, spectrum, spectrumCount, colSum, aSum);
    if (eR > 0.5) addBleedEdge((1.0 - uv.x) * size.x / minDim, uv.y,       time, c1, c2, c3, energy, breath, spectrum, spectrumCount, colSum, aSum);

    // 全体フェード（再生で 0→1、停止で 1→0）。
    float rev = clamp(reveal, 0.0, 1.0);
    aSum = clamp(aSum * rev, 0.0, 0.50);
    colSum = min(colSum * half(rev), half3(0.95));   // premultiplied
    return half4(colSum, half(aSum));
}
