// Tide's three shaders: the ribbon behind the composer, the light in a drop, and the ink over
// private values.
#include <metal_stdlib>
using namespace metal;

static float tideHash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float tideNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(tideHash(i), tideHash(i + float2(1.0, 0.0)), f.x),
        mix(tideHash(i + float2(0.0, 1.0)), tideHash(i + float2(1.0, 1.0)), f.x), f.y);
}

static float tideCloud(float2 p) {
    float sum = 0.0;
    float share = 0.5;
    for (int i = 0; i < 4; i++) {
        sum += share * tideNoise(p);
        p = p * 2.03 + 17.0;
        share *= 0.5;
    }
    return sum;
}

/// Five sheets of light in the robot's colours `from` and `to`, `rise` high, `flow` along, lifted
/// by the voice's `level`, and without colour as `grey` goes to 1. They stand on the composer, whose
/// upper edge is `surface` above the bottom. What is above that is behind text, and stays faint.
[[ stitchable ]] half4 tideRibbon(
    float2 position, half4 color, float4 bounds, half4 from, half4 to,
    float rise, float flow, float level, float grey, float dark, float surface
) {
    float2 p = position - bounds.xy;
    float2 size = bounds.zw;
    float x = p.x / size.x;
    float base = size.y - surface;
    float3 light = float3(0.0);
    float cover = 0.0;
    for (int i = 0; i < 5; i++) {
        float f = float(i);
        float t = flow + f * 1.9;
        float swell = 0.5 + 0.5 * sin(x * (2.0 + f * 0.37) + t * 0.55 + f * 0.8);
        float middle = (x - 0.5 + 0.12 * sin(t * 1.3)) * 2.6;
        float voice = level * exp(-middle * middle) * (24.0 + f * 14.0);
        float y = base - rise * (12.0 + f * 15.0) * swell - sin(x * 3.7 + t * 0.9 + f * 2.1) * (7.0 + rise * 13.0) - voice;
        float d = y - p.y;
        // It twists as a ribbon does: seen flat it is wide and faint, seen from the side a bright line.
        float twist = 0.5 + 0.5 * sin(x * 2.9 - t * 0.6 + f * 1.4);
        float wide = mix(12.0, 120.0, twist) * (0.45 + rise * 0.8);
        float sheet = d > 0.0 ? exp(-d / wide * 1.9) : exp(d / mix(2.0, 16.0, twist));
        float edge = exp(-abs(d) / 1.3) * (1.0 - twist) * 0.8;
        float3 c = mix(float3(from.rgb), float3(to.rgb), clamp(x * 0.85 + f * 0.13 - 0.12 + twist * 0.22, 0.0, 1.0));
        c = mix(c, float3(1.0), edge * 0.35 + (1.0 - dark) * 0.12);
        float a = clamp(sheet * mix(0.34, 0.2, twist) + edge, 0.0, 1.0) * mix(0.85, 1.0, dark);
        light = light * (1.0 - a) + c * a;
        cover = cover + a * (1.0 - cover);
    }
    float above = base - p.y;
    float fade = mix(0.65, 0.18, smoothstep(-14.0, 0.0, above)) * (1.0 - smoothstep(50.0, 170.0, above));
    light = mix(light, float3(dot(light, float3(0.3, 0.6, 0.1))), grey);
    // A little grain, or the faint parts show as bands.
    light += (tideHash(p) - 0.5) * 0.02 * cover;
    float shown = fade * mix(1.0, 0.45, grey);
    return half4(float4(light, cover) * shown);
}

/// Light that drifts in a drop while its room works; `energy` is how strong and quick.
[[ stitchable ]] half4 tideDrop(
    float2 position, half4 color, float4 bounds, half4 from, half4 to, float time, float energy
) {
    float2 p = position - bounds.xy;
    float2 q = p / 24.0;
    float t = time * (0.3 + energy);
    float n = tideCloud(q + float2(t * 0.5, -t * 0.3) + tideCloud(q * 1.6 - t * 0.4));
    float s = 0.5 + 0.5 * sin(q.x * 2.1 + n * 5.0 + t);
    float3 c = mix(float3(from.rgb), float3(to.rgb), s) * (0.55 + n);
    float a = float(color.a) * mix(0.35, 0.95, energy);
    return half4(float4(c * a, a));
}

/// Ink over the box `box` (x, y, width, height), drifting with `time`, that opens from `touch` as
/// `seen` goes from 0 to 1.
[[ stitchable ]] half4 tideInk(float2 position, float4 box, float2 touch, float seen, float time, half4 ink) {
    float2 p = position - box.xy;
    float2 q = p * 0.075;
    float t = time * 0.22;
    float2 bend = float2(tideCloud(q + t), tideCloud(q * 1.2 - t + 7.0));
    float n = tideCloud(q * 1.5 + bend * 2.2 + float2(t, -t * 0.6));
    float reach = length(position - touch) / (box.z + 30.0);
    float open = smoothstep(0.0, 0.35, seen * 1.75 - reach + (n - 0.5) * 0.35 * seen);
    // Always whole when closed, also far from the last touch.
    open = seen <= 0.0 ? 0.0 : max(open, smoothstep(0.85, 1.0, seen));
    float3 c = mix(float3(ink.rgb), float3(0.5), smoothstep(0.42, 0.72, n) * 0.35);
    float a = 1.0 - open;
    return half4(float4(c * a, a));
}
