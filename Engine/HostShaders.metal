#include <metal_stdlib>
using namespace metal;

struct FXVertex {
    float4 position [[position]];
    float2 uv;
};

// Layout must match `EffectUniforms` in Renderer.swift.
struct EffectUniforms {
    float4 time;      // x: time, y: dt, z: aspect, w: strength
    float4 color;     // rgba
    float4 color2;    // rgba
    float4 focus;     // xy: point, z: radius, w: intensity
    float4 focus2;    // xy: point, z: radius, w: intensity
    float4 vector;    // xy: direction, z: progress, w: active
    float4 face;      // xy: center, z: size, w: angle
    float4 post;      // bloom, chromatic, distortion, jitter
    float4 extras;    // free values
};

struct PreviewUniforms {
    float4 scaleOffset; // xy: uv scale, zw: uv offset
};

struct ParticleInstance {
    float2 position;
    float size;
    float alpha;
    float4 color;
    float4 textureAndPadding; // x: particle texture slot, -1 for procedural dot
};

struct ParticleVertexOut {
    float4 position [[position]];
    float2 local;
    float4 color;
    float textureIndex;
};

static inline float2 hf_fullscreen_position(uint vertexID) {
    return float2(vertexID == 1 ? 3.0 : -1.0, vertexID == 2 ? 3.0 : -1.0);
}

static inline float2 hf_uv_from_position(float2 position) {
    return float2(position.x * 0.5 + 0.5, 0.5 - position.y * 0.5);
}

vertex FXVertex host_vertex(uint vertexID [[vertex_id]]) {
    float2 position = hf_fullscreen_position(vertexID);
    FXVertex out;
    out.position = float4(position, 0.0, 1.0);
    out.uv = hf_uv_from_position(position);
    return out;
}

fragment float4 host_camera_fragment(
    FXVertex in [[stage_in]],
    constant EffectUniforms& u [[buffer(0)]],
    texture2d<float> camera [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    return camera.sample(texSampler, in.uv);
}

vertex FXVertex preview_vertex(
    uint vertexID [[vertex_id]],
    constant PreviewUniforms& p [[buffer(0)]]
) {
    float2 position = hf_fullscreen_position(vertexID);
    float2 uv = hf_uv_from_position(position);
    FXVertex out;
    out.position = float4(position, 0.0, 1.0);
    out.uv = (uv - 0.5) * p.scaleOffset.xy + 0.5 + p.scaleOffset.zw;
    return out;
}

fragment float4 preview_fragment(
    FXVertex in [[stage_in]],
    texture2d<float> source [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    return float4(source.sample(texSampler, in.uv).rgb, 1.0);
}

fragment float4 post_fragment(
    FXVertex in [[stage_in]],
    constant EffectUniforms& u [[buffer(0)]],
    texture2d<float> source [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    float2 uv = in.uv;
    float2 centered = uv - 0.5;
    float time = u.time.x;
    float distortion = u.post.z;
    float jitter = u.post.w;
    float chromatic = u.post.y;
    float bloom = u.post.x;

    if (distortion > 0.0001) {
        float radius = length(centered) + 0.0001;
        float wave = sin(radius * 34.0 - time * 5.5);
        uv += (centered / radius) * wave * 0.018 * distortion;
    }
    if (jitter > 0.0001) {
        uv += float2(sin(time * 53.0), cos(time * 47.0)) * 0.004 * jitter;
    }
    uv = clamp(uv, float2(0.001), float2(0.999));
    float2 safeCentered = uv - 0.5;

    float3 base;
    if (chromatic > 0.0001) {
        float2 offset = safeCentered * chromatic * 0.012;
        base.r = source.sample(texSampler, clamp(uv + offset, float2(0.001), float2(0.999))).r;
        base.g = source.sample(texSampler, uv).g;
        base.b = source.sample(texSampler, clamp(uv - offset, float2(0.001), float2(0.999))).b;
    } else {
        base = source.sample(texSampler, uv).rgb;
    }

    float3 glow = float3(0.0);
    if (bloom > 0.0001) {
        for (int i = 0; i < 12; i++) {
            float angle = float(i) * 2.39996323;
            float radius = (0.008 + 0.010 * float(i % 4)) * bloom;
            float2 offset = float2(cos(angle), sin(angle)) * radius;
            float3 sampleColor = source.sample(
                texSampler, clamp(uv + offset, float2(0.001), float2(0.999))
            ).rgb;
            glow += max(sampleColor - float3(0.58), float3(0.0)) * (1.0 - float(i) / 16.0);
        }
        glow = glow / 12.0 * bloom * 3.2;
    }

    float3 color = base + glow;
    return float4(saturate(color), 1.0);
}

vertex ParticleVertexOut particle_vertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant ParticleInstance* particles [[buffer(0)]],
    constant float4& viewport [[buffer(1)]]
) {
    ParticleInstance particle = particles[instanceID];
    const float2 corners[6] = {
        float2(-1.0, -1.0), float2(1.0, -1.0), float2(1.0, 1.0),
        float2(-1.0, -1.0), float2(1.0, 1.0), float2(-1.0, 1.0)
    };
    float2 corner = corners[vertexID % 6];
    float aspect = max(viewport.x, 0.001);
    float2 ndc = float2(particle.position.x * 2.0 - 1.0, 1.0 - 2.0 * particle.position.y);
    ndc.x += corner.x * particle.size * 2.0 / aspect;
    ndc.y += corner.y * particle.size * 2.0;
    ParticleVertexOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.local = corner;
    out.color = particle.color;
    out.color.a *= particle.alpha;
    out.textureIndex = particle.textureAndPadding.x;
    return out;
}

fragment float4 particle_fragment(
    ParticleVertexOut in [[stage_in]],
    texture2d<float> particleTex0 [[texture(0)]],
    texture2d<float> particleTex1 [[texture(1)]],
    texture2d<float> particleTex2 [[texture(2)]],
    texture2d<float> particleTex3 [[texture(3)]],
    sampler texSampler [[sampler(0)]]
) {
    float radius = length(in.local);
    if (in.textureIndex > -0.5) {
        // Metal texture origin is top-left; local.y is positive toward the top
        // of the particle quad.
        float2 uv = float2(in.local.x * 0.5 + 0.5, 0.5 - in.local.y * 0.5);
        float4 tex = particleTex0.sample(texSampler, uv);
        if (in.textureIndex > 0.5) { tex = particleTex1.sample(texSampler, uv); }
        if (in.textureIndex > 1.5) { tex = particleTex2.sample(texSampler, uv); }
        if (in.textureIndex > 2.5) { tex = particleTex3.sample(texSampler, uv); }
        float edge = smoothstep(1.0, 0.93, radius);
        float alpha = tex.a * in.color.a * edge;
        // Additive pass uses source factor one, so premultiply here.
        return float4(tex.rgb * in.color.rgb * alpha, alpha);
    }
    float alpha = smoothstep(1.0, 0.0, radius);
    float core = pow(max(0.0, 1.0 - radius), 2.0);
    float outAlpha = in.color.a * alpha;
    return float4(in.color.rgb * (0.65 + core) * outAlpha, outAlpha);
}
