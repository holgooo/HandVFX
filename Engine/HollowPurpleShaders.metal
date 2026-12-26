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

static inline float hp_noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hp_hash(dot(i, float2(127.1, 311.7)));
    float b = hp_hash(dot(i + float2(1.0, 0.0), float2(127.1, 311.7)));
    float c = hp_hash(dot(i + float2(0.0, 1.0), float2(127.1, 311.7)));
    float d = hp_hash(dot(i + float2(1.0, 1.0), float2(127.1, 311.7)));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

static inline float hp_fbm(float2 p) {
    float value = 0.0;
    float amplitude = 0.55;
    for (int i = 0; i < 3; i++) {
        value += amplitude * hp_noise(p);
        p = float2(p.x * 1.63 - p.y * 1.17 + 13.7, p.x * 1.17 + p.y * 1.63 + 5.1);
        amplitude *= 0.5;
    }
    return value;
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
    // Domain-warped, flowing plasma instead of a flat radial gradient. The
    // folded noise creates luminous fibres, dark rolling pockets and a curved
    // spherical highlight that makes the orb read as a volume in camera space.
    float2 p = n * 2.35 + seed * 2.17;
    float2 flow = p + float2(time * 0.42, -time * 0.31);
    float2 warp = float2(hp_fbm(flow + seed * 0.71), hp_fbm(flow * 1.17 + float2(9.3, -4.7))) - 0.5;
    float turbulence = hp_fbm(p * 1.72 + warp * 2.1 + float2(-time * 0.58, time * 0.39));
    float filaments = pow(saturate(1.0 - abs(2.0 * turbulence - 1.0)), 2.6);
    float strands = pow(max(0.0, sin(angle * 6.0 + r * 12.0 - time * 4.1 + warp.x * 7.0 + seed)), 8.0);
    float sphere = sqrt(max(0.0, 1.0 - min(r, 1.0) * min(r, 1.0)));
    float core = exp(-r * r * 15.0);
    float3 white = mix(color, float3(1.0, 0.97, 1.0), 0.64);
    float3 deep = color * 0.42;
    float3 v = body * (deep + color * (0.48 + 0.88 * turbulence));
    v += body * mix(color, white, 0.62) * (filaments * 0.62 * sphere + strands * 0.34);
    v += body * white * core * (0.30 + 0.30 * sphere);
    v += color * halo * 0.34;
    v += white * rim * 0.62;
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
    // CHARGE: red and blue plasma streams spiral inward and feed the purple
    // core. This gives the charging phase the "two energies being pulled into
    // one" look instead of only a growing flat disk.
    if (phase > 1.5 && phase < 2.5) {
        float2 p = hp_to_width_units(uv, aspect);
        float2 c = hp_to_width_units(u.purple.xy, aspect);
        float2 d = p - c;
        float r = max(0.0001, length(d));
        float angle = atan2(d.y, d.x);
        float armBlue = pow(max(0.0, sin(angle * 2.0 - r * 9.0 - time * 5.5)), 6.0);
        float armRed = pow(max(0.0, sin(angle * 2.0 + 2.2 + r * 7.0 + time * 4.7)), 7.0);
        float feed = exp(-r * 7.0) * smoothstep(0.0, 0.035, r)
            * smoothstep(0.34, 0.06, r) * saturate(u.gather.y * 2.4);
        energy += (blueLinear * armBlue + redLinear * armRed) * feed * 1.2;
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
    if (impactAge >= 0.0 && impactAge < 1.35) {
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
        energy += purpleLinear * afterglow * 0.24 * saturate(u.gather.w);
        // A slow, noisy violet cloud lingers after the spherical blast fades.
        float cloudNoise = hp_fbm(d * 8.0 + float2(time * 0.65, -time * 0.42));
        float cloud = smoothstep(0.06, 0.5, dist) * exp(-dist * 2.0) * (0.25 + 0.75 * cloudNoise);
        cloud *= exp(-impactAge * 2.2) * saturate(u.gather.w);
        energy += mix(purpleLinear, float3(0.45, 0.08, 1.0), 0.36) * cloud * 0.95;
        // Rotating, ragged flame lobes break the circular blast silhouette.
        float plumeAngle = atan2(d.y, d.x);
        float plumeNoise = hp_fbm(float2(plumeAngle * 2.1 + time * 0.45, dist * 6.0 - impactAge * 5.5));
        float lobes = pow(max(0.0, sin(plumeAngle * 5.0 + plumeNoise * 6.5 - time * 1.2)), 3.0);
        float envelopeRadius = 0.10 + 0.56 * smoothstep(0.0, 0.22, impactAge);
        float envelope = smoothstep(envelopeRadius, envelopeRadius * 0.18, dist)
            * exp(-impactAge * 1.9) * (0.25 + 0.75 * plumeNoise);
        energy += mix(purpleLinear, float3(0.55, 0.10, 1.0), 0.28)
            * envelope * (0.55 + 0.9 * lobes) * 1.05 * saturate(u.gather.w);
        // The fast collision front tears outward past the slower shock rings.
        float frontRadius = 0.045 + 1.42 * impactAge;
        float shock = exp(-pow((dist - frontRadius) / 0.055, 2.0)) * exp(-impactAge * 1.85);
        energy += mix(purpleLinear, float3(1.0), 0.56) * shock * 1.25 * saturate(u.gather.w);
        // Jagged radial space fissures, strongest at the collision instant.
        float angle = atan2(d.y, d.x);
        float bend = 1.7 * sin(angle * 5.0 + time * 2.4) + 0.8 * sin(angle * 9.0 - time * 3.2);
        float spokes = pow(max(0.0, sin(angle * 11.0 + bend)), 34.0)
            + 0.55 * pow(max(0.0, sin(angle * 17.0 - bend * 0.7)), 46.0);
        float fissure = spokes * exp(-dist * 4.2) * smoothstep(0.015, 0.22, dist) * exp(-impactAge * 3.0);
        energy += mix(purpleLinear, float3(1.0), 0.62) * fissure * 1.15 * saturate(u.gather.w);
        // Jagged electric ring branching around the expanding blast front.
        float arcRadius = 0.12 + 0.95 * impactAge
            + 0.040 * sin(angle * 11.0 + time * 9.0)
            + 0.022 * sin(angle * 23.0 - time * 12.0);
        float arc = exp(-pow((dist - arcRadius) / 0.015, 2.0));
        float arcGate = smoothstep(0.42, 0.66, hp_noise(float2(angle * 3.4 + 5.0, impactAge * 4.0)));
        energy += mix(purpleLinear, float3(1.0), 0.78) * arc * arcGate * 1.8 * exp(-impactAge * 1.45) * saturate(u.gather.w);
    }

    energy *= u.color.a;
    coverage = saturate(coverage * saturate(u.color.a));
    cameraColor *= (1.0 - 0.94 * coverage);
    // Camera frames are already display-referred. Tone-map ONLY the added
    // energy, then add it back to the untouched camera pixels. This removes the
    // implicit global grading/filter that the old whole-frame tone map applied.
    float3 exposed = float3(1.0) - exp(-max(energy, float3(0.0)) * 0.92);
    float3 energyDisplay = pow(max(exposed, float3(0.0)), float3(1.0 / 2.2));
    return float4(saturate(cameraColor + energyDisplay), 1.0);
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

// Screen-space approximation of bounce light: nearby room/hand pixels pick up
// the orb's colour, and already bright surfaces receive a stronger specular
// tint. This is not ray-traced reflection, but it makes the energy feel
// embedded in the camera's real lighting instead of pasted on top.
static inline float3 hp_light_wrap(
    texture2d<float> camera, sampler texSampler, float2 uv, float aspect,
    float2 center, float radius, float3 tint, float intensity
) {
    if (radius < 0.0005 || intensity < 0.001) return float3(0.0);
    float2 d = hp_to_width_units(uv, aspect) - hp_to_width_units(center, aspect);
    float rr = length(d) / radius;
    if (rr > 4.2) return float3(0.0);
    float falloff = exp(-max(0.0, rr - 0.65) * 1.50) * intensity;
    float2 px = float2(0.0035, 0.0035);
    float3 env = (
        camera.sample(texSampler, clamp(uv + float2(px.x, 0.0), float2(0.001), float2(0.999))).rgb +
        camera.sample(texSampler, clamp(uv - float2(px.x, 0.0), float2(0.001), float2(0.999))).rgb +
        camera.sample(texSampler, clamp(uv + float2(0.0, px.y), float2(0.001), float2(0.999))).rgb +
        camera.sample(texSampler, clamp(uv - float2(0.0, px.y), float2(0.001), float2(0.999))).rgb
    ) * 0.25;
    float lum = dot(env, float3(0.299, 0.587, 0.114));
    float specular = smoothstep(0.28, 0.92, lum);
    float3 bounce = env * tint * (0.11 + 0.70 * specular * specular) * falloff;
    float3 glow = tint * (0.065 + 0.09 * specular) * falloff;
    return bounce + glow;
}

fragment float4 hp_composite_fragment(
    HPVertexOut in [[stage_in]],
    constant HPUniforms& u [[buffer(0)]],
    texture2d<float> scene [[texture(0)]],
    texture2d<float> bloom [[texture(1)]],
    texture2d<float> camera [[texture(2)]],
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
        float2 dir = d / max(r, 0.0001);
        float active = saturate(u.purple.w);
        float lens = exp(-r * r * 30.0);
        // Charge: a travelling ripple plus a real radial lens pull around the
        // plasma orb, and an opposing tangential swirl that folds the room
        // around it instead of only wobbling the night. These are camera UV
        // displacements, so the physical hand/background visibly warps.
        float wave = sin(r * 72.0 - u.timing.x * 8.0) * 0.0105
                   + sin(r * 31.0 + u.timing.x * 3.7) * 0.0040;
        distortion += dir * wave * u.post.z;
        distortion += dir * lens * (0.016 + 0.022 * active) * u.post.z;
        distortion += float2(-dir.y, dir.x)
                    * (lens * 0.021 + sin(r * 44.0 - u.timing.x * 6.0) * 0.0045)
                    * u.post.z * (0.30 + 0.70 * active);
    }
    // IMPACT: a travelling compression front bends camera pixels around the
    // collision point, followed by two decaying spatial ripples. This is a UV
    // displacement field (not a flat overlay), so the room and hands visibly
    // wobble as the shock passes.
    float impactAge = u.feedback.z;
    float impactShade = 0.0;
    if (impactAge >= 0.0 && impactAge < 1.22) {
        float2 d = uv - u.purple.xy;
        float2 dw = float2(d.x, d.y / aspect);
        float r = max(0.0001, length(dw));
        float2 dirW = dw / r;
        float front = 0.035 + 1.56 * impactAge;
        float band = exp(-pow((r - front) / 0.088, 2.0));
        float behind = max(0.0, front - r);
        float tail = exp(-behind * 4.3) * sin(behind * 86.0 - impactAge * 24.0);
        float fade = exp(-impactAge * 1.32) * saturate(u.gather.w);
        float2 offsetUV = float2(dirW.x, dirW.y * aspect);
        distortion -= offsetUV * (band * 0.046 + tail * 0.021) * fade;
        // Add a twisting/folding inner field behind the shock front. The
        // lens-like r² term is strongest near the impact core and decays with
        // distance, giving the whole frame a brief gravity-well distortion.
        float twist = sin(r * 56.0 - impactAge * 27.0) * fade * exp(-r * 3.1);
        distortion += float2(-dirW.x, dirW.y * aspect) * twist * 0.024;
        distortion -= offsetUV * exp(-r * r * 17.0) * fade * 0.022;
        impactShade = exp(-pow((r - front) / 0.21, 2.0)) * fade;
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
    if (u.post.w > 0.0001 && phase > 3.5 && phase < 5.5) {
        float2 dir = uv - u.purple.xy;
        float3 sum = color;
        for (int i = 1; i <= 5; i++) {
            float t = float(i) / 5.0;
            float2 p = clamp(suv - dir * t * 0.030 * u.post.w, float2(0.001), float2(0.999));
            sum += scene.sample(texSampler, p).rgb;
        }
        color = sum / 6.0;
    }

    // Approximate light spill / specular bounce from each active orb onto the
    // surrounding real camera image. Blue and red use their display-referred
    // reference colours; the purple orb follows the effect colour parameter.
    float3 blueTint = float3(70.0 / 255.0, 150.0 / 255.0, 1.0);
    float3 redTint = float3(1.0, 70.0 / 255.0, 90.0 / 255.0);
    color += hp_light_wrap(camera, texSampler, uv, aspect, u.left.xy, u.left.z, blueTint, saturate(u.left.w));
    color += hp_light_wrap(camera, texSampler, uv, aspect, u.right.xy, u.right.z, redTint, saturate(u.right.w));
    color += hp_light_wrap(camera, texSampler, uv, aspect, u.purple.xy, u.purple.z, u.color.rgb, saturate(u.purple.w));

    // The shock front also compresses light: a dark violet ring sweeps outward
    // around the collision, as if space itself is being folded inward.
    color *= (1.0 - 0.44 * saturate(impactShade));

    if (u.post.x > 0.0001) {
        color += bloom.sample(texSampler, uv).rgb * u.post.x;
    }

    // No global grading / exposure filter here: scene camera pixels are already
    // display-referred and only the added energy was tone-mapped in scene pass.
    color = max(color, float3(0.0));

    // Release / impact white flash (kept additive so it never washes the whole
    // frame for more than the specified decay).
    float flash = saturate(u.feedback.x);
    float3 flashColor = mix(float3(1.0), float3(0.88, 0.46, 1.0), (phase > 2.5 && phase < 3.5) ? 0.68 : 0.28);
    color = mix(color, flashColor, flash * 0.86);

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
