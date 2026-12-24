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

static inline float hp_orb(float2 offset, float radius) {
    float r = length(offset) / max(radius, 0.001);
    return exp(-r * r * 3.0);
}

static inline float hp_core(float2 offset, float radius) {
    float r = length(offset) / max(radius, 0.001);
    return exp(-r * r * 22.0);
}

fragment float4 fx_fragment(
    FXVertex in [[stage_in]],
    constant EffectUniforms& u [[buffer(0)]],
    texture2d<float> camera [[texture(0)]],
    texture2d<float> mask [[texture(1)]],
    sampler texSampler [[sampler(0)]]
) {
    float2 uv = clamp(in.uv, float2(0.001), float2(0.999));
    float aspect = max(u.time.z, 0.001);
    float strength = max(u.time.w, 0.0);
    float3 source = camera.sample(texSampler, uv).rgb;
    float2 centered = uv - 0.5;
    float vignette = 1.0 - 0.42 * dot(centered, centered);
    float3 tinted = source * float3(0.43, 0.36, 0.58) * vignette;
    float3 purple = u.color.rgb;
    float3 whiteHot = float3(1.0, 0.94, 1.0);

    float chargeIntensity = u.focus.w;
    float2 chargeOffset = float2((uv.x - u.focus.x) * aspect, uv.y - u.focus.y);
    float chargeRadius = u.focus.z;
    float chargeOrb = hp_orb(chargeOffset, chargeRadius);
    float chargeCore = hp_core(chargeOffset, chargeRadius * 0.42);
    float chargeR = length(chargeOffset) / max(chargeRadius, 0.001);
    float ripples = 0.5 + 0.5 * sin(chargeR * 34.0 - u.time.x * 8.0);
    float orbit = exp(-pow((chargeR - 1.06) * 7.0, 2.0)) * ripples;
    float3 color = tinted;
    color += purple * chargeOrb * chargeIntensity * (0.55 + 0.35 * strength);
    color += mix(purple, whiteHot, 0.80) * chargeCore * chargeIntensity * 1.6;
    color += purple * orbit * chargeIntensity * 0.35;

    float firing = u.vector.w;
    float2 shotOffset = float2((uv.x - u.focus2.x) * aspect, uv.y - u.focus2.y);
    float shotRadius = u.focus2.z;
    float shotIntensity = max(u.focus2.w, 0.0);
    if (firing > 0.001 || shotIntensity > 0.001) {
        float ball = hp_orb(shotOffset, shotRadius);
        float core = hp_core(shotOffset, shotRadius * 0.38);
        color += purple * ball * shotIntensity * 1.25 * (0.75 + 0.35 * strength);
        color += mix(purple, whiteHot, 0.88) * core * shotIntensity * 2.2;

        float2 direction = float2(u.vector.x * aspect, u.vector.y);
        float dirLength = length(direction);
        if (dirLength > 0.001) {
            direction /= dirLength;
            float2 perpendicular = float2(-direction.y, direction.x);
            float along = dot(shotOffset, -direction);
            float across = abs(dot(shotOffset, perpendicular));
            float trailLength = max(0.14, 0.42 * u.vector.z);
            float trail = exp(-across * across / max(0.0015, shotRadius * shotRadius * 0.18));
            trail *= saturate(1.0 - along / trailLength) * step(0.0, along);
            color += mix(purple, whiteHot, 0.35) * trail * shotIntensity * 0.65;
        }

        float shockRadius = 0.10 + 0.38 * saturate(u.vector.z);
        float shock = exp(-pow((length(shotOffset) - shockRadius) * 24.0, 2.0));
        color += purple * shock * shotIntensity * 0.30 * (1.0 - 0.4 * u.vector.z);
    }

    // The mask is part of the common built-in shader ABI. This effect does not
    // need it, but keeping the binding makes every package template identical.
    float maskSample = mask.sample(texSampler, uv).r;
    color += purple * maskSample * 0.0;
    color = saturate(color);
    return float4(color, 1.0);
}
