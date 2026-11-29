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

// A soft bump for the heartbeat waveform.
inline float rmBump(float x, float s) {
    return exp(-(x * x) / (s * s));
}

// One heartbeat (P, Q, R, S, T) as a vertical offset in pt, upward negative. `u` is the distance from the
// R spike along the line; the beat travels outward, so the earliest wave (P) leads at positive `u`.
inline float rmBeat(float u) {
    return -14.0 * (0.12 * rmBump(u - 28.0, 6.0)
                  - 0.18 * rmBump(u - 7.0, 2.5)
                  + 1.00 * rmBump(u, 2.4)
                  - 0.30 * rmBump(u + 6.0, 2.8)
                  + 0.22 * rmBump(u + 30.0, 9.0));
}

} // namespace

// Uniforms are packed into vectors to keep the argument count small.
//   shape    = energy, fill, audio, corona
//   fx       = pulseAge (-1 none), emberMix, showNebula, twinkle
//   tint     = rgb of the state hue, how far the corona takes that hue
//   ticks    = lit fraction (0...1), idle alpha, idle tick tint mix, lit heat (pink -> ember)
//   ring     = pulse phase (-1 none), pulse strength, beat phase (-1 none), heartbeat line strength
//   parallax = starfield offset in pt
[[ stitchable ]] half4 eclipseShader(
    float2 position,
    half4 currentColor,
    float2 size,
    float time,
    float2 center,
    float2 radius,
    float4 shape,
    float4 fx,
    float4 tint,
    float4 ticks,
    float4 ring,
    float2 parallax
) {
    (void)currentColor;

    float energy = shape.x;
    float fill = shape.y;
    float audio = shape.z;
    float corona = shape.w;
    float pulseAge = fx.x;
    float emberMix = fx.y;
    float showNebula = fx.z;
    float twinkleAmount = fx.w;

    // The state hue: pink unless the state says otherwise (amber needs attention).
    float3 basePink = mix(RM_PINK, tint.rgb, tint.w);
    float3 baseEmber = mix(RM_EMBER, mix(tint.rgb, float3(1.0), 0.55), tint.w);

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
        // Nearer layers drift further with the tilt of the phone.
        float stars = rmStarLayer(position + parallax * 0.45, 90.0, 0.10, 1.4, time, twinkleAmount)
                    + rmStarLayer(position + 31.0 + parallax * 0.7, 140.0, 0.16, 1.9, time, twinkleAmount)
                    + rmStarLayer(position + 77.0 + parallax, 220.0, 0.22, 2.4, time, twinkleAmount);
        // No stars in the text gutters: a star beside the first letter of a line reads as a stray dot.
        float gutter = min(position.x, size.x - position.x);
        // Stars live in the upper sky. Lower down they sit between cards and lines of text, where a lone
        // star reads as a stray pixel.
        float sky = smoothstep(0.58, 0.44, position.y / size.y);
        // And none while alerting: that sky is hot and the screen under it is all text.
        col += RM_STAR * stars * smoothstep(26.0, 40.0, gutter) * sky * (1.0 - emberMix);

        if (showNebula > 0.5) {
            float2 nebP = (position + parallax * 0.25) * 0.0016 + float2(time * 0.012, time * 0.005);
            float neb = rmFbm3(nebP + rmFbm3(nebP * 1.7 + time * 0.02));
            float nebPow = neb * neb * neb * sqrt(max(neb, 0.0));
            col += mix(RM_VIOLET, basePink, neb) * nebPow * 0.22;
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

        // Gentle orbital directional lean so the corona carries physical depth; the tilt of the phone
        // nudges it toward the light.
        float leanAngle = time * 0.14 * twinkleAmount - 0.85 + parallax.x * 0.03;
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

        float3 glowTint = mix(basePink, baseEmber, emberMix * 0.48);
        // White-hot stays warm: the rim goes toward ember-white, never neutral white, so it cannot
        // read grey or green under a scrim.
        float3 rimTint = mix(baseEmber, mix(baseEmber, RM_WHITE, 0.45), emberMix);

        coronaCol = basePink * (halo + halo2 + inset)
                  + glowTint * rimGlow
                  + rimTint * rim * (1.1 + emberMix * 0.95);
        coronaCol *= bright * corona;
    }

    // --- Shockwave pulse travelling outward from the rim (countdown seconds) ---
    if (pulseAge >= 0.0 && pulseAge < 1.35 && outsideMask > 0.001) {
        float pr = pulseAge * 520.0;
        float width = 18.0 + pulseAge * 40.0;
        float delta = (d - pr) / width;
        float pulseRing = exp(-(delta * delta)) * max(0.0, 1.0 - pulseAge / 1.3);
        coronaCol += mix(basePink, baseEmber, 0.28) * pulseRing * 0.9 * outsideMask;
    }

    // --- Pulse ring: a hairline that leaves the rim once per heartbeat (or breath) and fades ---
    float3 stateLine = mix(mix(basePink, baseEmber, 0.35), tint.rgb, ticks.z);
    if (ring.x >= 0.0 && ring.y > 0.001 && outsideMask > 0.001) {
        float ph = ring.x;
        float rr = 3.0 + ph * rad * 0.32;
        float rw = 0.9 + ph * 1.8;
        float k = (d - rr) / rw;
        float ringA = exp(-k * k) * pow(1.0 - ph, 1.6) * ring.y;
        coronaCol += stateLine * ringA * 0.85 * outsideMask;
    }

    // --- Heartbeat line: only while a sensor delivers readings. One beat travels outward per beat ---
    if (ring.w > 0.001 && ring.z >= 0.0) {
        float py = position.y - center.y;
        float ax = abs(position.x - center.x) - rad;
        if (abs(py) < 26.0 && ax > 2.0) {
            float reach = size.x * 0.5 - rad + 40.0;
            float u = ax - ring.z * reach;
            float y = rmBeat(u);
            float dy = rmBeat(u + 0.5) - rmBeat(u - 0.5);
            float dist = abs(py - y) / sqrt(1.0 + dy * dy);
            float core = exp(-(dist * dist) / 0.8);
            float edge = min(position.x, size.x - position.x);
            float fade = smoothstep(2.0, 22.0, ax) * smoothstep(0.0, 36.0, edge);
            float bright = (0.32 + 0.68 * rmBump(u, 22.0)) * (1.0 - 0.45 * ring.z);
            coronaCol += mix(basePink, baseEmber, 0.25) * core * fade * bright * ring.w * outsideMask;
        }
    }

    // --- Interior plasma (controlled by fill) ---
    if (inside > 0.001 && fill > 0.001) {
        float fillN = rmFbm3(q * 2.6 + float2(t * 2.0, -t * 1.3) + rmFbm3(q * 3.4 - t));
        float3 plasma = mix(basePink * 0.55, baseEmber, fillN * fillN) * (0.35 + fillN * 0.9);
        plasma *= 0.75 + audio * 0.9;
        col += plasma * inside * fill;
    }

    col += coronaCol;

    // --- Rim ticks: 60 fine marks just inside the rim, a watch bezel. Lit ones are the charge or the
    // time left; the leading lit marks run ember ---
    if (ticks.y > 0.001 || ticks.x > 0.001) {
        float radial = -d;
        if (radial > 4.0 && radial < 20.0) {
            float f = fract(atan2(q.x, -q.y) / 6.2831853);
            float idx = floor(f * 60.0 + 0.5);
            float df = f - idx / 60.0;
            float across = df * 6.2831853 * rad;
            idx = fmod(idx, 60.0);
            float litTicks = ticks.x * 60.0;
            bool isLit = idx + 0.5 <= litTicks;
            float len = isLit ? 11.0 : 6.0;
            float inner = 6.0;
            float rMask = smoothstep(inner - 0.8, inner, radial) * smoothstep(inner + len + 0.8, inner + len, radial);
            float aMask = smoothstep(0.95, 0.35, abs(across));
            float3 idleCol = mix(float3(1.0), tint.rgb, ticks.z);
            float3 litCol = mix(mix(basePink, RM_EMBER, 0.15), RM_EMBER, ticks.w);
            bool leading = isLit && (litTicks - idx) < 3.0;
            float3 c = isLit ? (leading ? mix(RM_EMBER, RM_WHITE, 0.35) : litCol) : idleCol;
            float a = isLit ? 0.96 : ticks.y;
            col += c * rMask * aMask * a;
        }
    }

    // A bounded shoulder: every channel stays in 0...1, so the white-hot rim rolls off to white
    // instead of clipping one channel at a time into an off-palette fringe.
    col = 1.0 - exp(-col * 1.15);

    return half4(half3(col), 1.0h);
}
