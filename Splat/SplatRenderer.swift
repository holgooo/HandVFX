import Foundation
@preconcurrency import Metal
@preconcurrency import MetalKit
import QuartzCore
import simd

struct SplatUniforms {
    var view: simd_float4x4
    var viewportFocal: SIMD4<Float> // width, height, focal pixels, time
    var params: SIMD4<Float>        // depth weight gain
}

enum SplatRenderError: LocalizedError {
    case noDevice
    case noQueue
    case missingFunction(String)
    case texture

    var errorDescription: String? {
        switch self {
        case .noDevice: return "此设备没有可用的 Metal GPU"
        case .noQueue: return "无法创建 Metal 命令队列"
        case .missingFunction(let name): return "缺少 shader 函数 \(name)"
        case .texture: return "无法创建 splat 累加纹理"
        }
    }
}

/// Minimal Metal implementation of the paper's depth-weighted,
/// order-independent accumulation, without the learned MLP enhancement.
final class SplatRenderCore {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let splatPipeline: MTLRenderPipelineState
    private let compositePipeline: MTLRenderPipelineState
    private let fullscreenVertexFunction: MTLFunction
    private let overlayFragmentFunction: MTLFunction
    private var overlayPipelines: [UInt: MTLRenderPipelineState] = [:]
    private var accumTexture: MTLTexture?
    private var transTexture: MTLTexture?
    private var textureSize = (width: 0, height: 0)

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw SplatRenderError.noQueue }
        self.queue = queue
        let library = try device.makeLibrary(source: SplatShaderSource.metal, options: nil)

        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else {
                throw SplatRenderError.missingFunction(name)
            }
            return function
        }

        // Accumulate premultiplied color and depth-weighted alpha additively.
        let splatDescriptor = MTLRenderPipelineDescriptor()
        splatDescriptor.vertexFunction = try function("splat_vertex")
        splatDescriptor.fragmentFunction = try function("splat_fragment")
        for index in 0..<2 {
            let attachment = splatDescriptor.colorAttachments[index]!
            attachment.pixelFormat = .rgba16Float
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            if index == 0 {
                attachment.sourceRGBBlendFactor = .one
                attachment.destinationRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = .one
            } else {
                attachment.sourceRGBBlendFactor = .zero
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.sourceAlphaBlendFactor = .zero
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
        }
        splatPipeline = try device.makeRenderPipelineState(descriptor: splatDescriptor)

        let compositeDescriptor = MTLRenderPipelineDescriptor()
        compositeDescriptor.vertexFunction = try function("splat_fullscreen_vertex")
        compositeDescriptor.fragmentFunction = try function("splat_composite_fragment")
        compositeDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        compositePipeline = try device.makeRenderPipelineState(descriptor: compositeDescriptor)

        fullscreenVertexFunction = try function("splat_fullscreen_vertex")
        overlayFragmentFunction = try function("splat_overlay_composite_fragment")
    }

    func encode(
        commandBuffer: MTLCommandBuffer,
        gaussians: MTLBuffer,
        count: Int,
        time: Float,
        view: simd_float4x4,
        drawable: MTLTexture,
        weightGain: Float = 1.0
    ) throws {
        let width = drawable.width
        let height = drawable.height
        guard width > 0, height > 0 else { return }
        if textureSize.width != width || textureSize.height != height || accumTexture == nil {
            guard let accum = makeTarget(width: width, height: height),
                  let trans = makeTarget(width: width, height: height) else {
                throw SplatRenderError.texture
            }
            accumTexture = accum
            transTexture = trans
            textureSize = (width, height)
        }
        guard let accumTexture, let transTexture else { throw SplatRenderError.texture }

        let focal = Float(height) * 0.5 / tan(55.0 * Float.pi / 180.0 * 0.5)
        var uniforms = SplatUniforms(
            view: view,
            viewportFocal: SIMD4<Float>(Float(width), Float(height), focal, time),
            params: SIMD4<Float>(weightGain, 0, 0, 0)
        )

        let splatPass = MTLRenderPassDescriptor()
        splatPass.colorAttachments[0].texture = accumTexture
        splatPass.colorAttachments[0].loadAction = .clear
        splatPass.colorAttachments[0].storeAction = .store
        splatPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        splatPass.colorAttachments[1].texture = transTexture
        splatPass.colorAttachments[1].loadAction = .clear
        splatPass.colorAttachments[1].storeAction = .store
        splatPass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let splatEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: splatPass) else { return }
        splatEncoder.setRenderPipelineState(splatPipeline)
        splatEncoder.setVertexBuffer(gaussians, offset: 0, index: 0)
        splatEncoder.setVertexBytes(&uniforms, length: MemoryLayout<SplatUniforms>.stride, index: 1)
        splatEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<SplatUniforms>.stride, index: 1)
        splatEncoder.drawPrimitives(
            type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count
        )
        splatEncoder.endEncoding()

        let compositePass = MTLRenderPassDescriptor()
        compositePass.colorAttachments[0].texture = drawable
        compositePass.colorAttachments[0].loadAction = .clear
        compositePass.colorAttachments[0].storeAction = .store
        compositePass.colorAttachments[0].clearColor = MTLClearColor(red: 0.01, green: 0.01, blue: 0.02, alpha: 1)
        guard let compositeEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: compositePass) else { return }
        compositeEncoder.setRenderPipelineState(compositePipeline)
        compositeEncoder.setFragmentTexture(accumTexture, index: 0)
        compositeEncoder.setFragmentTexture(transTexture, index: 1)
        compositeEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<SplatUniforms>.stride, index: 1)
        compositeEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        compositeEncoder.endEncoding()
    }

    private func makeTarget(width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    /// AR overlay path used inside `ARView.renderCallbacks.postProcess`.
    /// Splat accumulation happens at `internalWidth × internalHeight`; the
    /// overlay pass samples those targets and the AR camera colour at full
    /// output resolution.
    func encodeOverlay(
        commandBuffer: MTLCommandBuffer,
        gaussians: MTLBuffer,
        count: Int,
        time: Float,
        view: simd_float4x4,
        projection: simd_float4x4,
        sourceColor: MTLTexture,
        targetColor: MTLTexture,
        renderScale: CGFloat,
        effectAge: Float = 0,
        effectActive: Bool = false
    ) throws {
        let fullWidth = targetColor.width
        let fullHeight = targetColor.height
        guard fullWidth > 0, fullHeight > 0 else { return }
        let scale = max(0.1, min(1.0, renderScale))
        let internalWidth = max(2, Int((Double(fullWidth) * scale).rounded()))
        let internalHeight = max(2, Int((Double(fullHeight) * scale).rounded()))
        if textureSize.width != internalWidth || textureSize.height != internalHeight || accumTexture == nil {
            guard let accum = makeTarget(width: internalWidth, height: internalHeight),
                  let trans = makeTarget(width: internalWidth, height: internalHeight) else {
                throw SplatRenderError.texture
            }
            accumTexture = accum
            transTexture = trans
            textureSize = (internalWidth, internalHeight)
        }
        guard let accumTexture, let transTexture else { throw SplatRenderError.texture }
        let focal = projection.columns.0.x * Float(internalWidth) * 0.5
        var uniforms = SplatUniforms(
            view: view,
            viewportFocal: SIMD4<Float>(Float(internalWidth), Float(internalHeight), focal, time),
            params: SIMD4<Float>(1, max(0, effectAge), effectActive ? 1 : 0, 0)
        )

        let splatPass = MTLRenderPassDescriptor()
        splatPass.colorAttachments[0].texture = accumTexture
        splatPass.colorAttachments[0].loadAction = .clear
        splatPass.colorAttachments[0].storeAction = .store
        splatPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        splatPass.colorAttachments[1].texture = transTexture
        splatPass.colorAttachments[1].loadAction = .clear
        splatPass.colorAttachments[1].storeAction = .store
        splatPass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let splatEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: splatPass) else { return }
        splatEncoder.setRenderPipelineState(splatPipeline)
        splatEncoder.setVertexBuffer(gaussians, offset: 0, index: 0)
        splatEncoder.setVertexBytes(&uniforms, length: MemoryLayout<SplatUniforms>.stride, index: 1)
        splatEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<SplatUniforms>.stride, index: 1)
        splatEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
        splatEncoder.endEncoding()

        let overlayPass = MTLRenderPassDescriptor()
        overlayPass.colorAttachments[0].texture = targetColor
        overlayPass.colorAttachments[0].loadAction = .clear
        overlayPass.colorAttachments[0].storeAction = .store
        overlayPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        let overlayState = try overlayPipeline(for: targetColor.pixelFormat)
        guard let overlayEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: overlayPass) else { return }
        overlayEncoder.setRenderPipelineState(overlayState)
        overlayEncoder.setFragmentTexture(accumTexture, index: 0)
        overlayEncoder.setFragmentTexture(transTexture, index: 1)
        overlayEncoder.setFragmentTexture(sourceColor, index: 2)
        overlayEncoder.setFragmentBytes(&uniforms, length: MemoryLayout<SplatUniforms>.stride, index: 1)
        overlayEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        overlayEncoder.endEncoding()
    }

    /// ARView may hand us an HDR / extended-range target (especially on Retina
    /// devices). The overlay pipeline must match its pixel format exactly;
    /// otherwise release Metal can write channel-swizzled garbage without
    /// throwing from our encoder.
    private func overlayPipeline(for pixelFormat: MTLPixelFormat) throws -> MTLRenderPipelineState {
        if let cached = overlayPipelines[pixelFormat.rawValue] { return cached }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = fullscreenVertexFunction
        descriptor.fragmentFunction = overlayFragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        overlayPipelines[pixelFormat.rawValue] = pipeline
        return pipeline
    }
}

@MainActor
final class SplatLabController: NSObject, ObservableObject, MTKViewDelegate {
    let mtkView: MTKView
    @Published var selectedCount: Int = 20_000 {
       didSet {
           if oldValue != selectedCount { rebuildGaussians() }
        }
    }
    @Published var renderScale: CGFloat = 1.0 {
        didSet {
            if oldValue != renderScale { resetStats() }
        }
    }
    @Published private(set) var fps: Double = 0
    @Published private(set) var gpuMilliseconds: Double = 0
    @Published private(set) var cpuMilliseconds: Double = 0
    @Published private(set) var resolutionText = "—"
    @Published private(set) var nativeResolutionText = "—"
    @Published private(set) var errorText: String?

    private let device: MTLDevice?
    private let core: SplatRenderCore?
    private var gaussianBuffer: MTLBuffer?
    private var gaussianCount = 0
    private var completedFrames = 0
    private var fpsWindowStart: CFTimeInterval = 0
    private var gpuEMA = 0.0
    private var cpuEMA = 0.0

    override init() {
        let metalDevice = MTLCreateSystemDefaultDevice()
        device = metalDevice
        let view = MTKView(frame: .zero, device: metalDevice)
        mtkView = view
        if let metalDevice {
            core = try? SplatRenderCore(device: metalDevice)
        } else {
            core = nil
        }
        super.init()
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.autoResizeDrawable = false
        view.clearColor = MTLClearColor(red: 0.01, green: 0.01, blue: 0.02, alpha: 1)
        view.contentMode = .scaleAspectFill
        if metalDevice == nil {
            errorText = "此设备没有可用的 Metal GPU"
        } else if core == nil {
            errorText = "Metal 管线或 shader 编译失败"
        }
        rebuildGaussians()
    }

    private func rebuildGaussians() {
        guard let device else { return }
        let data = SplatSample.generate(count: selectedCount)
        let byteCount = data.count * MemoryLayout<SplatGPU>.stride
        gaussianBuffer = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: byteCount, options: .storageModeShared)
        }
        gaussianCount = data.count
        resetStats()
    }

    private func resetStats() {
        fps = 0
        gpuMilliseconds = 0
        cpuMilliseconds = 0
        completedFrames = 0
        fpsWindowStart = 0
        gpuEMA = 0
        cpuEMA = 0
    }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    nonisolated func draw(in view: MTKView) {
        MainActor.assumeIsolated {
            self.drawFrame(in: view)
        }
    }

    private func drawFrame(in view: MTKView) {
        let now = CACurrentMediaTime()
        applyRenderSize(to: view)

        guard let core, let gaussianBuffer, gaussianCount > 0,
              let drawable = view.currentDrawable,
              let commandBuffer = core.queue.makeCommandBuffer() else {
            return
        }
        let start = CACurrentMediaTime()
        let t = Float(now.truncatingRemainder(dividingBy: 3600))
        let yaw = t * 0.42
        let eye = SIMD3<Float>(sin(yaw) * 4.3, 0.35 + 0.20 * sin(t * 0.40), cos(yaw) * 4.3)
        let viewMatrix = Self.lookAt(eye: eye, target: SIMD3<Float>(0, 0.08, 0), up: SIMD3<Float>(0, 1, 0))
        do {
            try core.encode(
                commandBuffer: commandBuffer, gaussians: gaussianBuffer,
                count: gaussianCount, time: t, view: viewMatrix,
                drawable: drawable.texture
            )
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        commandBuffer.present(drawable)
        let submitMilliseconds = (CACurrentMediaTime() - start) * 1000
        commandBuffer.addCompletedHandler { [weak self] completed in
            let gpu = max(0, completed.gpuEndTime - completed.gpuStartTime) * 1000
            Task { @MainActor [weak self] in
                self?.recordCompletion(gpuMilliseconds: gpu, cpuMilliseconds: submitMilliseconds)
            }
        }
        commandBuffer.commit()
    }

    private func recordCompletion(gpuMilliseconds sampleGPU: Double, cpuMilliseconds sampleCPU: Double) {
        let now = CACurrentMediaTime()
        cpuEMA = cpuEMA == 0 ? sampleCPU : cpuEMA * 0.85 + sampleCPU * 0.15
        self.cpuMilliseconds = cpuEMA
        if sampleGPU.isFinite, sampleGPU >= 0 {
            gpuEMA = gpuEMA == 0 ? sampleGPU : gpuEMA * 0.85 + sampleGPU * 0.15
            self.gpuMilliseconds = gpuEMA
        }
        completedFrames += 1
        if fpsWindowStart == 0 { fpsWindowStart = now }
        let elapsed = now - fpsWindowStart
        if elapsed >= 0.5 {
            fps = Double(completedFrames) / elapsed
            completedFrames = 0
            fpsWindowStart = now
        }
    }

    private func applyRenderSize(to view: MTKView) {
        let bounds = view.bounds.size
        guard bounds.width > 2, bounds.height > 2 else { return }
        let displayScale = view.window?.screen.scale ?? view.traitCollection.displayScale
        let nativeWidth = max(2, Int((bounds.width * displayScale).rounded()))
        let nativeHeight = max(2, Int((bounds.height * displayScale).rounded()))
        let width = max(2, Int((Double(nativeWidth) * renderScale).rounded()))
        let height = max(2, Int((Double(nativeHeight) * renderScale).rounded()))
        let target = CGSize(width: width, height: height)
        if Int(view.drawableSize.width) != width || Int(view.drawableSize.height) != height {
            view.drawableSize = target
        }
        let nativeText = "\(nativeWidth)×\(nativeHeight)"
        let drawText = "\(width)×\(height)"
        if nativeResolutionText != nativeText { nativeResolutionText = nativeText }
        if resolutionText != drawText { resolutionText = drawText }
    }

    private static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let z = simd_normalize(eye - target)
        let x = simd_normalize(simd_cross(up, z))
        let y = simd_cross(z, x)
        return simd_float4x4(
            SIMD4<Float>(x.x, y.x, z.x, 0),
            SIMD4<Float>(x.y, y.y, z.y, 0),
            SIMD4<Float>(x.z, y.z, z.z, 0),
            SIMD4<Float>(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)
        )
    }
}
