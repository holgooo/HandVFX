import Foundation
import Metal
import CoreVideo
import simd

struct HollowShaderUniforms {
    var timing = SIMD4<Float>()
    var left = SIMD4<Float>()
    var right = SIMD4<Float>()
    var purple = SIMD4<Float>()
    var gather = SIMD4<Float>()
    var trail = SIMD4<Float>()
    var feedback = SIMD4<Float>()
    var post = SIMD4<Float>()
    var color = SIMD4<Float>()
    var params = SIMD4<Float>()
    var view = SIMD4<Float>()
}

private struct HPBlurUniforms {
    var texel = SIMD4<Float>()
}

private struct HPParticleGPU {
    var position: SIMD2<Float>
    var size: Float
    var alpha: Float
    var color: SIMD4<Float>
}

/// Dedicated real-time renderer for the native built-in 虚式·茈.
/// Camera -> rgba16Float energy scene -> additive instanced particles ->
/// half-resolution Gaussian bloom -> ACES-like shoulder/gamma -> BGRA8 output.
final class HollowPurpleRenderer: @unchecked Sendable {
    struct Output {
        let pixelBuffer: CVPixelBuffer
        let texture: MTLTexture
        let cvTexture: CVMetalTexture
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let scenePipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let downsamplePipeline: MTLRenderPipelineState
    private let blurHPipeline: MTLRenderPipelineState
    private let blurVPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let textureCache: CVMetalTextureCache

    private var sceneTexture: MTLTexture?
    private var bloomA: MTLTexture?
    private var bloomB: MTLTexture?
    private var sceneSize = (width: 0, height: 0)
    private var bloomSize = (width: 0, height: 0)
    private var outputPool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var splatCore: SplatRenderCore?
    private var splatBurstBuffer: MTLBuffer?
    private var overlayInputTexture: MTLTexture?
    private var overlayInputSize = (width: 0, height: 0)

    init(device: MTLDevice, commandQueue: MTLCommandQueue) throws {
        guard let library = device.makeDefaultLibrary() else {
            throw HandVFXError("原生特效不可用", "无法读取 Metal 默认着色器库")
        }
        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else {
                throw HandVFXError("原生特效不可用", "缺少 Metal 函数 \(name)")
            }
            return f
        }
        func pipeline(_ fragment: String, _ format: MTLPixelFormat, additive: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try function("hp_vertex")
            descriptor.fragmentFunction = try function(fragment)
            descriptor.colorAttachments[0].pixelFormat = format
            if additive {
                descriptor.colorAttachments[0].isBlendingEnabled = true
                descriptor.colorAttachments[0].rgbBlendOperation = .add
                descriptor.colorAttachments[0].alphaBlendOperation = .add
                descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
                descriptor.colorAttachments[0].destinationRGBBlendFactor = .one
                descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
                descriptor.colorAttachments[0].destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw HandVFXError("原生特效不可用", "无法创建纹理采样器")
        }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let textureCache = cache else {
            throw HandVFXError("原生特效不可用", "无法创建 Metal 纹理缓存")
        }

        // The particle pipeline uses its own hp_particle_fragment because the
        // generic host particle fragment expects four optional image textures.
        let particleDescriptor = MTLRenderPipelineDescriptor()
        particleDescriptor.vertexFunction = try function("hp_particle_vertex")
        particleDescriptor.fragmentFunction = try function("hp_particle_fragment")
        particleDescriptor.colorAttachments[0].pixelFormat = .rgba16Float
        particleDescriptor.colorAttachments[0].isBlendingEnabled = true
        particleDescriptor.colorAttachments[0].rgbBlendOperation = .add
        particleDescriptor.colorAttachments[0].alphaBlendOperation = .add
        particleDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        particleDescriptor.colorAttachments[0].destinationRGBBlendFactor = .one
        particleDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        particleDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .one

        self.device = device
        self.commandQueue = commandQueue
        self.scenePipeline = try pipeline("hp_scene_fragment", .rgba16Float)
        self.particlePipeline = try device.makeRenderPipelineState(descriptor: particleDescriptor)
        self.downsamplePipeline = try pipeline("hp_downsample_fragment", .rgba16Float)
        self.blurHPipeline = try pipeline("hp_blur_h_fragment", .rgba16Float)
        self.blurVPipeline = try pipeline("hp_blur_v_fragment", .rgba16Float)
        self.compositePipeline = try pipeline("hp_composite_fragment", .bgra8Unorm)
        self.sampler = sampler
        self.textureCache = textureCache
        // Optional Gaussian impact smoke/ember layer. If the runtime shader
        // fails to compile we keep the original native effect untouched.
        if let core = try? SplatRenderCore(device: device) {
            self.splatCore = core
            let burst = SplatBurstSample.generate(count: SplatBurstSample.defaultCount)
            self.splatBurstBuffer = burst.withUnsafeBytes { raw -> MTLBuffer? in
                guard let base = raw.baseAddress else { return nil }
                return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
            }
        }
    }

    func render(camera: CVPixelBuffer, width: Int, height: Int, state: HollowPurpleRenderState) -> Output? {
        guard width > 0, height > 0 else { return nil }
        guard ensureTextures(width: width, height: height),
              let output = makeOutputPixelBuffer(width: width, height: height),
              let outputMapped = makeTexture(from: output, format: .bgra8Unorm, width: width, height: height),
              let cameraMapped = makeTexture(
                  from: camera, format: .bgra8Unorm,
                  width: CVPixelBufferGetWidth(camera), height: CVPixelBufferGetHeight(camera)
              ),
              let sceneTexture, let bloomA, let bloomB,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return nil }

        var uniforms = makeUniforms(state: state, width: width, height: height)
        let sceneDescriptor = passDescriptor(texture: sceneTexture, clear: true)
        guard let sceneEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: sceneDescriptor) else { return nil }
        sceneEncoder.setViewport(viewport(width: width, height: height))
        sceneEncoder.setRenderPipelineState(scenePipeline)
        sceneEncoder.setFragmentTexture(cameraMapped.0, index: 0)
        sceneEncoder.setFragmentSamplerState(sampler, index: 0)
        sceneEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<HollowShaderUniforms>.stride, index: 0)
        sceneEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        sceneEncoder.endEncoding()

        if !state.particles.isEmpty {
            var gpuParticles: [HPParticleGPU] = state.particles.map { p in
                let progress = max(0, min(1, p.age / max(0.001, p.life)))
                let color = p.start + (p.end - p.start) * progress
                let alpha = pow(max(0, 1 - progress), 0.62) * max(0, color.w)
                return HPParticleGPU(
                    position: SIMD2<Float>(p.x, p.y), size: max(0.0005, p.size),
                    alpha: alpha, color: SIMD4<Float>(color.x, color.y, color.z, 1)
                )
            }
            let particleBuffer: MTLBuffer? = gpuParticles.withUnsafeBytes { raw -> MTLBuffer? in
                guard let base = raw.baseAddress else { return nil }
                return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
            }
            if let particleBuffer {
                let particlePass = passDescriptor(texture: sceneTexture, clear: false)
                if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: particlePass) {
                    var viewportValue = SIMD4<Float>(Float(width) / Float(height), 0, 0, 0)
                    encoder.setViewport(viewport(width: width, height: height))
                    encoder.setRenderPipelineState(particlePipeline)
                    encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
                    encoder.setVertexBytes(&viewportValue, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: gpuParticles.count)
                    encoder.endEncoding()
                }
            }
        }

        let bloomW = bloomA.width, bloomH = bloomA.height
        var downsampleTexel = HPBlurUniforms(texel: SIMD4<Float>(1 / Float(width), 1 / Float(height), 0, 0))
        let downDescriptor = passDescriptor(texture: bloomA, clear: true)
        guard let downEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: downDescriptor) else { return nil }
        downEncoder.setViewport(viewport(width: bloomW, height: bloomH))
        downEncoder.setRenderPipelineState(downsamplePipeline)
        downEncoder.setFragmentTexture(sceneTexture, index: 0)
        downEncoder.setFragmentSamplerState(sampler, index: 0)
        downEncoder.setFragmentBytes(&downsampleTexel, length: MemoryLayout<HPBlurUniforms>.stride, index: 0)
        downEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        downEncoder.endEncoding()

        var blurTexel = HPBlurUniforms(texel: SIMD4<Float>(1 / Float(bloomW), 1 / Float(bloomH), 0, 0))
        let blurHDescriptor = passDescriptor(texture: bloomB, clear: true)
        guard let blurHEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: blurHDescriptor) else { return nil }
        blurHEncoder.setViewport(viewport(width: bloomW, height: bloomH))
        blurHEncoder.setRenderPipelineState(blurHPipeline)
        blurHEncoder.setFragmentTexture(bloomA, index: 0)
        blurHEncoder.setFragmentSamplerState(sampler, index: 0)
        blurHEncoder.setFragmentBytes(&blurTexel, length: MemoryLayout<HPBlurUniforms>.stride, index: 0)
        blurHEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        blurHEncoder.endEncoding()

        let blurVDescriptor = passDescriptor(texture: bloomA, clear: true)
        guard let blurVEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: blurVDescriptor) else { return nil }
        blurVEncoder.setViewport(viewport(width: bloomW, height: bloomH))
        blurVEncoder.setRenderPipelineState(blurVPipeline)
        blurVEncoder.setFragmentTexture(bloomB, index: 0)
        blurVEncoder.setFragmentSamplerState(sampler, index: 0)
        blurVEncoder.setFragmentBytes(&blurTexel, length: MemoryLayout<HPBlurUniforms>.stride, index: 0)
        blurVEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        blurVEncoder.endEncoding()

        let burstActive = (state.phase == .impact || state.phase == .cooldown)
            && state.impactAge < 1.86 && splatCore != nil && splatBurstBuffer != nil
        if burstActive {
            if overlayInputSize.width != width || overlayInputSize.height != height || overlayInputTexture == nil {
                overlayInputTexture = makeRenderTexture(.bgra8Unorm, width: width, height: height)
                overlayInputSize = (width, height)
            }
        }
        let compositeTarget = burstActive ? (overlayInputTexture ?? outputMapped.0) : outputMapped.0
        let compositeDescriptor = passDescriptor(texture: compositeTarget, clear: true)
        guard let compositeEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: compositeDescriptor) else { return nil }
        compositeEncoder.setViewport(viewport(width: width, height: height))
        compositeEncoder.setRenderPipelineState(compositePipeline)
        compositeEncoder.setFragmentTexture(sceneTexture, index: 0)
        compositeEncoder.setFragmentTexture(bloomA, index: 1)
        compositeEncoder.setFragmentTexture(cameraMapped.0, index: 2)
        compositeEncoder.setFragmentSamplerState(sampler, index: 0)
        compositeEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<HollowShaderUniforms>.stride, index: 0)
        compositeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        compositeEncoder.endEncoding()

        if burstActive, let overlayInputTexture, let splatCore, let splatBurstBuffer {
            let focal = Float(height) * 0.5 / tan(55.0 * Float.pi / 360.0)
            var projection = matrix_identity_float4x4
            projection.columns.0.x = focal * 2 / Float(width)
            let depth: Float = 2.0
            let xCamera = (state.flightCenter.x * Float(width) - Float(width) * 0.5) * depth / focal
            let yCamera = (Float(height) * 0.5 - state.flightCenter.y * Float(height)) * depth / focal
            var viewMatrix = matrix_identity_float4x4
            viewMatrix.columns.3 = SIMD4<Float>(xCamera, yCamera, -depth, 1)
            try? splatCore.encodeOverlay(
                commandBuffer: commandBuffer,
                gaussians: splatBurstBuffer,
                count: SplatBurstSample.defaultCount,
                time: state.time,
                view: viewMatrix,
                projection: projection,
                sourceColor: overlayInputTexture,
                targetColor: outputMapped.0,
                renderScale: 1.0,
                effectAge: state.impactAge,
                effectActive: true
            )
        }

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else {
            // If the optional Gaussian overlay command buffer failed, disable
            // it for this renderer and immediately render the original native
            // effect again instead of leaving the preview frozen on the last
            // lightning/impact frame.
            if splatCore != nil || splatBurstBuffer != nil {
                splatCore = nil
                splatBurstBuffer = nil
                overlayInputTexture = nil
                overlayInputSize = (0, 0)
                return render(camera: camera, width: width, height: height, state: state)
            }
            return nil
        }
        _ = cameraMapped
        return Output(pixelBuffer: output, texture: outputMapped.0, cvTexture: outputMapped.1)
    }

    private func makeUniforms(state: HollowPurpleRenderState, width: Int, height: Int) -> HollowShaderUniforms {
        var u = HollowShaderUniforms()
        let phase: Float
        switch state.phase {
        case .idle: phase = 0
        case .gather: phase = 1
        case .charge: phase = 2
        case .release: phase = 3
        case .flight: phase = 4
        case .impact: phase = 5
        case .cooldown: phase = 6
        }
        u.timing = SIMD4<Float>(state.time, state.dt, state.aspect, phase)
        let blueBase = HollowPurpleConfig.gatherRadiusStartPx +
            (HollowPurpleConfig.gatherRadiusReadyPx - HollowPurpleConfig.gatherRadiusStartPx) * state.blueOrbProgress
        let redBase = HollowPurpleConfig.gatherRadiusStartPx +
            (HollowPurpleConfig.gatherRadiusReadyPx - HollowPurpleConfig.gatherRadiusStartPx) * state.redOrbProgress
        let blueRadiusPx = blueBase + (HollowPurpleConfig.gatherRadiusFusedPx - blueBase) * state.gatherProgress
        let redRadiusPx = redBase + (HollowPurpleConfig.gatherRadiusFusedPx - redBase) * state.gatherProgress
        let blueRadius = blueRadiusPx / HollowPurpleConfig.referenceWidth
        let redRadius = redRadiusPx / HollowPurpleConfig.referenceWidth
        switch state.phase {
        case .gather:
            let converge = state.hasSecondHand ? state.gatherProgress : 0
            let centerBlend = converge * converge
            let blueCenter = state.leftTip + (state.orbMid - state.leftTip) * centerBlend
            let redCenter = state.rightTip + (state.orbMid - state.rightTip) * centerBlend
            u.left = SIMD4<Float>(blueCenter.x, blueCenter.y, max(0.003, blueRadius), 1)
            u.right = SIMD4<Float>(
                redCenter.x, redCenter.y, max(0.003, redRadius),
                state.hasSecondHand ? 1 : 0
            )
        case .charge:
            let merge = min(1, max(0, state.charge / 1.0))
            let fade = min(1, max(0, state.charge / 0.36))
            let radius = max(0.003, max(blueRadius, redRadius) * (1 - 0.72 * fade))
            u.left = SIMD4<Float>(state.orbMid.x, state.orbMid.y, radius, max(0, 1 - fade))
            u.right = SIMD4<Float>(state.orbMid.x, state.orbMid.y, radius, max(0, 1 - fade))
        default:
            break
        }
        switch state.phase {
        case .charge:
            u.purple = SIMD4<Float>(state.orbMid.x, state.orbMid.y,
                                    (16 + 74 * state.charge) / HollowPurpleConfig.referenceWidth,
                                    min(1, state.charge * 7))
        case .release, .flight:
            u.purple = SIMD4<Float>(state.flightCenter.x, state.flightCenter.y, state.flightRadius, 1)
        case .impact:
            let growth = min(1, max(0, state.impactAge / 0.10))
            let life = max(0, 1 - state.impactAge / 0.32)
            let radiusW = (0.085 + 0.115 * growth) * (0.82 + 0.18 * state.impactStrength)
            u.purple = SIMD4<Float>(
                state.flightCenter.x, state.flightCenter.y, radiusW,
                life > 0 ? state.impactStrength * (0.58 + 0.42 * life) : 0
            )
        case .cooldown:
            u.purple = SIMD4<Float>(state.flightCenter.x, state.flightCenter.y, state.flightRadius, 0)
        default:
            u.purple = SIMD4<Float>(state.orbMid.x, state.orbMid.y, 0, 0)
        }
        let impactPhase = state.phase == .impact || state.phase == .cooldown
        let impactAge: Float = impactPhase ? state.impactAge : -1
        u.gather = SIMD4<Float>(
            state.gatherProgress, state.charge, state.flightProgress,
            impactPhase ? state.impactStrength : 0
        )
        u.trail = SIMD4<Float>(state.flightDirection.x, state.flightDirection.y, state.releaseAge, state.flightProgress)
        u.feedback = SIMD4<Float>(state.flash, state.shakePixels, impactAge, 0)
        let glow: Float = state.glow ? 1 : 0
        let energyPhase = state.phase != .idle
        let impactFade = max(0, 1 - state.impactAge / 0.38)
        u.post = SIMD4<Float>(
            glow * (energyPhase ? 0.82 : 0),
            state.phase == .flight ? 0.55 + 0.35 * state.flightProgress
                : (state.phase == .impact ? 0.42 * impactFade : 0),
            state.phase == .charge ? 0.36 * state.charge : (state.phase == .flight ? 0.36 : 0),
            state.phase == .flight ? 0.35 + 0.45 * state.flightProgress
                : (state.phase == .impact ? 0.62 * impactFade : 0)
        )
        u.color = SIMD4<Float>(state.purpleColor.x, state.purpleColor.y, state.purpleColor.z, state.strength)
        u.params = SIMD4<Float>(glow, 0, 0, 0)
        u.view = SIMD4<Float>(Float(width), Float(height), 1 / Float(width), 1 / Float(height))
        return u
    }

    private func viewport(width: Int, height: Int) -> MTLViewport {
        MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1)
    }

    private func passDescriptor(texture: MTLTexture, clear: Bool) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = clear ? .clear : .load
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        return pass
    }

    private func ensureTextures(width: Int, height: Int) -> Bool {
        if sceneSize.width != width || sceneSize.height != height || sceneTexture == nil {
            guard let scene = makeRenderTexture(.rgba16Float, width: width, height: height) else { return false }
            sceneTexture = scene
            sceneSize = (width, height)
        }
        let bw = max(1, width / 2), bh = max(1, height / 2)
        if bloomSize.width != bw || bloomSize.height != bh || bloomA == nil || bloomB == nil {
            guard let a = makeRenderTexture(.rgba16Float, width: bw, height: bh),
                  let b = makeRenderTexture(.rgba16Float, width: bw, height: bh) else { return false }
            bloomA = a
            bloomB = b
            bloomSize = (bw, bh)
        }
        return true
    }

    private func makeRenderTexture(_ format: MTLPixelFormat, width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    private func makeOutputPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if outputPool == nil || poolSize.width != width || poolSize.height != height {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            var pool: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess,
                  let pool else { return nil }
            outputPool = pool
            poolSize = (width, height)
        }
        guard let outputPool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, outputPool, &pixelBuffer)
        return status == kCVReturnSuccess ? pixelBuffer : nil
    }

    private func makeTexture(from pixelBuffer: CVPixelBuffer, format: MTLPixelFormat, width: Int, height: Int) -> (MTLTexture, CVMetalTexture)? {
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, format, width, height, 0, &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else { return nil }
        return (texture, cvTexture)
    }
}
