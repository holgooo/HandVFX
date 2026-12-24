#include <metal_stdlib>
using namespace metal;

struct FXVertex {
    float4 position [[position]];
    float2 uv;
};

struct EffectUniforms {
    float4 time;
    float4 color;
    float4 color2;
    float4 focus;
    float4 focus2;
    float4 vector;
    float4 face;
    float4 post;
    float4 extras;
};

vertex FXVertex fx_vertex(uint vertexID [[vertex_id]]) {
    float2 position = float2(vertexID == 1 ? 3.0 : -1.0, vertexID == 2 ? 3.0 : -1.0);
    FXVertex out;
    out.position = float4(position, 0.0, 1.0);
    out.uv = float2(position.x * 0.5 + 0.5, 0.5 - position.y * 0.5);
    return out;
}

static inline float2 neon_mask_uv(float2 uv, float x, float y) {
    return clamp(uv + float2(x, y), float2(0.001), float2(0.999));
}

fragment float4 fx_fragment(
    FXVertex in [[stage_in]],
    constant EffectUniforms& u [[buffer(0)]],
    texture2d<float> camera [[texture(0)]],
    texture2d<float> mask [[texture(1)]],
    sampler texSampler [[sampler(0)]]
) {
    float2 uv = clamp(in.uv, float2(0.001), float2(0.999));
    float2 texel = float2(1.0 / max(float(mask.get_width()), 1.0), 1.0 / max(float(mask.get_height()), 1.0));
    float3 source = camera.sample(texSampler, uv).rgb;
    float intensity = max(u.time.w, 0.0);
    float3 neon = u.color.rgb;
    float3 deep = float3(0.014, 0.020, 0.060);
    float3 background = mix(source * float3(0.16, 0.20, 0.34), deep, 0.48);

    float centerMask = mask.sample(texSampler, uv).r;
    float left = mask.sample(texSampler, neon_mask_uv(uv, -texel.x * 1.7, 0)).r;
    float right = mask.sample(texSampler, neon_mask_uv(uv, texel.x * 1.7, 0)).r;
    float up = mask.sample(texSampler, neon_mask_uv(uv, 0, -texel.y * 1.7)).r;
    float down = mask.sample(texSampler, neon_mask_uv(uv, 0, texel.y * 1.7)).r;
    float gx = right - left;
    float gy = down - up;
    float gradient = sqrt(gx * gx + gy * gy);
    float edge = saturate(gradient * 3.4) * smoothstep(0.05, 0.25, centerMask + gradient);

    float halo = 0.0;
    for (int i = 0; i < 8; i++) {
        float angle = float(i) * 0.785398 + u.time.x * 0.18;
        float radius = (6.0 + float(i % 3) * 4.0);
        float2 offset = float2(cos(angle), sin(angle)) * texel * radius;
        halo += mask.sample(texSampler, neon_mask_uv(uv, offset.x, offset.y)).r;
    }
    halo /= 8.0;
    float inner = smoothstep(0.25, 0.95, centerMask);
    float sweep = 0.5 + 0.5 * sin((uv.y + uv.x * 0.35) * 20.0 - u.time.x * 2.0);

    float3 color = mix(background, source * 0.42 + deep, inner * 0.55);
    color += neon * edge * (0.55 + 1.45 * intensity);
    color += neon * halo * (0.10 + 0.38 * intensity) * (0.72 + 0.28 * sweep);
    color += float3(1.0, 0.96, 1.0) * edge * 0.34 * intensity;
    return float4(saturate(color), 1.0);
}
