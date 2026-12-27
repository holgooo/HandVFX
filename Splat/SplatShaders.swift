import Foundation

/// Runtime-compiled Metal source for the Mobile-GS-inspired probe.
/// Deliberately simplified: isotropic Gaussians, depth-weighted order-independent
/// accumulation, no learned view-dependent MLP, no mip/tile sorting.
enum SplatShaderSource {
    static let metal = """
    #include <metal_stdlib>
    using namespace metal;

    struct SplatGPU {
        float4 positionOpacity; // xyz meters, w opacity
        float4 color;           // rgb
        float4 scale;           // x sigma meters (isotropic prototype)
        float4 rotation;        // reserved
    };

    struct SplatUniforms {
        float4x4 view;
        float4 viewportFocal; // width, height, focal pixels, time
        float4 params;        // weight gain, unused, unused, unused
    };

    struct SplatOut {
        float4 position [[position]];
        float2 local;
        float4 color;
        float opacity;
        float depth;
        float sigmaMeters;
    };

    struct SplatFragmentOut {
        half4 accum [[color(0)]];
        half4 trans [[color(1)]];
    };

    vertex SplatOut splat_vertex(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        const device SplatGPU* gaussians [[buffer(0)]],
        constant SplatUniforms& u [[buffer(1)]]
    ) {
        SplatGPU g = gaussians[iid];
        SplatOut out;
        out.color = g.color;
        out.opacity = 0.0;
        out.depth = 1.0;
        float3 position = g.positionOpacity.xyz;
        float opacity = g.positionOpacity.w;
        float sigma = g.scale.x;
        // Dynamic effect mode: camera-space burst with drag, lift, gravity,
        // swirl and lifetime fade. Static probe passes params.z = 0.
        if (u.params.z > 0.5) {
            float life = max(0.05, g.rotation.w);
            float age = max(0.0, u.params.y);
            float k = clamp(age / life, 0.0, 1.0);
            float drag = max(0.55, g.scale.w);
            float travel = (1.0 - exp(-drag * age)) / drag;
            position += g.rotation.xyz * travel;
            position.y -= 0.18 * age * age;
            float swirl = age * 0.6;
            float cs = cos(swirl);
            float sn = sin(swirl);
            position.xz = float2(position.x * cs - position.z * sn,
                                 position.x * sn + position.z * cs);
            sigma *= 0.85 + 0.55 * k;
            float fade = 1.0 - k;
            opacity *= fade * fade;
            if (age >= life) { opacity = 0.0; }
        }
        out.sigmaMeters = sigma;
        out.local = float2(0.0);
        out.position = float4(2.0, 2.0, 2.0, 1.0);

        float4 viewPosition = u.view * float4(position, 1.0);
        float depth = -viewPosition.z;
        if (depth <= 0.05) { return out; }

        float2 viewport = max(u.viewportFocal.xy, float2(1.0));
        float focal = u.viewportFocal.z;
        float2 center = float2(
            viewport.x * 0.5 + viewPosition.x * focal / depth,
            viewport.y * 0.5 - viewPosition.y * focal / depth
        );
        float sigmaPixels = max(0.25, sigma * focal / depth);
        float radiusPixels = sigmaPixels * 3.0;

        const float2 corners[6] = {
            float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0),
            float2(-1.0, 1.0), float2(1.0, -1.0), float2(1.0, 1.0)
        };
        float2 corner = corners[vid];
        float2 pixel = center + corner * radiusPixels;
        float2 ndc = float2(pixel.x / viewport.x * 2.0 - 1.0,
                            1.0 - pixel.y / viewport.y * 2.0);
        out.position = float4(ndc, 0.5, 1.0);
        out.local = corner;
        out.opacity = clamp(opacity, 0.0, 1.0);
        out.depth = depth;
        return out;
    }

    fragment SplatFragmentOut splat_fragment(
        SplatOut in [[stage_in]],
        constant SplatUniforms& u [[buffer(1)]]
    ) {
        // Gaussian defined in units of 3 sigma; exp(-0.5*(3r)^2).
        float radius2 = dot(in.local, in.local);
        float alpha = clamp(in.opacity * exp(-4.5 * radius2), 0.0, 1.0);
        // Mobile-GS Eq.3-style depth/scale weight, phi fixed to 1 for this probe.
        float safeDepth = max(0.10, in.depth);
        float depthWeight = 1.0 + 1.0 / (safeDepth * safeDepth) + exp(in.sigmaMeters / safeDepth);
        float weight = clamp(depthWeight, 0.0, 8.0) * max(0.0, u.params.x);
        float contribution = alpha * weight;

        SplatFragmentOut out;
        out.accum = half4(half3(in.color.rgb * contribution), half(contribution));
        out.trans = half4(0.0, 0.0, 0.0, half(alpha));
        return out;
    }

    struct FullscreenOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex FullscreenOut splat_fullscreen_vertex(uint vid [[vertex_id]]) {
        const float2 positions[3] = {
            float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0)
        };
        float2 p = positions[vid];
        FullscreenOut out;
        out.position = float4(p, 0.0, 1.0);
        out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
        return out;
    }

    constexpr sampler splatLinear(coord::normalized, address::clamp_to_edge, filter::linear);

    fragment half4 splat_composite_fragment(
        FullscreenOut in [[stage_in]],
        texture2d<float> accum [[texture(0)]],
        texture2d<float> trans [[texture(1)]],
        constant SplatUniforms& u [[buffer(1)]]
    ) {
        float2 uv = clamp(in.uv, float2(0.0), float2(1.0));
        float4 a = accum.sample(splatLinear, uv);
        float T = clamp(trans.sample(splatLinear, uv).a, 0.0, 1.0);
        float3 normalisedColor = a.rgb / max(a.a, 0.00001);
        float coverage = 1.0 - T;

        float aspect = u.viewportFocal.x / max(u.viewportFocal.y, 1.0);
        float2 p = uv * 2.0 - 1.0;
        p.x *= aspect;
        float glow = exp(-dot(p, p) * 1.25);
        float3 background = float3(0.015, 0.018, 0.035)
            + float3(0.050, 0.035, 0.110) * glow;
        float3 color = normalisedColor * coverage + background * T;
        return half4(half3(saturate(color)), 1.0h);
    }

    // AR overlay variant: leave the captured AR camera scene in the
    // transmittance gaps instead of drawing a synthetic dark background.
    fragment half4 splat_overlay_composite_fragment(
        FullscreenOut in [[stage_in]],
        texture2d<float> accum [[texture(0)]],
        texture2d<float> trans [[texture(1)]],
        texture2d<float> source [[texture(2)]],
        constant SplatUniforms& u [[buffer(1)]]
    ) {
        float2 uv = clamp(in.uv, float2(0.0), float2(1.0));
        float4 a = accum.sample(splatLinear, uv);
        float T = clamp(trans.sample(splatLinear, uv).a, 0.0, 1.0);
        float3 normalisedColor = a.rgb / max(a.a, 0.00001);
        float coverage = 1.0 - T;
        float3 sourceColor = source.sample(splatLinear, uv).rgb;
        float3 color = normalisedColor * coverage + sourceColor * T;
        return half4(half3(saturate(color)), 1.0h);
    }
    """
}
