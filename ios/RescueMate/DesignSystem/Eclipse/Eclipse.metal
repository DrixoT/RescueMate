#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

namespace {

constant float3 RM_PINK   = float3(1.0, 0.0, 92.0 / 255.0);
constant float3 RM_EMBER  = float3(1.0, 158.0 / 255.0, 199.0 / 255.0);
constant float3 RM_WHITE  = float3(1.0, 0.94, 0.97);
constant float3 RM_VIOLET = float3(82.0 / 255.0, 5.0 / 255.0, 107.0 / 255.0);
constant float3 RM_STAR   = float3(0.92, 0.90, 1.0);

inline float rmHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

inline float2 rmHash2(float2 p) {
    float n = rmHash(p);
    return float2(n, rmHash(p + n + 17.17));
}

inline float rmNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = rmHash(i);
    float b = rmHash(i + float2(1.0, 0.0));
    float c = rmHash(i + float2(0.0, 1.0));
    float d = rmHash(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// 4-octave FBM for primary corona plasma structure.
inline float rmFbm4(float2 p) {
    float v = 0.0;
    float a = 0.5;
    const float2x2 rot = float2x2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 4; ++i) {
        v += a * rmNoise(p);
        p = rot * p * 2.03 + 11.7;
        a *= 0.5;
    }
    return v;
}

// 3-octave FBM for faint nebula, fine halo shimmer, and interior plasma warp.
inline float rmFbm3(float2 p) {
    float v = 0.0;
    float a = 0.5;
    const float2x2 rot = float2x2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 3; ++i) {
        v += a * rmNoise(p);
        p = rot * p * 2.03 + 11.7;
        a *= 0.5;
    }
    return v;
}

inline float rmStarLayer(
    float2 pos,
    float cell,
    float density,
    float size,
    float time,
    float twinkleAmount
) {
    float2 uv = pos / cell;
    float2 id = floor(uv);
    float2 f = fract(uv) - 0.5;
    float h = rmHash(id);
    if (h > density) {
        return 0.0;
    }
    float2 o = (rmHash2(id) - 0.5) * 0.7;
    float d = length(f - o) * cell;
    float liveTwinkle = 0.55 + 0.45 * sin(time * (0.6 + h * 2.4) + h * 40.0);
    float tw = mix(0.78, liveTwinkle, twinkleAmount);
    return smoothstep(size, 0.0, d) * tw * (0.35 + (h / density) * 0.65);
}

} // namespace

[[ stitchable ]] half4 eclipseShader(
    float2 position,
    half4 currentColor,
    float2 size,
    float time,
    float2 center,
    float2 radius,
    float energy,
    float fill,
    float audio,
    float corona,
    float pulseAge,
    float emberMix,
    float showNebula,
    float twinkleAmount
) {
    (void)currentColor;
    (void)size;

    // --- Eclipse geometry (approximate signed distance to an ellipse, in logical pt) ---
    float2 safeRadius = max(radius, float2(1.0));
    float2 p = position - center;
    float2 q = p / safeRadius;
    float lq = max(length(q), 1e-4);
    float2 grad = (q / lq) / safeRadius;
    float d = (lq - 1.0) / max(length(grad), 1e-6);
    float2 dir = q / lq;
    float rad = min(safeRadius.x, safeRadius.y);
    float inside = smoothstep(1.5, -1.5, d);
    float outsideMask = 1.0 - inside;

    // --- Deep space (pure OLED black #000000 with stars and optional nebula) ---
    float3 col = float3(0.0);

    if (outsideMask > 0.001) {
        float stars = rmStarLayer(position, 90.0, 0.10, 1.4, time, twinkleAmount)
                    + rmStarLayer(position + 31.0, 140.0, 0.16, 1.9, time, twinkleAmount)
                    + rmStarLayer(position + 77.0, 220.0, 0.22, 2.4, time, twinkleAmount);
        // No stars in the text gutters: a star beside the first letter of a line reads as a stray dot.
        float gutter = min(position.x, size.x - position.x);
        // Stars live in the upper sky. Lower down they sit between cards and lines of text, where a lone
        // star reads as a stray pixel.
        float sky = smoothstep(0.58, 0.44, position.y / size.y);
        // And none while alerting: that sky is hot and the screen under it is all text.
        col += RM_STAR * stars * smoothstep(26.0, 40.0, gutter) * sky * (1.0 - emberMix);

        if (showNebula > 0.5) {
            float2 nebP = position * 0.0016 + float2(time * 0.012, time * 0.005);
            float neb = rmFbm3(nebP + rmFbm3(nebP * 1.7 + time * 0.02));
            float nebPow = neb * neb * neb * sqrt(max(neb, 0.0));
            col += mix(RM_VIOLET, RM_PINK, neb) * nebPow * 0.22;
        }
    }

    // Occlude deep space behind the dark disc.
    col *= outsideMask;

    // --- Corona ---
    float t = time * (0.07 + 0.14 * energy + 0.25 * audio);
    float outside = max(d, 0.0);
    float scaleW = mix(22.0, 72.0, clamp(rad / 420.0, 0.0, 1.0));
    float energyFactor = 1.0 + energy * 0.45 + audio * 1.4;
    // Extend reach well past the secondary halo decay and taper smoothly to zero before culling.
    float maxCoronaReach = scaleW * energyFactor * 12.0;

    float3 coronaCol = float3(0.0);
    if (corona > 0.001 && outside < maxCoronaReach && d > -110.0) {
        float2 s = q * 1.7 - dir * t * 1.6;
        float n = rmFbm4(s * 1.9 + float2(3.1, 1.7));
        float w = scaleW * (0.5 + n * 1.15) * energyFactor;

        float n2Blend = smoothstep(w * 6.5, w * 4.0, outside);
        float n2 = (outsideMask > 0.001 && n2Blend > 0.001)
            ? mix(0.5, rmFbm3(s * 4.3 - float2(t * 0.5, 0.0)), n2Blend)
            : 0.5;

        // Gentle orbital directional lean so the corona carries physical depth.
        float leanAngle = time * 0.14 * twinkleAmount - 0.85;
        float2 leanDir = float2(cos(leanAngle), sin(leanAngle));
        float lean = 0.5 + 0.5 * dot(dir, leanDir);
        float bright = (0.86 + 0.28 * lean) * (1.0 + energy * 0.45 + audio * 0.85);

        float outerFade = smoothstep(maxCoronaReach, maxCoronaReach * 0.42, outside);
        float innerFade = smoothstep(-110.0, -70.0, d);

        float halo = exp(-outside / w) * (0.45 + 0.65 * n2) * outsideMask * outerFade;
        float halo2 = exp(-outside / (w * 2.4)) * 0.15 * outsideMask * outerFade;
        float rim = exp(-abs(d) / 1.7);
        float rimGlow = exp(-abs(d) / 9.0) * (0.8 + emberMix * 0.35);
        float inset = exp(min(d, 0.0) / 22.0) * inside * 0.45 * innerFade;

        float3 glowTint = mix(RM_PINK, RM_EMBER, emberMix * 0.48);
        // White-hot stays warm: the rim goes toward ember-white, never neutral white, so it cannot
        // read grey or green under a scrim.
        float3 rimTint = mix(RM_EMBER, mix(RM_EMBER, RM_WHITE, 0.45), emberMix);

        coronaCol = RM_PINK * (halo + halo2 + inset)
                  + glowTint * rimGlow
                  + rimTint * rim * (1.1 + emberMix * 0.95);
        coronaCol *= bright * corona;
    }

    // --- Shockwave pulse travelling outward from the rim ---
    if (pulseAge >= 0.0 && pulseAge < 1.35 && outsideMask > 0.001) {
        float pr = pulseAge * 520.0;
        float width = 18.0 + pulseAge * 40.0;
        float delta = (d - pr) / width;
        float pulseRing = exp(-(delta * delta)) * max(0.0, 1.0 - pulseAge / 1.3);
        coronaCol += mix(RM_PINK, RM_EMBER, 0.28) * pulseRing * 0.9 * outsideMask;
    }

    // --- Interior plasma (controlled by fill) ---
    if (inside > 0.001 && fill > 0.001) {
        float fillN = rmFbm3(q * 2.6 + float2(t * 2.0, -t * 1.3) + rmFbm3(q * 3.4 - t));
        float3 plasma = mix(RM_PINK * 0.55, RM_EMBER, fillN * fillN) * (0.35 + fillN * 0.9);
        plasma *= 0.75 + audio * 0.9;
        col += plasma * inside * fill;
    }

    col += coronaCol;

    // A bounded shoulder: every channel stays in 0...1, so the white-hot rim rolls off to white
    // instead of clipping one channel at a time into an off-palette fringe.
    col = 1.0 - exp(-col * 1.15);

    return half4(half3(col), 1.0h);
}
