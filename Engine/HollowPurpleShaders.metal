#include <metal_stdlib>
using namespace metal;

struct HPVertexOut {
    float4 position [[position]];
    float2 uv;
};

// Keep this layout in sync with HollowShaderUniforms in HollowPurpleRenderer.swift.
struct HPUniforms {
    float4 timing;    // x time, y dt, z aspect (W/H), w phase code
    float4 left;      // xy screen-normalized palm, z radius/width, w intensity
    float4 right;     // xy screen-normalized palm, z radius/width, w intensity
    float4 purple;    // xy screen-normalized center, z radius/width, w intensity
    float4 gather;    // x gatherProgress, y charge, z flightProgress, w impactStrength
    float4 trail;     // x dirW.x, y dirW.y, z releaseAge, w releaseCharge
    float4 feedback;  // x flash, y shakePixels, z impactAge, w unused
    float4 post;      // x bloom, y chromatic, z distortion, w radial blur
    float4 color;     // purple rgb, a strength
    float4 params;    // x glow, y/z/w unused
    float4 view;      // xy target pixels, z 1/width, w 1/height
};

struct HPBlurUniforms {
    float4 texel; // xy one source texel in UV, zw unused
};

vertex HPVertexOut hp_vertex(uint vertexID [[vertex_id]]) {
    float2 position = float2(vertexID == 1 ? 3.0 : -1.0, vertexID == 2 ? 3.0 : -1.0);
    HPVertexOut out;
    out.position = float4(position, 0.0, 1.0);
    out.uv = float2(position.x * 0.5 + 0.5, 0.5 - position.y * 0.5);
    return out;
}

static inline float2 hp_to_width_units(float2 uv, float aspect) {
    return float2(uv.x, uv.y / max(aspect, 0.001));
}

static inline float hp_hash(float n) {
    return fract(sin(n * 127.1 + 311.7) * 43758.5453);
}

// Procedural, animated plasma orb. All coordinates/radius are in screen widths.
static inline float3 hp_energy(
    float2 widthPoint, float2 centerWidth, float radius, float3 color,
    float time, float strength, float seed
) {
    if (radius < 0.0005 || strength <= 0.0001) return float3(0.0);
    float2 d = widthPoint - centerWidth;
    float2 n = d / radius;
    float r = length(n);
    if (r > 2.6) return float3(0.0);
    float body = smoothstep(1.035, 0.945, r);
    float halo = exp(-r * r * 2.0) * (1.0 - body);
    float rim = exp(-pow((r - 0.93) * 12.0, 2.0)) * body;
    float angle = atan2(n.y, n.x);
    float plasma = 0.58
        + 0.21 * sin(n.x * 10.0 + sin(n.y * 7.0 + time * 1.8) * 1.8 + time * 1.4 + seed)
        + 0.15 * sin(n.y * 15.0 - n.x * 8.0 - time * 2.6 + seed * 2.1);
    float strands = pow(max(0.0, sin(angle * 6.0 + r * 10.0 - time * 3.6 + seed)), 8.0);
    float core = exp(-r * r * 17.0);
    float3 white = mix(color, float3(1.0, 0.97, 1.0), 0.64);
    // A dense, clearly colored body (coverage is composited over the camera in
    // hp_scene_fragment) plus a small white-hot centre and crisp rim.
    float3 v = color * (body * (0.92 + 0.22 * plasma) + halo * 0.30 + strands * body * 0.42);
    v += white * (core * 0.58 + rim * 0.52);
    // Two thin concentric rings travel outward around the orb.
    float ring1 = exp(-pow((r - 1.30) * 21.0, 2.0));
    float ring2 = exp(-pow((r - 1.56) * 25.0, 2.0));
    float ringPulse = 0.64 + 0.36 * sin(time * 2.4 + seed);
    v += mix(color, white, 0.24) * (ring1 * 0.46 + ring2 * 0.20) * ringPulse * body;
    return v * strength;
}

static inline float hp_coverage(
    float2 uv, float aspect, float2 center, float radius
) {
    if (radius < 0.0005) return 0.0;
    float2 d = hp_to_width_units(uv, aspect) - hp_to_width_units(center, aspect);
    float r = length(d) / radius;
    return smoothstep(1.035, 0.945, r);
}

static inline float3 hp_energy_screen(
    float2 uv, float aspect, float2 center, float radius, float3 color,
    float time, float strength, float seed
) {
    float2 p = hp_to_width_units(uv, aspect);
    float2 c = hp_to_width_units(center, aspect);
    float2 d = p - c;
    return hp_energy(p, c, radius, color, time, strength, seed);
}

fragment float4 hp_scene_fragment(
    HPVertexOut in [[stage_in]],
    constant HPUniforms& u [[buffer(0)]],
    texture2d<float> camera [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    float2 uv = clamp(in.uv, float2(0.001), float2(0.999));
    float aspect = max(u.timing.z, 0.001);
    float time = u.timing.x;
    float3 cameraColor = camera.sample(texSampler, uv).rgb;
    float3 energy = float3(0.0);
    float coverage = 0.0;
    float3 purpleLinear = pow(max(u.color.rgb, float3(0.0)), float3(2.2));
    float3 blueLinear = pow(float3(70.0 / 255.0, 150.0 / 255.0, 1.0), float3(2.2));
    float3 redLinear = pow(float3(1.0, 70.0 / 255.0, 90.0 / 255.0), float3(2.2));

    if (u.left.w > 0.001) {
        energy += hp_energy_screen(uv, aspect, u.left.xy, u.left.z, blueLinear, time, u.left.w, 1.7);
        coverage = max(coverage, hp_coverage(uv, aspect, u.left.xy, u.left.z));
    }
    if (u.right.w > 0.001) {
        energy += hp_energy_screen(uv, aspect, u.right.xy, u.right.z, redLinear, time, u.right.w, 4.1);
        coverage = max(coverage, hp_coverage(uv, aspect, u.right.xy, u.right.z));
    }
    if (u.purple.w > 0.001) {
        energy += hp_energy_screen(uv, aspect, u.purple.xy, u.purple.z, purpleLinear, time, u.purple.w, 7.7);
        coverage = max(coverage, hp_coverage(uv, aspect, u.purple.xy, u.purple.z));
    }

    // GATHER/CHARGE: particles and orbs pull toward the two palms / midpoint.
    float phase = u.timing.w;
    if (phase > 0.5 && phase < 4.5) {
        float2 p = hp_to_width_units(uv, aspect);
        float2 c = hp_to_width_units(u.purple.xy, aspect);
        float ring = exp(-pow((length(p - c) - u.purple.z * 2.2) * 22.0, 2.0));
        energy += purpleLinear * ring * 0.35 * u.gather.y;
    }

    // FLIGHT: speed lines trailing behind the orb along the palm velocity.
    if (phase > 3.5 && phase < 4.5) {
        float2 p = hp_to_width_units(uv, aspect);
        float2 c = hp_to_width_units(u.purple.xy, aspect);
        float2 dir = u.trail.xy;
        float m = max(0.001, length(dir));
        dir /= m;
        float2 perp = float2(-dir.y, dir.x);
        float2 d = p - c;
        float along = -dot(d, dir);
        float across = abs(dot(d, perp));
        float k = u.gather.z;
        float linePhase = atan2(d.y, d.x) * 3.0 + time * 10.0 + k * 8.0;
        float lines = pow(max(0.0, sin(linePhase)), 16.0) * exp(-across * 18.0);
        lines *= smoothstep(0.80, 0.08, along / max(0.14, 0.5 * k + 0.12));
        energy += mix(purpleLinear, float3(1.0), 0.45) * lines * 0.55;
    }

    // RELEASE shockwave: radius travels from 0 to 1.5 × screen height.
    float releaseAge = u.trail.z;
    if (releaseAge >= 0.0 && releaseAge < 0.36) {
        float p = saturate(releaseAge / 0.35);
        float radiusW = p * 1.5 / aspect;
        float2 mid = hp_to_width_units(u.purple.xy, aspect);
        float2 d = hp_to_width_units(uv, aspect) - mid;
        float r = length(d) / max(radiusW, 0.002);
        float ring = exp(-pow((r - 1.0) * 42.0, 2.0)) * (1.0 - p);
        energy += mix(float3(0.72, 0.60, 1.0), float3(1.0), 0.45) * ring * 0.75;
        float trailGlow = exp(-max(0.0, r - 1.0) * 7.0) * step(1.0, r) * (1.0 - p) * 0.15;
        energy += purpleLinear * trailGlow;
    }

    // IMPACT: two expanding rings plus a short-lived afterglow.
    float impactAge = u.feedback.z;
    if (impactAge >= 0.0 && impactAge < 1.2) {
        float2 c = hp_to_width_units(u.purple.xy, aspect);
        float2 d = hp_to_width_units(uv, aspect) - c;
        float dist = length(d);
        for (int i = 0; i < 2; i++) {
            float delay = float(i) * 0.10;
            float t = max(0.0, impactAge - delay);
            float p = saturate(t / 0.62);
            float radiusW = (0.04 + 0.82 * p) * (1.0 - 0.18 * float(i));
            float ring = exp(-pow((dist / max(radiusW, 0.002) - 1.0) * 38.0, 2.0)) * (1.0 - p);
            energy += mix(purpleLinear, float3(1.0), 0.40) * ring * (0.85 - 0.25 * float(i)) * saturate(u.gather.w);
        }
        float afterglow = exp(-max(0.0, impactAge - 0.12) * 5.0) * (1.0 - saturate(impactAge / 1.05));
        energy += purpleLinear * afterglow * 0.14 * saturate(u.gather.w);
    }

    energy *= u.color.a;
    coverage = saturate(coverage * saturate(u.color.a));
    cameraColor *= (1.0 - 0.94 * coverage);
    return float4(cameraColor + energy, 1.0);
}

fragment float4 hp_downsample_fragment(
    HPVertexOut in [[stage_in]],
    constant HPBlurUniforms& b [[buffer(0)]],
    texture2d<float> source [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    float2 uv = in.uv;
    float2 d = b.texel.xy;
    float3 a = source.sample(texSampler, uv + float2(-d.x, -d.y)).rgb;
    float3 c = source.sample(texSampler, uv + float2( d.x, -d.y)).rgb;
    float3 e = source.sample(texSampler, uv + float2(-d.x,  d.y)).rgb;
    float3 g = source.sample(texSampler, uv + float2( d.x,  d.y)).rgb;
    float3 glow = (a + c + e + g) * 0.25;
    float3 bright = max(glow - float3(0.55), float3(0.0));
    return float4(bright, 1.0);
}

fragment float4 hp_blur_h_fragment(
    HPVertexOut in [[stage_in]],
    constant HPBlurUniforms& b [[buffer(0)]],
    texture2d<float> source [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    float3 sum = float3(0.0);
    float2 d = b.texel.xy;
    for (int i = -5; i <= 5; i++) {
        float w = exp(-float(i * i) / 18.0);
        sum += source.sample(texSampler, in.uv + float2(float(i) * d.x, 0.0)).rgb * w;
    }
    return float4(sum / 7.72, 1.0);
}

fragment float4 hp_blur_v_fragment(
    HPVertexOut in [[stage_in]],
    constant HPBlurUniforms& b [[buffer(0)]],
    texture2d<float> source [[texture(0)]],
    sampler texSampler [[sampler(0)]]
) {
    float3 sum = float3(0.0);
    float2 d = b.texel.xy;
    for (int i = -5; i <= 5; i++) {
        float w = exp(-float(i * i) / 18.0);
        sum += source.sample(texSampler, in.uv + float2(0.0, float(i) * d.y)).rgb * w;
    }
    return float4(sum / 7.72, 1.0);
}

fragment float4 hp_composite_fragment(
    HPVertexOut in [[stage_in]],
    constant HPUniforms& u [[buffer(0)]],
    texture2d<float> scene [[texture(0)]],
    texture2d<float> bloom [[texture(1)]],
    sampler texSampler [[sampler(0)]]
) {
    float2 uv = clamp(in.uv, float2(0.001), float2(0.999));
    float phase = u.timing.w;
    float aspect = max(u.timing.z, 0.001);

    // Camera/subtle screen shake is applied to the image source. UI remains still.
    float2 shake = float2(sin(u.timing.x * 97.0), cos(u.timing.x * 83.0)) * u.feedback.y * u.view.zw;
    uv = clamp(uv + shake, float2(0.001), float2(0.999));

    float2 distortion = float2(0.0);
    if (u.post.z > 0.0001) {
        float2 d = uv - u.purple.xy;
        float r = length(d);
        distortion = d / max(r, 0.0001) * sin(r * 72.0 - u.timing.x * 8.0) * 0.0045 * u.post.z;
    }
    float2 suv = clamp(uv + distortion, float2(0.001), float2(0.999));

    float3 color = scene.sample(texSampler, suv).rgb;
    if (u.post.y > 0.0001) {
        float2 d = uv - u.purple.xy;
        float r = max(0.0001, length(d));
        float2 dir = d / r;
        float amount = u.post.y * (0.0012 + 0.0028 * u.gather.z);
        color.r = scene.sample(texSampler, clamp(suv + dir * amount, float2(0.001), float2(0.999))).r;
        color.g = scene.sample(texSampler, suv).g;
        color.b = scene.sample(texSampler, clamp(suv - dir * amount, float2(0.001), float2(0.999))).b;
    }
    if (u.post.w > 0.0001 && phase > 3.5 && phase < 4.5) {
        float2 dir = uv - u.purple.xy;
        float3 sum = color;
        for (int i = 1; i <= 5; i++) {
            float t = float(i) / 5.0;
            float2 p = clamp(suv - dir * t * 0.030 * u.post.w, float2(0.001), float2(0.999));
            sum += scene.sample(texSampler, p).rgb;
        }
        color = sum / 6.0;
    }

    if (u.post.x > 0.0001) {
        color += bloom.sample(texSampler, uv).rgb * u.post.x;
    }

    // Exposure + filmic shoulder + display gamma.
    color = max(color, float3(0.0));
    color = float3(1.0) - exp(-color * 1.12);
    color = pow(max(color, float3(0.0)), float3(1.0 / 2.2));

    // Release / impact white flash (kept additive so it never washes the whole
    // frame for more than the specified decay).
    float flash = saturate(u.feedback.x);
    color = mix(color, float3(1.0), flash * 0.92);

    return float4(saturate(color), 1.0);
}

struct HPParticleGPU {
    float2 position;
    float size;
    float alpha;
    float4 color;
};

struct HPParticleOut {
    float4 position [[position]];
    float2 local;
    float4 color;
};

vertex HPParticleOut hp_particle_vertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant HPParticleGPU* particles [[buffer(0)]],
    constant float4& viewport [[buffer(1)]]
) {
    HPParticleGPU particle = particles[instanceID];
    const float2 corners[6] = {
        float2(-1.0, -1.0), float2(1.0, -1.0), float2(1.0, 1.0),
        float2(-1.0, -1.0), float2(1.0, 1.0), float2(-1.0, 1.0)
    };
    float2 corner = corners[vertexID % 6];
    float aspect = max(viewport.x, 0.001);
    float2 ndc = float2(particle.position.x * 2.0 - 1.0, 1.0 - 2.0 * particle.position.y);
    ndc.x += corner.x * particle.size * 2.0 / aspect;
    ndc.y += corner.y * particle.size * 2.0;
    HPParticleOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.local = corner;
    out.color = particle.color;
    out.color.a *= particle.alpha;
    return out;
}

fragment float4 hp_particle_fragment(HPParticleOut in [[stage_in]]) {
    float radius = length(in.local);
    float falloff = smoothstep(1.0, 0.0, radius);
    float core = pow(max(0.0, 1.0 - radius), 3.0);
    float alpha = in.color.a * falloff;
    float3 linearColor = pow(max(in.color.rgb, float3(0.0)), float3(2.2));
    return float4(linearColor * (1.25 + core * 2.4) * alpha, alpha);
}
