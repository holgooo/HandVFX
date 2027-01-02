import Foundation
import Metal
import QuartzCore
import simd
@preconcurrency import ARKit
@preconcurrency import RealityKit

struct EnvironmentLightUniforms {
    var viewProjection: simd_float4x4
    /// ARKit's camera view matrix for the current display orientation. Unlike
    /// `inverse(camera.transform)` this includes the camera-sensor -> screen
    /// rotation (90 degrees in portrait), which keeps the G-buffer upright.
    var viewMatrix: simd_float4x4
    /// Inverse of viewMatrix: oriented view space -> world space (used to
    /// reconstruct world positions from dense LiDAR depth).
    var worldFromView: simd_float4x4
    var cameraPosition: SIMD4<Float>
    var orbPositionRadius: SIMD4<Float>
    var orbColorIntensity: SIMD4<Float>
    var params: SIMD4<Float> // x active, y projection xx, z projection yy, w debug mode (0 off, 1 depth, 2 normal)
    var lightingParams: SIMD4<Float> // x reflections on, y roughness scale, z reflection strength, w unused
    /// Inverse displayTransform rows (normalized viewport UV -> normalized
    /// camera/depth-image UV).
    var depthTransformX: SIMD4<Float>
    var depthTransformY: SIMD4<Float>
    /// x = dense depth valid, y = depth texture width, z = depth texture height.
    var depthParams: SIMD4<Float>
    /// Dynamic firework lights: xyz = world position, colour.w = intensity.
    var fireworkPos0: SIMD4<Float> = .zero
    var fireworkColor0: SIMD4<Float> = .zero
    var fireworkPos1: SIMD4<Float> = .zero
    var fireworkColor1: SIMD4<Float> = .zero
    var fireworkPos2: SIMD4<Float> = .zero
    var fireworkColor2: SIMD4<Float> = .zero
    /// x = target width (px), y = target height (px), z = aspect, w = overlay active.
    var frameParams: SIMD4<Float> = .zero
    /// x = planar mirror enabled, y = ground plane world Y, z = strength, w unused.
    var mirrorParams: SIMD4<Float> = .zero
}

struct EnvironmentLightingMeshBuffers {
    let positions: MTLBuffer
    let normals: MTLBuffer
    /// float4 per vertex: x = roughness, y = F0, z = SSR allowed.
    let materials: MTLBuffer
    let indices: MTLBuffer
    let indexCount: Int
}

/// Instance buffer for the procedural firework overlay. Smoke instances come
/// first, then sparks/marker/glow/flash, so the overlay pass can draw smoke
/// before the additive-looking sparks.
struct FireworkOverlayBuffers {
    let particleBuffer: MTLBuffer
    let smokeCount: Int
    let otherCount: Int
    let enabled: Bool
}

enum EnvironmentLightShaderSource {
    static let metal = """
    #include <metal_stdlib>
    using namespace metal;
    struct EnvUniforms {
        float4x4 viewProjection;
        float4x4 viewMatrix;
        float4x4 worldFromView;
        float4 cameraPosition;
        float4 orbPositionRadius;
        float4 orbColorIntensity;
        float4 params;
        float4 lightingParams;
        float4 depthTransformX;
        float4 depthTransformY;
        float4 depthParams;
        float4 fireworkPos0;
        float4 fireworkColor0;
        float4 fireworkPos1;
        float4 fireworkColor1;
        float4 fireworkPos2;
        float4 fireworkColor2;
        float4 frameParams;
        float4 mirrorParams;
    };
    struct EnvMeshOut {
        float4 position [[position]];
        float3 worldNormal;
        float3 worldPosition;
        float4 material;
    };
    struct EnvGBufferOut {
        float4 normal [[color(0)]];
        float4 position [[color(1)]];
        float4 material [[color(2)]];
    };
    vertex EnvMeshOut env_mesh_vertex(
        uint vid [[vertex_id]],
        const device float3* positions [[buffer(0)]],
        const device float3* normals [[buffer(1)]],
        const device float4* materials [[buffer(2)]],
        constant EnvUniforms& u [[buffer(3)]]
    ) {
        float3 p = positions[vid];
        EnvMeshOut out;
        out.position = u.viewProjection * float4(p, 1.0);
        out.worldNormal = normals[vid];
        out.worldPosition = p;
        out.material = materials[vid];
        return out;
    }
    fragment EnvGBufferOut env_mesh_fragment(EnvMeshOut in [[stage_in]]) {
        EnvGBufferOut out;
        out.normal = float4(normalize(in.worldNormal + float3(0.0001)), 1.0);
        out.position = float4(in.worldPosition, 1.0);
        out.material = in.material;
        return out;
    }
    struct EnvFullscreenOut {
        float4 position [[position]];
        float2 uv;
    };
    vertex EnvFullscreenOut env_fullscreen_vertex(uint vid [[vertex_id]]) {
        const float2 p[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        EnvFullscreenOut out;
        out.position = float4(p[vid], 0.0, 1.0);
        out.uv = float2(p[vid].x * 0.5 + 0.5, 0.5 - p[vid].y * 0.5);
        return out;
    }
    constexpr sampler envLinear(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler envDepthSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    static inline float env_view_depth(float4x4 viewMatrix, float3 worldPos) {
        return -(viewMatrix * float4(worldPos, 1.0)).z;
    }

    // Screen-space shadow of the frozen scan mesh: march from the shaded
    // surface toward the orb and compare each projected sample with the
    // G-buffer depth. Returns 0 when room geometry blocks the light.
    static float env_light_visibility(
        float3 P, float3 lightPos, float4x4 viewProjection, float4x4 viewMatrix,
        texture2d<float> gPosition, sampler s
    ) {
        float4 lightClip = viewProjection * float4(lightPos, 1.0);
        if (lightClip.w <= 0.05) { return 1.0; }
        float3 lightNdc = lightClip.xyz / lightClip.w;
        if (abs(lightNdc.x) > 1.15 || abs(lightNdc.y) > 1.15) { return 1.0; }
        const int steps = 8;
        for (int i = 2; i < steps; i++) {
            float t = float(i) / float(steps);
            float3 samplePos = mix(P, lightPos, t);
            float4 clip = viewProjection * float4(samplePos, 1.0);
            if (clip.w <= 0.02) { continue; }
            float2 uv = float2(clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5);
            if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) { continue; }
            float4 occ = gPosition.sample(s, uv);
            if (occ.w > 0.5) {
                float occDepth = env_view_depth(viewMatrix, occ.xyz);
                float bias = max(0.04, clip.w * 0.03);
                if (occDepth > 0.0 && occDepth < clip.w - bias) { return 0.0; }
            }
        }
        return 1.0;
    }

    // Screen-space reflection of the live camera image. Returns black on a
    // miss; the caller adds the analytic orb mirror and Fresnel weight.
    static float3 env_ssr(
        float3 P, float3 R, float3 N, float4x4 viewProjection, float4x4 viewMatrix,
        texture2d<float> gPosition, texture2d<float> gNormal,
        texture2d<float> sourceColor, texture2d<float> overlay,
        float overlayEnabled, sampler s
    ) {
        float t = 0.05;
        const int steps = 20;
        for (int i = 0; i < steps; i++) {
            float3 q = P + R * t + N * 0.012;
            float4 clip = viewProjection * float4(q, 1.0);
            if (clip.w <= 0.05) { break; }
            float2 uv = float2(clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5);
            if (uv.x < 0.015 || uv.x > 0.985 || uv.y < 0.015 || uv.y > 0.985) { break; }
            float4 occ = gPosition.sample(s, uv);
            if (occ.w > 0.5) {
                float occDepth = env_view_depth(viewMatrix, occ.xyz);
                float diff = occDepth - clip.w;
                float thickness = max(0.08, clip.w * 0.06);
                if (diff > 0.0 && diff < thickness) {
                    // Only accept front-facing hits; this prevents the trace
                    // from latching onto back-facing geometry and drawing the
                    // blocky "cracked glass" duplicate.
                    float3 hitN = normalize(gNormal.sample(s, uv).xyz + float3(0.0001));
                    if (dot(hitN, R) < -0.02) {
                        float3 color = saturate(sourceColor.sample(s, uv).rgb);
                        if (overlayEnabled > 0.5) {
                            float4 ov = overlay.sample(s, uv);
                            color = color * (1.0 - saturate(ov.a)) + ov.rgb;
                        }
                        float2 edge = smoothstep(float2(0.0), float2(0.06), uv)
                                    * smoothstep(float2(0.0), float2(0.06), 1.0 - uv);
                        return color * edge.x * edge.y;
                    }
                }
                if (diff < -thickness) { break; }
            }
            t += 0.06 + 0.045 * t;
        }
        return float3(0.0);
    }

    // Analytic mirror image of the emissive orb: intersect the reflection ray
    // with the orb sphere. The orb is not part of the mesh G-buffer, so this
    // is what lets a glossy table show a purple glint of the light ball.
    static float3 env_orb_reflection(
        float3 P, float3 R, float3 orb, float orbRadius, float3 orbColor, float intensity
    ) {
        float3 oc = P - orb;
        float b = dot(oc, R);
        float c = dot(oc, oc) - orbRadius * orbRadius;
        float disc = b * b - c;
        if (disc <= 0.0) { return float3(0.0); }
        float tHit = -b - sqrt(disc);
        if (tHit <= 0.02) { return float3(0.0); }
        float3 hitN = normalize(P + R * tHit - orb);
        float facing = saturate(dot(-R, hitN));
        return orbColor * (intensity * (0.25 + 1.35 * facing) * 0.6);
    }

    // Dense LiDAR variant of the light visibility test: sample the depth map at
    // each step along P -> light (mapped from viewport UV to depth-image UV).
    // Unlike the sparse mesh G-buffer this covers the whole frame smoothly and
    // no longer draws dark self-shadow lines across lit desks/windows.
    static float env_light_visibility_dense(
        float3 P, float3 lightPos, constant EnvUniforms& u,
        texture2d<float> depthMap, sampler s
    ) {
        float4 lightClip = u.viewProjection * float4(lightPos, 1.0);
        if (lightClip.w <= 0.05) { return 1.0; }
        const int steps = 8;
        for (int i = 1; i < steps; i++) {
            float t = float(i) / float(steps);
            float3 samplePos = mix(P, lightPos, t);
            float4 clip = u.viewProjection * float4(samplePos, 1.0);
            if (clip.w <= 0.02) { continue; }
            float2 vuv = float2(clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5);
            if (vuv.x < 0.0 || vuv.x > 1.0 || vuv.y < 0.0 || vuv.y > 1.0) { continue; }
            float2 imgUV = float2(
                dot(u.depthTransformX.xyz, float3(vuv, 1.0)),
                dot(u.depthTransformY.xyz, float3(vuv, 1.0))
            );
            if (imgUV.x < 0.0 || imgUV.x > 1.0 || imgUV.y < 0.0 || imgUV.y > 1.0) { continue; }
            float d = depthMap.sample(s, imgUV).r;
            if (d > 0.08 && d < 6.5) {
                float bias = max(0.05, clip.w * 0.035);
                if (d < clip.w - bias) { return 0.0; }
            }
        }
        return 1.0;
    }

    fragment half4 env_shade_fragment(
        EnvFullscreenOut in [[stage_in]],
        texture2d<float> sourceColor [[texture(0)]],
        texture2d<float> gNormal [[texture(1)]],
        texture2d<float> gPosition [[texture(2)]],
        texture2d<float> gMaterial [[texture(3)]],
        texture2d<float> depthMap [[texture(4)]],
        texture2d<float> overlayMap [[texture(5)]],
        constant EnvUniforms& u [[buffer(1)]]
    ) {
        float2 uv = clamp(in.uv, float2(0.001), float2(0.999));
        float3 source = sourceColor.sample(envLinear, uv).rgb;
        float4 normalData = gNormal.sample(envLinear, uv);
        float4 positionData = gPosition.sample(envLinear, uv);
        float4 materialData = gMaterial.sample(envLinear, uv);
        float3 orb = u.orbPositionRadius.xyz;
        float orbRadius = u.orbPositionRadius.w;
        float3 orbColor = u.orbColorIntensity.rgb;
        float intensity = u.orbColorIntensity.w;
        float3 result = source;

        // Dense LiDAR depth -> world position/normal for lighting. The depth
        // map is in camera-sensor orientation; the inverse display transform
        // maps oriented viewport UV back to depth-image UV. Reconstruct the
        // oriented view position from the projection scales. Derivatives are
        // evaluated unconditionally (uniform control flow) and only consumed
        // when the depth sample is valid.
        float2 depthImgUV = float2(
            dot(u.depthTransformX.xyz, float3(uv, 1.0)),
            dot(u.depthTransformY.xyz, float3(uv, 1.0))
        );
        float rawDepth = depthMap.sample(envDepthSampler, clamp(depthImgUV, float2(0.0), float2(1.0))).r;
        float2 denseNdc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
        float3 denseViewPos = float3(
            denseNdc.x * rawDepth / max(u.params.y, 0.001),
            denseNdc.y * rawDepth / max(u.params.z, 0.001),
            -rawDepth
        );
        float3 denseWorldPos = (u.worldFromView * float4(denseViewPos, 1.0)).xyz;
        float3 denseDPX = dfdx(denseWorldPos);
        float3 denseDPY = dfdy(denseWorldPos);
        float3 denseN = normalize(cross(denseDPX, denseDPY) + float3(0.00001));
        bool denseValid = u.depthParams.x > 0.5
            && depthImgUV.x > 0.0 && depthImgUV.x < 1.0
            && depthImgUV.y > 0.0 && depthImgUV.y < 1.0
            && rawDepth > 0.08 && rawDepth < 6.5;
        if (dot(denseN, u.cameraPosition.xyz - denseWorldPos) < 0.0) { denseN = -denseN; }

        bool hasMesh = positionData.w > 0.5;

        // Optional data visualisation. Depth/normal show the dense LiDAR data
        // when available (the same geometry the lighting uses) and fall back
        // to the frozen mesh G-buffer otherwise. Material shows gloss from the
        // mesh classification (default 0.65 roughness outside the mesh).
        // The render target is sRGB, so debug colours are linearised before
        // output to avoid the washed-out look of raw linear values.
        float debugMode = u.params.w;
        if (debugMode > 0.5) {
            if (debugMode < 1.5) {
                float depth = -1.0;
                if (denseValid) { depth = rawDepth; }
                else if (hasMesh) { depth = -(u.viewMatrix * float4(positionData.xyz, 1.0)).z; }
                if (depth > 0.0) {
                    // Heat map: near = yellow/orange, mid = magenta, far = blue.
                    // Logarithmic so a close-up room (0.3-1 m) still shows
                    // useful colour differences instead of one orange sheet.
                    float t = saturate(log(max(depth, 0.2) / 0.2) / log(20.0));
                    float3 heat = (t < 0.5)
                        ? mix(float3(1.0, 0.85, 0.35), float3(0.95, 0.25, 0.65), t * 2.0)
                        : mix(float3(0.95, 0.25, 0.65), float3(0.15, 0.35, 0.95), t * 2.0 - 1.0);
                    return half4(half3(pow(saturate(heat), float3(2.2))), 1.0h);
                }
                return half4(0.0h, 0.0h, 0.0h, 1.0h);
            }
            if (debugMode < 2.5) {
                float3 debugNormal = float3(0.0);
                bool haveNormal = false;
                if (denseValid) {
                    debugNormal = denseN;
                    haveNormal = true;
                } else if (hasMesh) {
                    debugNormal = normalize(normalData.xyz + float3(0.0001));
                    haveNormal = true;
                }
                if (haveNormal) {
                    // View-space normal map (blue = facing the camera), linearised
                    // so the displayed colours match the usual mid-grey encoding.
                    float3 viewNormal = (u.viewMatrix * float4(debugNormal, 0.0)).xyz;
                    float3 color = saturate(viewNormal * 0.5 + 0.5);
                    return half4(half3(pow(color, float3(2.2))), 1.0h);
                }
                return half4(0.0h, 0.0h, 0.0h, 1.0h);
            }
            float gloss = hasMesh ? (1.0 - clamp(materialData.x, 0.0, 1.0)) : 0.35;
            return half4(half3(pow(clamp(gloss, 0.0, 1.0), 2.2)), 1.0h);
        }

        float reflectionsEnabled = step(0.5, u.lightingParams.x);
        float roughnessScale = u.lightingParams.y;
        float reflectionStrength = u.lightingParams.z;
        float overlayEnabled = step(0.5, u.frameParams.w);

        // Point-light diffuse on scanned surfaces. Live camera pixels are an
        // approximate albedo (no material scan yet). The distance term is
        // clamped for stability; the contact term is a cheap self-shadow of
        // the emissive sphere against the surface it is close to.
        if (hasMesh || denseValid) {
            // Prefer dense LiDAR geometry for shading: it covers the whole
            // scene and has smoother normals than the sparse scan mesh, which
            // removes the hard rectangular lighting patches at mesh borders.
            // Mesh classification still supplies roughness/F0 where present.
            float3 P = denseValid ? denseWorldPos : positionData.xyz;
            float3 N = denseValid ? denseN : normalize(normalData.xyz + float3(0.0001));
            float4 mat = hasMesh ? materialData : float4(0.65, 0.04, 1.0, 0.7);
            float3 L = orb - P;
            float dist = length(L);
            float3 Ldir = L / max(dist, 0.001);
            float NdotL = max(dot(N, Ldir), 0.0);
            float3 V = normalize(u.cameraPosition.xyz - P);
            float NdotV = max(dot(N, V), 0.0);
            float roughness = clamp(mat.x * roughnessScale, 0.06, 0.98);
            float f0 = clamp(mat.y, 0.02, 0.25);
            float diffuseScale = clamp(mat.w, 0.0, 1.0);
            float atten = 1.0 / max(0.35, 0.45 + dist * dist);
            float contact = 1.0 - 0.72 * exp(-dist * dist * 11.0);
            float lightVis = 1.0;
            if (NdotL > 0.001 && denseValid) {
                lightVis = env_light_visibility_dense(P, orb, u, depthMap, envDepthSampler);
            }
            float3 albedo = saturate(source * 0.90 + 0.035);
            result += albedo * orbColor * (intensity * NdotL * atten * contact * lightVis * diffuseScale);

            // GGX point-light specular. Roughness/F0 come from ARKit mesh
            // classification and can be scaled with the UI slider.
            if (reflectionsEnabled > 0.5 && NdotL > 0.001) {
                float3 H = normalize(Ldir + V);
                float NdotH = max(dot(N, H), 0.0);
                float VdotH = max(dot(V, H), 0.0);
                float a = roughness * roughness;
                float a2 = a * a;
                float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
                float D = a2 / (3.14159265 * denom * denom + 1e-5);
                float k = (roughness + 1.0);
                k = k * k / 8.0;
                float G = (NdotL / (NdotL * (1.0 - k) + k + 1e-5))
                        * (NdotV / (NdotV * (1.0 - k) + k + 1e-5));
                float F = f0 + (1.0 - f0) * pow(1.0 - VdotH, 5.0);
                float spec = D * G * F / (4.0 * NdotV * NdotL + 0.001);
                result += orbColor * (intensity * atten * contact * lightVis * NdotL * spec);
            }

            // Dynamic firework lights (warm base, golden column, pale crown):
            // the same diffuse/GGX model as the orb, with dense-depth shadows
            // for each light. No analytic sphere mirror for these lights.
            float3 fwPos[3] = { u.fireworkPos0.xyz, u.fireworkPos1.xyz, u.fireworkPos2.xyz };
            float4 fwCol[3] = { u.fireworkColor0, u.fireworkColor1, u.fireworkColor2 };
            for (int li = 0; li < 3; li++) {
                if (fwCol[li].w <= 0.001) { continue; }
                float3 fwL = fwPos[li] - P;
                float fwDist = length(fwL);
                float3 fwLdir = fwL / max(fwDist, 0.001);
                float fwNdotL = max(dot(N, fwLdir), 0.0);
                if (fwNdotL <= 0.001) { continue; }
                float fwAtten = 1.0 / max(0.35, 0.45 + fwDist * fwDist);
                float fwVis = 1.0;
                if (denseValid) {
                    fwVis = env_light_visibility_dense(P, fwPos[li], u, depthMap, envDepthSampler);
                }
                float3 fwRadiance = fwCol[li].rgb * (fwCol[li].w * fwAtten * fwVis);
                result += albedo * fwRadiance * (fwNdotL * diffuseScale);
                if (reflectionsEnabled > 0.5) {
                    float3 H = normalize(fwLdir + V);
                    float NdotH = max(dot(N, H), 0.0);
                    float VdotH = max(dot(V, H), 0.0);
                    float a = roughness * roughness;
                    float a2 = a * a;
                    float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
                    float D = a2 / (3.14159265 * denom * denom + 1e-5);
                    float k = (roughness + 1.0);
                    k = k * k / 8.0;
                    float G = (fwNdotL / (fwNdotL * (1.0 - k) + k + 1e-5))
                            * (NdotV / (NdotV * (1.0 - k) + k + 1e-5));
                    float F = f0 + (1.0 - f0) * pow(1.0 - VdotH, 5.0);
                    float spec = D * G * F / (4.0 * NdotV * fwNdotL + 0.001);
                    result += fwRadiance * (fwNdotL * spec);
                }
            }

            // Environment reflection (screen-space) + analytic orb mirror.
            float gloss = 1.0 - roughness;
            if (reflectionsEnabled > 0.5 && gloss > 0.4 && NdotV > 0.01) {
                float3 R = reflect(-V, N);
                float3 reflected = float3(0.0);
                if (mat.z > 0.5) {
                    // Non-metal F0 is only ~4%, so boost the (LDR) room image
                    // to keep the screen-space reflection visible on tabletops.
                    reflected = env_ssr(P, R, N, u.viewProjection, u.viewMatrix, gPosition, gNormal, sourceColor, overlayMap, overlayEnabled, envLinear) * 2.4;
                }
                reflected += env_orb_reflection(P, R, orb, orbRadius, orbColor, intensity);
                float fresnel = f0 + (1.0 - f0) * pow(1.0 - NdotV, 5.0);
                result += reflected * (fresnel * gloss * reflectionStrength);
            }
        }

        float4 clip = u.viewProjection * float4(orb, 1.0);
        float orbDepth = clip.w;
        float2 orbNdc = clip.xy / max(clip.w, 0.001);
        float2 orbUv = float2(orbNdc.x * 0.5 + 0.5, 0.5 - orbNdc.y * 0.5);
        bool orbVisible = clip.w > 0.05 && u.params.x > 0.5;
        if (orbVisible) {
            float2 clampedOrbUv = clamp(orbUv, float2(0.001), float2(0.999));
            bool checked = false;
            if (u.depthParams.x > 0.5) {
                float2 orbImgUV = float2(
                    dot(u.depthTransformX.xyz, float3(clampedOrbUv, 1.0)),
                    dot(u.depthTransformY.xyz, float3(clampedOrbUv, 1.0))
                );
                if (orbImgUV.x > 0.0 && orbImgUV.x < 1.0 && orbImgUV.y > 0.0 && orbImgUV.y < 1.0) {
                    float denseOrbDepth = depthMap.sample(envDepthSampler, orbImgUV).r;
                    if (denseOrbDepth > 0.08 && denseOrbDepth < 8.0) {
                        checked = true;
                        if (denseOrbDepth < orbDepth - 0.035) { orbVisible = false; }
                    }
                }
            }
            if (!checked) {
                float4 occluder = gPosition.sample(envLinear, clampedOrbUv);
                if (occluder.w > 0.5) {
                    float occluderViewDepth = -(u.viewMatrix * float4(occluder.xyz, 1.0)).z;
                    if (occluderViewDepth > 0.0 && occluderViewDepth < orbDepth - 0.035) { orbVisible = false; }
                }
            }
        }
        if (orbVisible) {
            float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
            float2 delta = ndc - orbNdc;
            float rx = max(0.0001, orbRadius * u.params.y / max(orbDepth, 0.001));
            float ry = max(0.0001, orbRadius * u.params.z / max(orbDepth, 0.001));
            float rr = length(delta / float2(rx, ry));
            float core = exp(-rr * rr * 5.5);
            float halo = exp(-rr * rr * 0.75) * 0.18;
            // Emissive body: an opaque purple ball instead of a pure additive
            // flare, so it stays violet and readable over bright windows/desks.
            float body = 1.0 - smoothstep(0.74, 1.0, rr);
            float3 ball = orbColor * (0.55 + 0.85 * core);
            result = mix(saturate(result), saturate(ball), body * 0.95);
            result += orbColor * halo * (1.0 - body) * (1.0 - smoothstep(0.02, 1.0, rr * 0.9));
        }
        if (overlayEnabled > 0.5) {
            float4 ov = overlayMap.sample(envLinear, uv);
            float ovA = saturate(ov.a);
            result = result * (1.0 - ovA) + ov.rgb;
        }
        return half4(half3(saturate(result)), 1.0h);
    }

    // MARK: - Procedural firework overlay
    struct FWParticle {
        float3 position;
        float3 velocity;
        float4 color;
        float size;
        float kind;
        float age;
        float life;
    };
    struct FWOut {
        float4 position [[position]];
        float2 uv;
        float4 color;
        float kind;
        float viewDepth;
        float age;
        float life;
    };
    vertex FWOut fw_particle_vertex(
        uint vid [[vertex_id]],
        uint instanceId [[instance_id]],
        const device FWParticle* particles [[buffer(0)]],
        constant EnvUniforms& u [[buffer(1)]]
    ) {
        FWParticle p = particles[instanceId];
        FWOut out;
        float4 clipP = u.viewProjection * float4(p.position, 1.0);
        // Only sparks (0) and embers (2) get a velocity-stretched trail.
        float isStreak = (p.kind < 0.5 || (p.kind > 1.5 && p.kind < 2.5)) ? 1.0 : 0.0;
        float4 clipQ = u.viewProjection * float4(p.position - p.velocity * 0.018 * isStreak, 1.0);
        float aspect = max(u.frameParams.z, 0.01);
        float2 ndcP = clipP.xy / max(clipP.w, 0.001);
        float2 ndcQ = clipQ.xy / max(clipQ.w, 0.001);
        float2 d = (ndcP - ndcQ) * float2(aspect, 1.0);
        float len = length(d);
        // Spark/ember quads are widened 2.2x so the fragment shader has room
        // for a soft bloom-like halo around the thin saturated core.
        float widthScale = isStreak > 0.5 ? 2.2 : 1.0;
        float halfW = max(0.00015, p.size * u.params.z / max(clipP.w, 0.001) * widthScale);
        float2 dir = len > 0.0001 ? d / len : float2(1.0, 0.0);
        float2 perp = float2(-dir.y, dir.x);
        const float2 corners[6] = {
            float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0),
            float2(-1.0, 1.0), float2(1.0, -1.0), float2(1.0, 1.0)
        };
        float2 corner = corners[vid % 6];
        float2 centerA = ndcP * float2(aspect, 1.0);
        float2 posA = centerA - dir * (len * 0.5)
                    + dir * (corner.x * (len * 0.5 + halfW))
                    + perp * (corner.y * halfW);
        float2 posNdc = posA * float2(1.0 / aspect, 1.0);
        out.position = float4(posNdc * clipP.w, clipP.z, clipP.w);
        out.uv = corner;
        out.color = p.color;
        out.kind = p.kind;
        out.viewDepth = clipP.w;
        out.age = p.age;
        out.life = p.life;
        return out;
    }
    fragment half4 fw_particle_fragment(
        FWOut in [[stage_in]],
        texture2d<float> depthMap [[texture(0)]],
        constant EnvUniforms& u [[buffer(1)]]
    ) {
        float kind = in.kind;
        float2 uv = in.uv;
        float t = saturate(in.age / max(in.life, 0.001));
        float fade = pow(max(1.0 - t, 0.0), 0.7);
        float3 rgb;
        float alpha;
        if (kind < 0.5 || (kind > 1.5 && kind < 2.5)) {
            // Spark / ember: thin bright core + soft halo, tapered at both
            // ends; glitter twinkles with age.
            float core = exp(-(uv.x * uv.x * 4.0 + uv.y * uv.y * 26.0));
            float halo = exp(-(uv.x * uv.x * 1.1 + uv.y * uv.y * 2.6)) * 0.10;
            float ends = 1.0 - smoothstep(0.75, 1.0, abs(uv.x));
            float twinkle = 0.7 + 0.3 * sin(in.age * 55.0 + in.color.r * 40.0 + in.color.b * 17.0);
            float shape = (core + halo) * ends * fade * twinkle;
            rgb = in.color.rgb * (in.color.w * shape);
            // Sparks cool from white/gold to orange as they die.
            float cool = smoothstep(0.35, 1.0, t);
            rgb *= mix(float3(1.0), float3(1.0, 0.66, 0.36), cool);
            alpha = saturate((core + halo * 0.7) * ends * fade * 0.85);
        } else if (kind < 1.5) {
            // Smoke puff: soft, slightly lumpy disc.
            float r = length(uv);
            float fall = exp(-r * r * 3.2) * (1.0 - smoothstep(0.72, 1.0, r));
            float n = 0.72 + 0.28 * sin(uv.x * 7.3 + in.age * 1.7 + 1.7) * sin(uv.y * 6.1 + 2.3);
            float a = saturate(fall * in.color.w * fade * n);
            // Fresh smoke is lit warm by the firework; older smoke turns grey.
            float3 smokeColor = mix(float3(1.0, 0.78, 0.55), in.color.rgb, saturate(in.age * 2.0));
            rgb = smokeColor * a;
            alpha = a;
        } else if (kind < 3.5) {
            // Ground marker: glowing ring + centre dot.
            float r = length(uv);
            float ring = smoothstep(0.95, 0.86, r) * (1.0 - smoothstep(0.70, 0.80, r));
            float dotc = exp(-r * r * 18.0);
            float a = saturate(ring * 0.85 + dotc);
            rgb = in.color.rgb * (in.color.w * a);
            alpha = a;
        } else {
            // Base glow / ignition flash: soft warm halo.
            float r = length(uv);
            float fall = exp(-r * r * 4.0) * (1.0 - smoothstep(0.75, 1.0, r));
            float a = saturate(fall * in.color.w * fade);
            rgb = in.color.rgb * a;
            alpha = a * 0.8;
        }
        // Real objects occlude sparks/embers/smoke via the dense LiDAR depth.
        if (u.depthParams.x > 0.5 && kind < 2.5) {
            float2 screenUV = in.position.xy / max(u.frameParams.xy, float2(1.0));
            float2 imgUV = float2(
                dot(u.depthTransformX.xyz, float3(screenUV, 1.0)),
                dot(u.depthTransformY.xyz, float3(screenUV, 1.0))
            );
            float d = depthMap.sample(envDepthSampler, clamp(imgUV, float2(0.0), float2(1.0))).r;
            if (d > 0.08 && d < 8.0 && in.viewDepth > d + 0.03) { discard_fragment(); }
        }
        return half4(half3(rgb), alpha);
    }

    // Planar mirror of the firework across the launch surface (floor/table).
    // Same particle buffer as fw_particle_vertex, with Y reflected around
    // mirrorParams.y and velocity.y flipped. Only sparks/embers and soft glows
    // are mirrored; smoke, marker and ignition flash are skipped.
    vertex FWOut fw_mirror_vertex(
        uint vid [[vertex_id]],
        uint instanceId [[instance_id]],
        const device FWParticle* particles [[buffer(0)]],
        constant EnvUniforms& u [[buffer(1)]]
    ) {
        FWParticle p = particles[instanceId];
        float3 pos = p.position;
        pos.y = 2.0 * u.mirrorParams.y - pos.y;
        float3 vel = p.velocity;
        vel.y = -vel.y;
        FWOut out;
        float4 clipP = u.viewProjection * float4(pos, 1.0);
        float isStreak = (p.kind < 0.5 || (p.kind > 1.5 && p.kind < 2.5)) ? 1.0 : 0.0;
        float4 clipQ = u.viewProjection * float4(pos - vel * 0.020 * isStreak, 1.0);
        float aspect = max(u.frameParams.z, 0.01);
        float2 ndcP = clipP.xy / max(clipP.w, 0.001);
        float2 ndcQ = clipQ.xy / max(clipQ.w, 0.001);
        float2 d = (ndcP - ndcQ) * float2(aspect, 1.0);
        float len = length(d);
        float widthScale = isStreak > 0.5 ? 2.6 : 1.0;
        // Slightly wider than the real spark: a rough/wet floor blurs the
        // reflected streak instead of producing a perfect mirror image.
        float halfW = max(0.00015, p.size * u.params.z / max(clipP.w, 0.001) * widthScale * 2.4);
        float2 dir = len > 0.0001 ? d / len : float2(1.0, 0.0);
        float2 perp = float2(-dir.y, dir.x);
        const float2 corners[6] = {
            float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0),
            float2(-1.0, 1.0), float2(1.0, -1.0), float2(1.0, 1.0)
        };
        float2 corner = corners[vid % 6];
        float2 centerA = ndcP * float2(aspect, 1.0);
        float2 posA = centerA - dir * (len * 0.5)
                    + dir * (corner.x * (len * 0.5 + halfW))
                    + perp * (corner.y * halfW);
        float2 posNdc = posA * float2(1.0 / aspect, 1.0);
        out.position = float4(posNdc * clipP.w, clipP.z, clipP.w);
        out.uv = corner;
        out.color = p.color;
        out.kind = p.kind;
        out.viewDepth = clipP.w;
        out.age = p.age;
        out.life = p.life;
        return out;
    }
    fragment half4 fw_mirror_fragment(
        FWOut in [[stage_in]],
        texture2d<float> depthMap [[texture(0)]],
        texture2d<float> gMaterial [[texture(1)]],
        texture2d<float> gPosition [[texture(2)]],
        constant EnvUniforms& u [[buffer(1)]]
    ) {
        if (u.depthParams.x < 0.5 || u.mirrorParams.x < 0.5) { return half4(0.0h); }
        float kind = in.kind;
        bool isSpark = kind < 0.5 || (kind > 1.5 && kind < 2.5);
        bool isGlow = kind > 3.5 && kind < 4.5;
        if (!isSpark && !isGlow) { return half4(0.0h); }
        float2 screenUV = clamp(in.position.xy / max(u.frameParams.xy, float2(1.0)), float2(0.0), float2(1.0));
        float3 worldPos = float3(0.0);
        float surfaceDistance = 0.0;
        bool haveSurface = false;
        if (u.depthParams.x > 0.5) {
            float2 imgUV = float2(
                dot(u.depthTransformX.xyz, float3(screenUV, 1.0)),
                dot(u.depthTransformY.xyz, float3(screenUV, 1.0))
            );
            float d = depthMap.sample(envDepthSampler, clamp(imgUV, float2(0.0), float2(1.0))).r;
            if (d > 0.08 && d < 8.0) {
                float2 ndc = float2(screenUV.x * 2.0 - 1.0, 1.0 - screenUV.y * 2.0);
                float3 viewPos = float3(
                    ndc.x * d / max(u.params.y, 0.001),
                    ndc.y * d / max(u.params.z, 0.001),
                    -d
                );
                worldPos = (u.worldFromView * float4(viewPos, 1.0)).xyz;
                surfaceDistance = d;
                haveSurface = true;
            }
        }
        if (!haveSurface) {
            float4 gp = gPosition.sample(envLinear, screenUV);
            if (gp.w > 0.5) {
                worldPos = gp.xyz;
                surfaceDistance = length(u.cameraPosition.xyz - worldPos);
                haveSurface = true;
            }
        }
        if (!haveSurface) { return half4(0.0h); }
        // Only reflect on real pixels that sit on the horizontal placement plane.
        if (abs(worldPos.y - u.mirrorParams.y) > 0.05 + 0.02 * surfaceDistance) {
            return half4(0.0h);
        }
        float4 mat = gMaterial.sample(envLinear, screenUV);
        bool hasMaterial = mat.w > 0.05;
        float rough = hasMaterial ? clamp(mat.x, 0.05, 1.0) : 0.60;
        float f0 = hasMaterial ? clamp(mat.y, 0.02, 0.25) : 0.04;
        // View-angle Fresnel for a horizontal surface (normal = up): reflections
        // are strong at grazing angles and subtle when looking straight down.
        float3 V = normalize(u.cameraPosition.xyz - worldPos);
        float NdotV = saturate(V.y);
        float fresnel = f0 + (1.0 - f0) * pow(1.0 - NdotV, 5.0);
        // Material-dependent reflection: rough surfaces reflect less and blur
        // more (e.g. carpet/wood vs polished tile/marble), sharp surfaces more.
        float glossWeight = pow(1.0 - rough, 1.4);
        float strength = saturate(fresnel * glossWeight * 1.6 * u.mirrorParams.z);
        float blur = mix(0.62, 1.9, rough);
        float2 uv = in.uv / blur;
        float t = saturate(in.age / max(in.life, 0.001));
        float fade = pow(max(1.0 - t, 0.0), 0.7);
        float3 rgb;
        float alpha;
        if (isSpark) {
            float core = exp(-(uv.x * uv.x * 3.2 + uv.y * uv.y * 14.0));
            float halo = exp(-(uv.x * uv.x * 0.9 + uv.y * uv.y * 1.8)) * 0.14;
            float ends = 1.0 - smoothstep(0.75, 1.0, abs(uv.x));
            float twinkle = 0.7 + 0.3 * sin(in.age * 55.0 + in.color.r * 40.0 + in.color.b * 17.0);
            float shape = (core + halo) * ends * fade * twinkle;
            rgb = in.color.rgb * (in.color.w * shape);
            float cool = smoothstep(0.35, 1.0, t);
            rgb *= mix(float3(1.0), float3(1.0, 0.66, 0.36), cool);
            alpha = saturate((core + halo * 0.7) * ends * fade * 0.8);
        } else {
            float r = length(uv);
            float fall = exp(-r * r * 3.6) * (1.0 - smoothstep(0.72, 1.0, r));
            float a = saturate(fall * in.color.w * 0.5);
            rgb = in.color.rgb * a;
            alpha = a;
        }
        rgb *= strength;
        alpha *= strength;
        return half4(half3(rgb), alpha);
    }
    """
}

/// Half-resolution scan-mesh G-buffer + full-resolution point-light pass.
final class EnvironmentLightingCore {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let meshPipeline: MTLRenderPipelineState
    private let shadeVertexFunction: MTLFunction
    private let shadeFragmentFunction: MTLFunction
    private var shadePipelines: [UInt: MTLRenderPipelineState] = [:]
    private let fireworkPipeline: MTLRenderPipelineState
    private let fireworkMirrorPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var gNormal: MTLTexture?
    private var gPosition: MTLTexture?
    private var gMaterial: MTLTexture?
    private var gDepth: MTLTexture?
    private var gSize = (width: 0, height: 0)
    private var overlayTexture: MTLTexture?
    private var overlaySize = (width: 0, height: 0)

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw SplatRenderError.noQueue }
        self.queue = queue
        let library = try device.makeLibrary(source: EnvironmentLightShaderSource.metal, options: nil)
        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw SplatRenderError.missingFunction(name) }
            return f
        }
        let meshDescriptor = MTLRenderPipelineDescriptor()
        meshDescriptor.vertexFunction = try function("env_mesh_vertex")
        meshDescriptor.fragmentFunction = try function("env_mesh_fragment")
        meshDescriptor.colorAttachments[0].pixelFormat = .rgba16Float
        meshDescriptor.colorAttachments[1].pixelFormat = .rgba16Float
        meshDescriptor.colorAttachments[2].pixelFormat = .rgba16Float
        meshDescriptor.depthAttachmentPixelFormat = .depth32Float
        meshPipeline = try device.makeRenderPipelineState(descriptor: meshDescriptor)
        shadeVertexFunction = try function("env_fullscreen_vertex")
        shadeFragmentFunction = try function("env_shade_fragment")
        let fireworkDescriptor = MTLRenderPipelineDescriptor()
        fireworkDescriptor.vertexFunction = try function("fw_particle_vertex")
        fireworkDescriptor.fragmentFunction = try function("fw_particle_fragment")
        fireworkDescriptor.colorAttachments[0].pixelFormat = .rgba16Float
        fireworkDescriptor.colorAttachments[0].isBlendingEnabled = true
        fireworkDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        fireworkDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        fireworkDescriptor.colorAttachments[0].rgbBlendOperation = .add
        fireworkDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        fireworkDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        fireworkDescriptor.colorAttachments[0].alphaBlendOperation = .add
        fireworkPipeline = try device.makeRenderPipelineState(descriptor: fireworkDescriptor)
        let mirrorDescriptor = MTLRenderPipelineDescriptor()
        mirrorDescriptor.vertexFunction = try function("fw_mirror_vertex")
        mirrorDescriptor.fragmentFunction = try function("fw_mirror_fragment")
        mirrorDescriptor.colorAttachments[0].pixelFormat = .rgba16Float
        mirrorDescriptor.colorAttachments[0].isBlendingEnabled = true
        mirrorDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        mirrorDescriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        mirrorDescriptor.colorAttachments[0].rgbBlendOperation = .add
        mirrorDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        mirrorDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        mirrorDescriptor.colorAttachments[0].alphaBlendOperation = .add
        fireworkMirrorPipeline = try device.makeRenderPipelineState(descriptor: mirrorDescriptor)
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        depthState = try {
            guard let state = device.makeDepthStencilState(descriptor: depthDescriptor) else {
                throw SplatRenderError.texture
            }
            return state
        }()
    }

    func encode(
        commandBuffer: MTLCommandBuffer,
        sourceColor: MTLTexture,
        targetColor: MTLTexture,
        mesh: EnvironmentLightingMeshBuffers,
        uniforms: EnvironmentLightUniforms,
        depthTexture: MTLTexture?,
        overlay: FireworkOverlayBuffers?,
        gbufferScale: CGFloat = 0.5
    ) throws {
        let width = targetColor.width, height = targetColor.height
        guard width > 1, height > 1 else { return }
        let gw = max(2, Int((Double(width) * gbufferScale).rounded()))
        let gh = max(2, Int((Double(height) * gbufferScale).rounded()))
        if gSize.width != gw || gSize.height != gh || gNormal == nil || gPosition == nil || gMaterial == nil || gDepth == nil {
            guard let normal = makeColorTarget(width: gw, height: gh),
                  let position = makeColorTarget(width: gw, height: gh),
                  let material = makeColorTarget(width: gw, height: gh) else { throw SplatRenderError.texture }
            let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float, width: gw, height: gh, mipmapped: false
            )
            depthDescriptor.usage = [.renderTarget]
            depthDescriptor.storageMode = .private
            guard let depth = device.makeTexture(descriptor: depthDescriptor) else { throw SplatRenderError.texture }
            gNormal = normal; gPosition = position; gMaterial = material; gDepth = depth; gSize = (gw, gh)
        }
        guard let gNormal, let gPosition, let gMaterial, let gDepth else { throw SplatRenderError.texture }
        var mutableUniforms = uniforms
        let overlaySmoke = overlay?.smokeCount ?? 0
        let overlayOther = overlay?.otherCount ?? 0
        let overlayActive = (overlay?.enabled ?? false) && (overlaySmoke + overlayOther) > 0
        if overlayActive {
            if overlayTexture == nil || overlaySize.width != width || overlaySize.height != height {
                overlayTexture = makeColorTarget(width: width, height: height)
                overlaySize = (width, height)
            }
        }
        mutableUniforms.frameParams = SIMD4<Float>(
            Float(width), Float(height), Float(width) / Float(height), overlayActive ? 1 : 0
        )
        let meshPass = MTLRenderPassDescriptor()
        meshPass.colorAttachments[0].texture = gNormal
        meshPass.colorAttachments[0].loadAction = .clear
        meshPass.colorAttachments[0].storeAction = .store
        meshPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        meshPass.colorAttachments[1].texture = gPosition
        meshPass.colorAttachments[1].loadAction = .clear
        meshPass.colorAttachments[1].storeAction = .store
        meshPass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        meshPass.colorAttachments[2].texture = gMaterial
        meshPass.colorAttachments[2].loadAction = .clear
        meshPass.colorAttachments[2].storeAction = .store
        meshPass.colorAttachments[2].clearColor = MTLClearColor(red: 0.65, green: 0.04, blue: 0, alpha: 0)
        meshPass.depthAttachment.texture = gDepth
        meshPass.depthAttachment.loadAction = .clear
        meshPass.depthAttachment.clearDepth = 1.0
        meshPass.depthAttachment.storeAction = .dontCare
        guard let meshEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: meshPass) else { return }
        meshEncoder.setRenderPipelineState(meshPipeline)
        meshEncoder.setDepthStencilState(depthState)
        meshEncoder.setVertexBuffer(mesh.positions, offset: 0, index: 0)
        meshEncoder.setVertexBuffer(mesh.normals, offset: 0, index: 1)
        meshEncoder.setVertexBuffer(mesh.materials, offset: 0, index: 2)
        meshEncoder.setVertexBytes(&mutableUniforms, length: MemoryLayout<EnvironmentLightUniforms>.stride, index: 3)
        meshEncoder.drawIndexedPrimitives(
            type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
            indexBuffer: mesh.indices, indexBufferOffset: 0
        )
        meshEncoder.endEncoding()

        if overlayActive, let overlay, let overlayTexture {
            let overlayPass = MTLRenderPassDescriptor()
            overlayPass.colorAttachments[0].texture = overlayTexture
            overlayPass.colorAttachments[0].loadAction = .clear
            overlayPass.colorAttachments[0].storeAction = .store
            overlayPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let overlayEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: overlayPass) else { return }
            overlayEncoder.setRenderPipelineState(fireworkPipeline)
            overlayEncoder.setVertexBuffer(overlay.particleBuffer, offset: 0, index: 0)
            overlayEncoder.setVertexBytes(&mutableUniforms, length: MemoryLayout<EnvironmentLightUniforms>.stride, index: 1)
            overlayEncoder.setFragmentTexture(depthTexture ?? gPosition, index: 0)
            overlayEncoder.setFragmentTexture(gMaterial, index: 1)
            overlayEncoder.setFragmentTexture(gPosition, index: 2)
            overlayEncoder.setFragmentBytes(&mutableUniforms, length: MemoryLayout<EnvironmentLightUniforms>.stride, index: 1)
            if overlaySmoke > 0 {
                overlayEncoder.drawPrimitives(
                    type: .triangle, vertexStart: 0, vertexCount: 6,
                    instanceCount: overlaySmoke, baseInstance: 0
                )
            }
            // Planar mirror of the firework across the placement surface (floor
            // or table). Rendered between smoke and the real sparks, masked to
            // pixels whose real surface lies on that horizontal plane, and
            // modulated by the mesh-classification gloss.
            if overlayOther > 0, mutableUniforms.mirrorParams.x > 0.5 {
                overlayEncoder.setRenderPipelineState(fireworkMirrorPipeline)
                overlayEncoder.drawPrimitives(
                    type: .triangle, vertexStart: 0, vertexCount: 6,
                    instanceCount: overlayOther, baseInstance: overlaySmoke
                )
                overlayEncoder.setRenderPipelineState(fireworkPipeline)
            }
            if overlayOther > 0 {
                overlayEncoder.drawPrimitives(
                    type: .triangle, vertexStart: 0, vertexCount: 6,
                    instanceCount: overlayOther, baseInstance: overlaySmoke
                )
            }
            overlayEncoder.endEncoding()
        }

        let shadePass = MTLRenderPassDescriptor()
        shadePass.colorAttachments[0].texture = targetColor
        shadePass.colorAttachments[0].loadAction = .clear
        shadePass.colorAttachments[0].storeAction = .store
        shadePass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        let shadePipeline = try shadePipeline(for: targetColor.pixelFormat)
        guard let shadeEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: shadePass) else { return }
        shadeEncoder.setRenderPipelineState(shadePipeline)
        shadeEncoder.setFragmentTexture(sourceColor, index: 0)
        shadeEncoder.setFragmentTexture(gNormal, index: 1)
        shadeEncoder.setFragmentTexture(gPosition, index: 2)
        shadeEncoder.setFragmentTexture(gMaterial, index: 3)
        // When no dense depth is available the flag in depthParams disables it;
        // still bind a valid float texture so argument validation is happy.
        shadeEncoder.setFragmentTexture(depthTexture ?? gPosition, index: 4)
        shadeEncoder.setFragmentTexture(overlayActive ? overlayTexture : gPosition, index: 5)
        shadeEncoder.setFragmentBytes(&mutableUniforms, length: MemoryLayout<EnvironmentLightUniforms>.stride, index: 1)
        shadeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        shadeEncoder.endEncoding()
    }

    private func shadePipeline(for format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        if let cached = shadePipelines[format.rawValue] { return cached }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = shadeVertexFunction
        descriptor.fragmentFunction = shadeFragmentFunction
        descriptor.colorAttachments[0].pixelFormat = format
        let state = try device.makeRenderPipelineState(descriptor: descriptor)
        shadePipelines[format.rawValue] = state
        return state
    }

    private func makeColorTarget(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }
}

/// Bridges ARView's post-process callback to EnvLightingCore without touching
/// main-actor state from the render callback.
final class EnvironmentLightingBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var core: EnvironmentLightingCore?
    private var mesh: EnvironmentLightingMeshBuffers?
    private var denseDepthTexture: MTLTexture?
    private var fireworkOverlay: FireworkOverlayBuffers?
    private var uniforms = EnvironmentLightUniforms(
        viewProjection: matrix_identity_float4x4,
        viewMatrix: matrix_identity_float4x4,
        worldFromView: matrix_identity_float4x4,
        cameraPosition: .zero, orbPositionRadius: .zero,
        orbColorIntensity: .zero, params: .zero, lightingParams: .zero,
        depthTransformX: .zero, depthTransformY: .zero, depthParams: .zero
    )
    private var completedFrames = 0
    private var fpsWindowStart: CFTimeInterval = 0
    private var fpsValue = 0.0
    private var gpuEMA = 0.0
    private var cpuEMA = 0.0
    private var renderError: String?

    func attach(core: EnvironmentLightingCore?) {
        lock.lock(); self.core = core; renderError = nil; lock.unlock()
    }
    func setMesh(_ mesh: EnvironmentLightingMeshBuffers?) {
        lock.lock(); self.mesh = mesh; lock.unlock()
    }
    func setDepthTexture(_ texture: MTLTexture?) {
        lock.lock(); self.denseDepthTexture = texture; lock.unlock()
    }
    func setFirework(_ overlay: FireworkOverlayBuffers?) {
        lock.lock(); self.fireworkOverlay = overlay; lock.unlock()
    }
    func update(_ uniforms: EnvironmentLightUniforms) {
        lock.lock(); self.uniforms = uniforms; lock.unlock()
    }
    func resetStats() {
        lock.lock(); completedFrames = 0; fpsWindowStart = 0; fpsValue = 0; gpuEMA = 0; cpuEMA = 0; lock.unlock()
    }
    func snapshot() -> (fps: Double, gpuMs: Double, cpuMs: Double, error: String?) {
        lock.lock(); defer { lock.unlock() }
        return (fpsValue, gpuEMA, cpuEMA, renderError)
    }

    func render(context: ARView.PostProcessContext) {
        lock.lock()
        guard let core, let mesh else { lock.unlock(); return }
        let uniforms = self.uniforms
        let depthTexture = self.denseDepthTexture
        let fireworkOverlay = self.fireworkOverlay
        lock.unlock()
        let start = CACurrentMediaTime()
        let outputTexture: MTLTexture
        if context.device.supportsFamily(.apple2) {
            outputTexture = context.targetColorTexture
        } else if let fallback = context.targetColorTexture.makeTextureView(pixelFormat: .bgra8Unorm) {
            outputTexture = fallback
        } else { return }
        do {
            try core.encode(
                commandBuffer: context.commandBuffer,
                sourceColor: context.sourceColorTexture,
                targetColor: outputTexture,
                mesh: mesh, uniforms: uniforms, depthTexture: depthTexture,
                overlay: fireworkOverlay,
                gbufferScale: 0.75
            )
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lock.lock(); renderError = message; lock.unlock()
            return
        }
        let cpuMs = (CACurrentMediaTime() - start) * 1000
        context.commandBuffer.addCompletedHandler { [weak self] buffer in
            let gpu = max(0, buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            self?.finish(gpuMs: gpu, cpuMs: cpuMs)
        }
    }
    private func finish(gpuMs: Double, cpuMs: Double) {
        let now = CACurrentMediaTime()
        lock.lock()
        cpuEMA = cpuEMA == 0 ? cpuMs : cpuEMA * 0.85 + cpuMs * 0.15
        if gpuMs.isFinite, gpuMs >= 0 { gpuEMA = gpuEMA == 0 ? gpuMs : gpuEMA * 0.85 + gpuMs * 0.15 }
        completedFrames += 1
        if fpsWindowStart == 0 { fpsWindowStart = now }
        let elapsed = now - fpsWindowStart
        if elapsed >= 0.5 { fpsValue = Double(completedFrames) / elapsed; completedFrames = 0; fpsWindowStart = now }
        lock.unlock()
    }
}
