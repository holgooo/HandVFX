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

static inline float2 sm_rotate(float2 p, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

static inline float sm_star(float2 p, float2 center, float radius) {
    float2 d = abs(p - center) / max(radius, 0.001);
    float cross = exp(-d.x * 16.0) * exp(-d.y * 2.2) + exp(-d.y * 16.0) * exp(-d.x * 2.2);
    float core = exp(-dot(d, d) * 11.0);
    return cross * 0.58 + core;
}

static inline float sm_link(float2 p, float2 a, float2 b, float thickness) {
    float2 ab = b - a;
    float h = saturate(dot(p - a, ab) / max(dot(ab, ab), 0.0001));
    float d = length(p - a - ab * h);
    return exp(-(d * d) / max(thickness * thickness, 0.000001));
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
    float3 source = camera.sample(texSampler, uv).rgb;
    float3 color = source;
    float strength = clamp(u.time.w, 0.0, 1.5);
    float weight = min(1.0, strength);
    if (u.extras.x < 0.5) {
        return float4(color, 1.0);
    }

    float2 faceCenter = u.face.xy;
    float faceSize = max(u.face.z, 0.06);
    float faceAngle = u.face.w;
    float2 relative = float2((uv.x - faceCenter.x) * aspect, uv.y - faceCenter.y) / faceSize;
    float2 q = sm_rotate(relative, -faceAngle);
    float3 starColor = u.color.rgb;
    float3 white = float3(1.0, 0.98, 1.0);

    // v1.1 look: a lighter, more restrained constellation tiara. Keep most of
    // the camera untouched; only a very soft cool halo supports readability.
    float halo = exp(-dot(q * float2(0.84, 1.08), q * float2(0.84, 1.08)) * 2.6);
    color = mix(color, color * 0.84 + starColor * 0.025, halo * 0.42 * weight);

    // Two fine orbital arcs replace the previous heavy full-ellipse outline.
    float2 arcPoint = float2(q.x / 0.72, (q.y + 0.24) / 0.48);
    float arcRadius = length(arcPoint);
    float arcMask = smoothstep(0.10, -0.34, q.y);
    float upperArc = exp(-pow((arcRadius - 1.0) * 22.0, 2.0)) * arcMask;
    float innerArc = exp(-pow((arcRadius - 0.90) * 24.0, 2.0)) * smoothstep(-0.06, -0.34, q.y);
    float arcPulse = 0.74 + 0.26 * sin(q.x * 15.0 - u.time.x * 1.9);
    color += mix(starColor, white, 0.20) * (upperArc * 0.36 + innerArc * 0.14) * arcPulse * weight;

    // A compact seven-point tiara, with fine constellation links between nodes.
    float stars = 0.0;
    stars += sm_star(q, float2(-0.38, -0.30), 0.044);
    stars += sm_star(q, float2(-0.20, -0.47), 0.038);
    stars += sm_star(q, float2(0.00, -0.55), 0.056);
    stars += sm_star(q, float2(0.20, -0.47), 0.038);
    stars += sm_star(q, float2(0.38, -0.30), 0.044);
    stars += sm_star(q, float2(-0.55, 0.06), 0.024);
    stars += sm_star(q, float2(0.55, 0.06), 0.024);
    float twinkle = 0.84 + 0.16 * sin(u.time.x * 2.7);
    color += mix(starColor, white, 0.50) * stars * twinkle * (0.28 + 0.42 * weight);

    float links = 0.0;
    links += sm_link(q, float2(-0.38, -0.30), float2(-0.20, -0.47), 0.014);
    links += sm_link(q, float2(-0.20, -0.47), float2(0.00, -0.55), 0.014);
    links += sm_link(q, float2(0.00, -0.55), float2(0.20, -0.47), 0.014);
    links += sm_link(q, float2(0.20, -0.47), float2(0.38, -0.30), 0.014);
    links += sm_link(q, float2(-0.38, -0.30), float2(-0.55, 0.06), 0.012);
    links += sm_link(q, float2(0.38, -0.30), float2(0.55, 0.06), 0.012);
    links += sm_link(q, float2(-0.55, 0.06), float2(-0.38, -0.30), 0.012);
    links += sm_link(q, float2(0.55, 0.06), float2(0.38, -0.30), 0.012);
    color += mix(starColor, white, 0.28) * links * (0.06 + 0.05 * weight) * (0.82 + 0.18 * arcPulse);

    // One quiet orbital line behind the tiara.
    float orbit = exp(-pow((length(q * float2(0.88, 0.96)) - 1.02) * 20.0, 2.0));
    orbit *= smoothstep(-0.15, 0.48, q.y);
    color += starColor * orbit * 0.04 * (0.55 + 0.45 * sin(u.time.x * 1.1));

    return float4(saturate(color), 1.0);
}
