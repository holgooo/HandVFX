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
    var cameraPosition: SIMD4<Float>
    var orbPositionRadius: SIMD4<Float>
    var orbColorIntensity: SIMD4<Float>
    var params: SIMD4<Float> // x active, y projection xx, z projection yy, w debug mode (0 off, 1 depth, 2 normal)
}

struct EnvironmentLightingMeshBuffers {
    let positions: MTLBuffer
    let normals: MTLBuffer
    let indices: MTLBuffer
    let indexCount: Int
}

enum EnvironmentLightShaderSource {
    static let metal = """
    #include <metal_stdlib>
    using namespace metal;
    struct EnvUniforms {
        float4x4 viewProjection;
        float4x4 viewMatrix;
        float4 cameraPosition;
        float4 orbPositionRadius;
        float4 orbColorIntensity;
        float4 params;
    };
    struct EnvMeshOut {
        float4 position [[position]];
        float3 worldNormal;
        float3 worldPosition;
    };
    struct EnvGBufferOut {
        float4 normal [[color(0)]];
        float4 position [[color(1)]];
    };
    vertex EnvMeshOut env_mesh_vertex(
        uint vid [[vertex_id]],
        const device float3* positions [[buffer(0)]],
        const device float3* normals [[buffer(1)]],
        constant EnvUniforms& u [[buffer(2)]]
    ) {
        float3 p = positions[vid];
        EnvMeshOut out;
        out.position = u.viewProjection * float4(p, 1.0);
        out.worldNormal = normals[vid];
        out.worldPosition = p;
        return out;
    }
    fragment EnvGBufferOut env_mesh_fragment(EnvMeshOut in [[stage_in]]) {
        EnvGBufferOut out;
        out.normal = float4(normalize(in.worldNormal + float3(0.0001)), 1.0);
        out.position = float4(in.worldPosition, 1.0);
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
    fragment half4 env_shade_fragment(
        EnvFullscreenOut in [[stage_in]],
        texture2d<float> sourceColor [[texture(0)]],
        texture2d<float> gNormal [[texture(1)]],
        texture2d<float> gPosition [[texture(2)]],
        constant EnvUniforms& u [[buffer(1)]]
    ) {
        float2 uv = clamp(in.uv, float2(0.001), float2(0.999));
        float3 source = sourceColor.sample(envLinear, uv).rgb;
        float4 normalData = gNormal.sample(envLinear, uv);
        float4 positionData = gPosition.sample(envLinear, uv);
        float3 orb = u.orbPositionRadius.xyz;
        float orbRadius = u.orbPositionRadius.w;
        float3 orbColor = u.orbColorIntensity.rgb;
        float intensity = u.orbColorIntensity.w;
        float3 result = source;

        // Optional G-buffer visualisation for verifying orientation/coverage.
        // 1 = view-space depth (near white, far dark), 2 = world normal.
        float debugMode = u.params.w;
        if (debugMode > 0.5) {
            if (positionData.w > 0.5) {
                if (debugMode < 1.5) {
                    float viewDepth = -(u.viewMatrix * float4(positionData.xyz, 1.0)).z;
                    float d = saturate(1.0 - (viewDepth - 0.2) / 4.8);
                    return half4(half3(d), 1.0h);
                }
                float3 debugNormal = normalize(normalData.xyz + float3(0.0001));
                return half4(half3(debugNormal * 0.5 + 0.5), 1.0h);
            }
            return half4(0.0h, 0.0h, 0.0h, 1.0h);
        }

        // Point-light diffuse on scanned surfaces. Live camera pixels are an
        // approximate albedo (no material scan yet). The distance term is
        // clamped for stability; the contact term is a cheap self-shadow of
        // the emissive sphere against the surface it is close to.
        if (positionData.w > 0.5) {
            float3 P = positionData.xyz;
            float3 N = normalize(normalData.xyz + float3(0.0001));
            float3 L = orb - P;
            float dist = length(L);
            float NdotL = max(dot(N, L / max(dist, 0.001)), 0.0);
            float atten = 1.0 / max(0.35, 0.45 + dist * dist);
            float contact = 1.0 - 0.72 * exp(-dist * dist * 11.0);
            float3 albedo = saturate(source * 0.90 + 0.035);
            result += albedo * orbColor * (intensity * NdotL * atten * contact);
        }

        float4 clip = u.viewProjection * float4(orb, 1.0);
        float orbDepth = clip.w;
        float2 orbNdc = clip.xy / max(clip.w, 0.001);
        float2 orbUv = float2(orbNdc.x * 0.5 + 0.5, 0.5 - orbNdc.y * 0.5);
        bool orbVisible = clip.w > 0.05 && u.params.x > 0.5;
        if (orbVisible) {
            float4 occluder = gPosition.sample(envLinear, clamp(orbUv, float2(0.001), float2(0.999)));
            if (occluder.w > 0.5) {
                float occluderViewDepth = -(u.viewMatrix * float4(occluder.xyz, 1.0)).z;
                if (occluderViewDepth > 0.0 && occluderViewDepth < orbDepth - 0.035) { orbVisible = false; }
            }
        }
        if (orbVisible) {
            float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
            float2 delta = ndc - orbNdc;
            float rx = max(0.0001, orbRadius * u.params.y / max(orbDepth, 0.001));
            float ry = max(0.0001, orbRadius * u.params.z / max(orbDepth, 0.001));
            float rr = length(delta / float2(rx, ry));
            float core = exp(-rr * rr * 5.5);
            float halo = exp(-rr * rr * 0.75) * 0.28;
            result += orbColor * (core * 2.2 + halo) * smoothstep(1.0, 0.02, rr * 0.9);
        }
        return half4(half3(saturate(result)), 1.0h);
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
    private let depthState: MTLDepthStencilState
    private var gNormal: MTLTexture?
    private var gPosition: MTLTexture?
    private var gDepth: MTLTexture?
    private var gSize = (width: 0, height: 0)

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
        meshDescriptor.depthAttachmentPixelFormat = .depth32Float
        meshPipeline = try device.makeRenderPipelineState(descriptor: meshDescriptor)
        shadeVertexFunction = try function("env_fullscreen_vertex")
        shadeFragmentFunction = try function("env_shade_fragment")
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
        gbufferScale: CGFloat = 0.5
    ) throws {
        let width = targetColor.width, height = targetColor.height
        guard width > 1, height > 1 else { return }
        let gw = max(2, Int((Double(width) * gbufferScale).rounded()))
        let gh = max(2, Int((Double(height) * gbufferScale).rounded()))
        if gSize.width != gw || gSize.height != gh || gNormal == nil || gPosition == nil || gDepth == nil {
            guard let normal = makeColorTarget(width: gw, height: gh),
                  let position = makeColorTarget(width: gw, height: gh) else { throw SplatRenderError.texture }
            let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float, width: gw, height: gh, mipmapped: false
            )
            depthDescriptor.usage = [.renderTarget]
            depthDescriptor.storageMode = .private
            guard let depth = device.makeTexture(descriptor: depthDescriptor) else { throw SplatRenderError.texture }
            gNormal = normal; gPosition = position; gDepth = depth; gSize = (gw, gh)
        }
        guard let gNormal, let gPosition, let gDepth else { throw SplatRenderError.texture }
        var mutableUniforms = uniforms
        let meshPass = MTLRenderPassDescriptor()
        meshPass.colorAttachments[0].texture = gNormal
        meshPass.colorAttachments[0].loadAction = .clear
        meshPass.colorAttachments[0].storeAction = .store
        meshPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        meshPass.colorAttachments[1].texture = gPosition
        meshPass.colorAttachments[1].loadAction = .clear
        meshPass.colorAttachments[1].storeAction = .store
        meshPass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        meshPass.depthAttachment.texture = gDepth
        meshPass.depthAttachment.loadAction = .clear
        meshPass.depthAttachment.clearDepth = 1.0
        meshPass.depthAttachment.storeAction = .dontCare
        guard let meshEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: meshPass) else { return }
        meshEncoder.setRenderPipelineState(meshPipeline)
        meshEncoder.setDepthStencilState(depthState)
        meshEncoder.setVertexBuffer(mesh.positions, offset: 0, index: 0)
        meshEncoder.setVertexBuffer(mesh.normals, offset: 0, index: 1)
        meshEncoder.setVertexBytes(&mutableUniforms, length: MemoryLayout<EnvironmentLightUniforms>.stride, index: 2)
        meshEncoder.drawIndexedPrimitives(
            type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
            indexBuffer: mesh.indices, indexBufferOffset: 0
        )
        meshEncoder.endEncoding()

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
    private var uniforms = EnvironmentLightUniforms(
        viewProjection: matrix_identity_float4x4,
        viewMatrix: matrix_identity_float4x4,
        cameraPosition: .zero, orbPositionRadius: .zero,
        orbColorIntensity: .zero, params: .zero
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
                mesh: mesh, uniforms: uniforms, gbufferScale: 0.5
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
