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

static inline float sm_dot(float2 p, float2 center, float radius) {
    float2 d = (p - center) / max(radius, 0.001);
    return exp(-dot(d, d) * 3.4);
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
    float3 color = source * float3(0.78, 0.82, 0.95);
    float strength = max(u.time.w, 0.0);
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

    // Soft halo behind the face keeps the constellation readable on bright footage.
    float halo = exp(-dot(q * float2(0.9, 1.05), q * float2(0.9, 1.05)) * 2.0);
    color = mix(color, color * 0.66 + starColor * 0.075, halo * 0.80);

    // Tiara orbit: an ellipse arched across the forehead.
    float2 ellipsePoint = float2(q.x / 0.66, (q.y + 0.19) / 0.43);
    float ellipseRadius = length(ellipsePoint);
    float arch = exp(-pow((ellipseRadius - 1.0) * 11.5, 2.0));
    arch *= smoothstep(0.16, -0.08, q.y);
    float arcPulse = 0.72 + 0.28 * sin(q.x * 18.0 - u.time.x * 2.8);
    color += starColor * arch * arcPulse * (0.24 + 0.34 * strength);

    // Five main constellation stars + two lower eye-corner glints.
    float twinkle = 0.8 + 0.2 * sin(u.time.x * 3.1);
    float stars = 0.0;
    stars += sm_star(q, float2(-0.46, -0.30), 0.070);
    stars += sm_star(q, float2(-0.23, -0.55), 0.060);
    stars += sm_star(q, float2(0.00, -0.63), 0.085);
    stars += sm_star(q, float2(0.23, -0.55), 0.060);
    stars += sm_star(q, float2(0.46, -0.30), 0.070);
    stars += sm_star(q, float2(-0.53, 0.08), 0.038);
    stars += sm_star(q, float2(0.53, 0.08), 0.038);
    color += mix(starColor, white, 0.56) * stars * twinkle * (0.34 + 0.58 * strength);

    // A dotted silver bridge under the eyes, like a delicate mask rim.
    float dots = 0.0;
    for (int i = -2; i <= 2; i++) {
        float x = float(i) * 0.13;
        float y = 0.18 + 0.045 * cos(float(i) * 1.4);
        dots += sm_dot(q, float2(x, y), 0.020);
    }
    float blink = 0.55 + 0.45 * sin(u.time.x * 1.7);
    color += starColor * dots * blink * (0.20 + 0.34 * strength);

    // A faint orbital line behind the stars.
    float orbit = exp(-pow((length(q * float2(0.82, 1.0)) - 1.06) * 16.0, 2.0));
    orbit *= smoothstep(-0.1, 0.55, q.y);
    color += starColor * orbit * 0.10 * (0.5 + 0.5 * sin(u.time.x * 1.1));

    return float4(saturate(color), 1.0);
}
