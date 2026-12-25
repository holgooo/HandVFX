import Foundation
import Metal
import MetalKit
import CoreVideo
import simd

struct EffectUniforms {
    var time = SIMD4<Float>(0, 0, 1, 1)      // time, dt, aspect, strength
    var color = SIMD4<Float>(1, 1, 1, 1)
    var color2 = SIMD4<Float>(1, 1, 1, 1)
    var focus = SIMD4<Float>(0.5, 0.5, 0, 0)
    var focus2 = SIMD4<Float>(0.5, 0.5, 0, 0)
    var vector = SIMD4<Float>(0, 0, 0, 0)
    var face = SIMD4<Float>(0.5, 0.5, 0, 0)
    var post = SIMD4<Float>(0, 0, 0, 0)
    var extras = SIMD4<Float>(0, 0, 0, 0)
}

struct PreviewUniforms {
    var scaleOffset = SIMD4<Float>(1, 1, 0, 0)
}

struct ParticleGPU {
    var position: SIMD2<Float>
    var size: Float
    var alpha: Float
    var color: SIMD4<Float>
    var textureAndPadding: SIMD4<Float>
}

struct RendererError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// The v1 renderer is deliberately small and strict:
/// camera/effect pass -> additive particle pass -> single post pass -> final texture.
/// Preview and recording use the same output buffer for the current frame; 4K
/// recording simply selects a larger target and preview down-samples that result.
final class Renderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue

    private let defaultLibrary: MTLLibrary
    private let sampler: MTLSamplerState
    private let textureCache: CVMetalTextureCache
    private let previewPipeline: MTLRenderPipelineState
    private let cameraPipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let postPipeline: MTLRenderPipelineState
    private let zeroMask: MTLTexture
    private let particleFallbackTexture: MTLTexture

    private var effectPipeline: MTLRenderPipelineState?
    private var hollowRenderer: HollowPurpleRenderer?
    private var effectTexture: MTLTexture?
    private var effectTextureSize = (width: 0, height: 0)
    private var outputPool: CVPixelBufferPool?
    private var outputPoolSize = (width: 0, height: 0)
    private var latestOutputTexture: MTLTexture?
    private var latestOutputPixelBuffer: CVPixelBuffer?
    private var latestOutputCVTexture: CVMetalTexture?

    private(set) var uniforms = EffectUniforms()
    private var particles: [ParticleState] = []
    private var particleTextures: [MTLTexture] = []
    private var particleTextureSlots: [String: Int] = [:]

    weak var previewView: MTKView?
    private(set) var loadedEffectID: String?

    private struct ParticleState {
        var x: Float
        var y: Float
        var vx: Float
        var vy: Float
        var age: Float
        var life: Float
        var size: Float
        var startColor: SIMD4<Float>
        var endColor: SIMD4<Float>
        var textureIndex: Int32
    }

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else {
            return nil
        }
        guard let hostVertex = library.makeFunction(name: "host_vertex"),
              let cameraFragment = library.makeFunction(name: "host_camera_fragment"),
              let previewVertex = library.makeFunction(name: "preview_vertex"),
              let previewFragment = library.makeFunction(name: "preview_fragment"),
              let postFragment = library.makeFunction(name: "post_fragment"),
              let particleVertex = library.makeFunction(name: "particle_vertex"),
              let particleFragment = library.makeFunction(name: "particle_fragment") else {
            return nil
        }
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let textureCache = cache else { return nil }

        do {
            let cameraDescriptor = MTLRenderPipelineDescriptor()
            cameraDescriptor.vertexFunction = hostVertex
            cameraDescriptor.fragmentFunction = cameraFragment
            cameraDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let camera = try device.makeRenderPipelineState(descriptor: cameraDescriptor)

            let previewDescriptor = MTLRenderPipelineDescriptor()
            previewDescriptor.vertexFunction = previewVertex
            previewDescriptor.fragmentFunction = previewFragment
            previewDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let preview = try device.makeRenderPipelineState(descriptor: previewDescriptor)

            let postDescriptor = MTLRenderPipelineDescriptor()
            postDescriptor.vertexFunction = hostVertex
            postDescriptor.fragmentFunction = postFragment
            postDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let post = try device.makeRenderPipelineState(descriptor: postDescriptor)

            let particleDescriptor = MTLRenderPipelineDescriptor()
            particleDescriptor.vertexFunction = particleVertex
            particleDescriptor.fragmentFunction = particleFragment
            particleDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            particleDescriptor.colorAttachments[0].isBlendingEnabled = true
            particleDescriptor.colorAttachments[0].rgbBlendOperation = .add
            particleDescriptor.colorAttachments[0].alphaBlendOperation = .add
            particleDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
            particleDescriptor.colorAttachments[0].destinationRGBBlendFactor = .one
            particleDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            particleDescriptor.colorAttachments[0].destinationAlphaBlendFactor = .one
            let particle = try device.makeRenderPipelineState(descriptor: particleDescriptor)

            let zeroDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false
            )
            zeroDescriptor.usage = [.shaderRead]
            zeroDescriptor.storageMode = .shared
            guard let zeroMask = device.makeTexture(descriptor: zeroDescriptor) else { return nil }
            var zero: UInt8 = 0
            withUnsafePointer(to: &zero) { pointer in
                zeroMask.replace(
                    region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                    withBytes: UnsafeRawPointer(pointer), bytesPerRow: 1
                )
            }

            let fallbackDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false
            )
            fallbackDescriptor.usage = [.shaderRead]
            fallbackDescriptor.storageMode = .shared
            guard let particleFallbackTexture = device.makeTexture(descriptor: fallbackDescriptor) else { return nil }
            var fallbackPixel: [UInt8] = [255, 255, 255, 255]
            withUnsafeBytes(of: &fallbackPixel) { raw in
                particleFallbackTexture.replace(
                    region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                    withBytes: raw.baseAddress!, bytesPerRow: 4
                )
            }

            self.device = device
            self.commandQueue = queue
            self.defaultLibrary = library
            self.sampler = sampler
            self.textureCache = textureCache
            self.previewPipeline = preview
            self.cameraPipeline = camera
            self.postPipeline = post
            self.particlePipeline = particle
            self.zeroMask = zeroMask
            self.particleFallbackTexture = particleFallbackTexture
            super.init()
        } catch {
            return nil
        }
    }

    // MARK: - Effect lifecycle

    func loadEffect(id: String, metalSource: String) throws {
        let library = try MetalShaderCompiler.makeLibrary(source: metalSource, device: device)
        guard let vertex = library.makeFunction(name: "fx_vertex"),
              let fragment = library.makeFunction(name: "fx_fragment") else {
            throw RendererError(message: "着色器缺少 fx_vertex / fx_fragment")
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline: MTLRenderPipelineState
        do {
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw RendererError(message: "无法创建特效管线：\(error.localizedDescription)")
        }
        effectPipeline = pipeline
        hollowRenderer = nil
        loadedEffectID = id
        resetEffectState()
    }

    func clearEffect() {
        effectPipeline = nil
        hollowRenderer = nil
        loadedEffectID = nil
        resetEffectState()
    }

    /// Loads the dedicated native pipeline used by the built-in 虚式·茈.
    /// Other packaged effects continue to use loadEffect(id:metalSource:).
    func loadHollowPurpleNative() throws {
        hollowRenderer = try HollowPurpleRenderer(device: device, commandQueue: commandQueue)
        effectPipeline = nil
        loadedEffectID = "com.handvfx.builtin.hollow-purple"
        resetEffectState()
    }

    func renderHollowPurple(
        camera: CVPixelBuffer, width: Int, height: Int, state: HollowPurpleRenderState
    ) -> CVPixelBuffer? {
        guard let hollowRenderer,
              let output = hollowRenderer.render(camera: camera, width: width, height: height, state: state) else {
            return nil
        }
        latestOutputTexture = output.texture
        latestOutputPixelBuffer = output.pixelBuffer
        latestOutputCVTexture = output.cvTexture
        previewView?.setNeedsDisplay()
        return output.pixelBuffer
    }

    func resetEffectState() {
        uniforms = EffectUniforms()
        uniforms.time = SIMD4<Float>(0, 0, 1, 1)
        particles.removeAll(keepingCapacity: true)
        particleTextures.removeAll(keepingCapacity: false)
        particleTextureSlots.removeAll(keepingCapacity: false)
    }

    /// Loads up to four particle image assets into host shader texture slots.
    /// Paths match manifest `assets` (for example `textures/spark.png`).
    func loadParticleTextures(packageRoot: URL, assetPaths: [String]) throws {
        let loader = MTKTextureLoader(device: device)
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .origin: MTKTextureLoader.Origin.topLeft,
        ]
        var loaded: [MTLTexture] = []
        var slots: [String: Int] = [:]
        for path in assetPaths where EffectPackageRules.assetKind(for: path) == .image {
            guard loaded.count < 4 else { break }
            let url = packageRoot.appendingPathComponent("assets/" + path)
            do {
                let texture = try loader.newTexture(URL: url, options: options)
                slots[path] = loaded.count
                loaded.append(texture)
            } catch {
                throw RendererError(message: "无法加载粒子纹理 \(path)：\(error.localizedDescription)")
            }
        }
        particleTextures = loaded
        particleTextureSlots = slots
    }

    // MARK: - Uniforms, particles and script commands

    private static func color(_ hex: String) -> SIMD4<Float>? {
        let cleaned = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard cleaned.count == 6 || cleaned.count == 8, let value = UInt64(cleaned, radix: 16) else { return nil }
        if cleaned.count == 6 {
            return SIMD4<Float>(
                Float((value >> 16) & 0xFF) / 255.0,
                Float((value >> 8) & 0xFF) / 255.0,
                Float(value & 0xFF) / 255.0,
                1
            )
        }
        return SIMD4<Float>(
            Float((value >> 24) & 0xFF) / 255.0,
            Float((value >> 16) & 0xFF) / 255.0,
            Float((value >> 8) & 0xFF) / 255.0,
            Float(value & 0xFF) / 255.0
        )
    }

    func applyUniform(key: String, value: ScriptScalar) {
        if key == "color" || key == "color2" {
            let parsed: SIMD4<Float>?
            switch value {
            case .color(let hex): parsed = Self.color(hex)
            case .numbers(let values):
                if values.count == 3 {
                    parsed = SIMD4<Float>(Float(values[0]), Float(values[1]), Float(values[2]), 1)
                } else if values.count == 4 {
                    parsed = SIMD4<Float>(Float(values[0]), Float(values[1]), Float(values[2]), Float(values[3]))
                } else {
                    parsed = nil
                }
            default: parsed = nil
            }
            if let parsed {
                if key == "color" { uniforms.color = parsed } else { uniforms.color2 = parsed }
            }
            return
        }
        guard let number = Self.numeric(value) else { return }
        let v = Float(number)
        switch key {
        case "strength": uniforms.time.w = v
        case "focusX": uniforms.focus.x = v
        case "focusY": uniforms.focus.y = v
        case "focusRadius": uniforms.focus.z = max(0, v)
        case "focusIntensity": uniforms.focus.w = max(0, v)
        case "focus2X": uniforms.focus2.x = v
        case "focus2Y": uniforms.focus2.y = v
        case "focus2Radius": uniforms.focus2.z = max(0, v)
        case "focus2Intensity": uniforms.focus2.w = max(0, v)
        case "dirX": uniforms.vector.x = v
        case "dirY": uniforms.vector.y = v
        case "progress": uniforms.vector.z = v
        case "active": uniforms.vector.w = v
        case "faceX": uniforms.face.x = v
        case "faceY": uniforms.face.y = v
        case "faceSize": uniforms.face.z = max(0, v)
        case "faceAngle": uniforms.face.w = v
        case "post.bloom": uniforms.post.x = min(2, max(0, v))
        case "post.chromatic": uniforms.post.y = min(1, max(0, v))
        case "post.distortion": uniforms.post.z = min(1, max(0, v))
        case "post.jitter": uniforms.post.w = min(1, max(0, v))
        case "extra0": uniforms.extras.x = v
        case "extra1": uniforms.extras.y = v
        case "extra2": uniforms.extras.z = v
        case "extra3": uniforms.extras.w = v
        default: break
        }
    }

    private static func numeric(_ value: ScriptScalar) -> Double? {
        switch value {
        case .number(let n): return n
        case .boolean(let b): return b ? 1 : 0
        case .color(_), .numbers(_): return nil
        }
    }

    func spawnParticle(_ spec: ParticleSpec) {
        guard particles.count < 4096 else { return }
        guard let start = Self.color(spec.color) else { return }
        let end = spec.endColor.flatMap { Self.color($0) } ?? SIMD4<Float>(start.x, start.y, start.z, 0)
        let textureIndex: Int32
        if let texture = spec.texture {
            guard let slot = particleTextureSlots[texture] else { return }
            textureIndex = Int32(slot)
        } else {
            textureIndex = -1
        }
        particles.append(ParticleState(
            x: Float(spec.x), y: Float(spec.y), vx: Float(spec.vx), vy: Float(spec.vy),
            age: 0, life: Float(spec.life), size: Float(spec.size),
            startColor: start, endColor: end, textureIndex: textureIndex
        ))
    }

    func beginFrame(time: Float, dt: Float, aspect: Float) {
        uniforms.time.x = time
        uniforms.time.y = max(0, min(dt, 0.1))
        uniforms.time.z = aspect
        let step = max(0, min(dt, 0.1))
        for index in particles.indices {
            particles[index].x += particles[index].vx * step
            particles[index].y += particles[index].vy * step
            particles[index].age += step
        }
        particles.removeAll { $0.age >= $0.life || $0.y < -0.25 || $0.y > 1.25 || $0.x < -0.25 || $0.x > 1.25 }
    }

    // MARK: - Frame render

    func renderFrame(
        camera: CVPixelBuffer, width: Int, height: Int, mask: CVPixelBuffer?
    ) -> CVPixelBuffer? {
        guard width > 0, height > 0,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let outputBuffer = makeOutputPixelBuffer(width: width, height: height),
              let outputMapped = makeTexture(from: outputBuffer, format: .bgra8Unorm, width: width, height: height),
              let intermediate = ensureEffectTexture(width: width, height: height),
              let cameraMapped = makeTexture(from: camera, format: .bgra8Unorm, width: CVPixelBufferGetWidth(camera), height: CVPixelBufferGetHeight(camera)) else {
            return nil
        }
        let mappedMask: (MTLTexture, CVMetalTexture)?
        if let mask, let mapped = makeTexture(from: mask, format: .r8Unorm, width: CVPixelBufferGetWidth(mask), height: CVPixelBufferGetHeight(mask)) {
            mappedMask = mapped
        } else {
            mappedMask = nil
        }
        uniforms.time.z = Float(width) / Float(height)

        let effectPass = MTLRenderPassDescriptor()
        effectPass.colorAttachments[0].texture = intermediate
        effectPass.colorAttachments[0].loadAction = .clear
        effectPass.colorAttachments[0].storeAction = .store
        effectPass.colorAttachments[0].clearColor = MTLClearColor(red: 0.02, green: 0.025, blue: 0.04, alpha: 1)
        guard let effectEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: effectPass) else { return nil }
        effectEncoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
        effectEncoder.setRenderPipelineState(effectPipeline ?? cameraPipeline)
        effectEncoder.setFragmentTexture(cameraMapped.0, index: 0)
        effectEncoder.setFragmentTexture(mappedMask?.0 ?? zeroMask, index: 1)
        effectEncoder.setFragmentSamplerState(sampler, index: 0)
        effectEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<EffectUniforms>.stride, index: 0)
        effectEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        let gpuParticles = makeParticleBuffer()
        if !gpuParticles.isEmpty {
            let buffer: MTLBuffer? = gpuParticles.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return nil }
                return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
            }
            guard let buffer else { return nil }
            var viewport = SIMD4<Float>(Float(width) / Float(height), 0, 0, 0)
            effectEncoder.setRenderPipelineState(particlePipeline)
            effectEncoder.setVertexBuffer(buffer, offset: 0, index: 0)
            effectEncoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            effectEncoder.setFragmentSamplerState(sampler, index: 0)
            for slot in 0..<4 {
                effectEncoder.setFragmentTexture(
                    slot < particleTextures.count ? particleTextures[slot] : particleFallbackTexture,
                    index: slot
                )
            }
            effectEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: gpuParticles.count)
        }
        effectEncoder.endEncoding()

        let postPass = MTLRenderPassDescriptor()
        postPass.colorAttachments[0].texture = outputMapped.0
        postPass.colorAttachments[0].loadAction = .clear
        postPass.colorAttachments[0].storeAction = .store
        postPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let postEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: postPass) else { return nil }
        postEncoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1))
        postEncoder.setRenderPipelineState(postPipeline)
        postEncoder.setFragmentTexture(intermediate, index: 0)
        postEncoder.setFragmentSamplerState(sampler, index: 0)
        postEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<EffectUniforms>.stride, index: 0)
        postEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        postEncoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        // Keep mappings alive for the lifetime of the completed frame, then hand
        // the output texture to MTKView for display.
        _ = cameraMapped
        _ = mappedMask
        latestOutputTexture = outputMapped.0
        latestOutputPixelBuffer = outputBuffer
        latestOutputCVTexture = outputMapped.1
        previewView?.setNeedsDisplay()
        return outputBuffer
    }

    private func makeParticleBuffer() -> [ParticleGPU] {
        particles.map { particle in
            let progress = min(1, max(0, particle.age / max(particle.life, 0.001)))
            let color = particle.startColor + (particle.endColor - particle.startColor) * progress
            let alpha = sin(progress * .pi) * color.w
            return ParticleGPU(
                position: SIMD2<Float>(particle.x, particle.y), size: particle.size,
                // Keep the color's own alpha here; particle_vertex multiplies
                // it by `alpha` exactly once for the fade envelope.
                alpha: alpha, color: SIMD4<Float>(color.x, color.y, color.z, color.w),
                textureAndPadding: SIMD4<Float>(Float(particle.textureIndex), 0, 0, 0)
            )
        }
    }

    // MARK: - Metal resources

    private func ensureEffectTexture(width: Int, height: Int) -> MTLTexture? {
        if let effectTexture, effectTextureSize.width == width, effectTextureSize.height == height {
            return effectTexture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        effectTexture = texture
        effectTextureSize = (width, height)
        return texture
    }

    private func makeOutputPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if outputPool == nil || outputPoolSize.width != width || outputPoolSize.height != height {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            var pool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
            guard status == kCVReturnSuccess, let pool else { return nil }
            outputPool = pool
            outputPoolSize = (width, height)
        }
        guard let outputPool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, outputPool, &pixelBuffer)
        return status == kCVReturnSuccess ? pixelBuffer : nil
    }

    private func makeTexture(
        from pixelBuffer: CVPixelBuffer, format: MTLPixelFormat, width: Int, height: Int
    ) -> (MTLTexture, CVMetalTexture)? {
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, format, width, height, 0, &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else {
            return nil
        }
        return (texture, cvTexture)
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.025, green: 0.03, blue: 0.05, alpha: 1)
        let drawableSize = view.drawableSize
        if let texture = latestOutputTexture, drawableSize.width > 0, drawableSize.height > 0 {
            let viewAspect = Float(drawableSize.width / drawableSize.height)
            let textureAspect = Float(texture.width) / Float(texture.height)
            var scale = SIMD2<Float>(1, 1)
            if viewAspect > textureAspect {
                scale.y = textureAspect / viewAspect
            } else {
                scale.x = viewAspect / textureAspect
            }
            var previewUniforms = PreviewUniforms(scaleOffset: SIMD4<Float>(scale.x, scale.y, 0, 0))
            encoder.setViewport(MTLViewport(
                originX: 0, originY: 0, width: Double(drawableSize.width), height: Double(drawableSize.height),
                znear: 0, zfar: 1
            ))
            encoder.setRenderPipelineState(previewPipeline)
            encoder.setVertexBytes(&previewUniforms, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
