import Foundation
import Metal
import QuartzCore
import simd
@preconcurrency import ARKit
@preconcurrency import RealityKit

/// Thread-safe bridge between the main-actor AR controller and ARView's
/// nonisolated post-process callback. All Metal objects are created/owned by
/// SplatRenderCore; only this bridge reads them from the render callback.
final class SplatPostProcessBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var core: SplatRenderCore?
    private var gaussianBuffer: MTLBuffer?
    private var gaussianCount = 0
    private var renderScale: CGFloat = 0.75
    private var viewMatrix = matrix_identity_float4x4
    private var projectionMatrix = matrix_identity_float4x4
    private var time: Float = 0
    private var effectAge: Float = 0
    private var effectActive = false

    private var completedFrames = 0
    private var fpsWindowStart: CFTimeInterval = 0
    private var fpsValue = 0.0
    private var gpuEMA = 0.0
    private var cpuEMA = 0.0
    private var renderError: String?

    func attach(core: SplatRenderCore?) {
        lock.lock()
        self.core = core
        self.renderError = nil
        resetStatsLocked()
        lock.unlock()
    }

    func setGaussians(_ buffer: MTLBuffer?, count: Int) {
        lock.lock()
        gaussianBuffer = buffer
        gaussianCount = count
        resetStatsLocked()
        lock.unlock()
    }

    func setRenderScale(_ scale: CGFloat) {
        lock.lock()
        renderScale = scale
        resetStatsLocked()
        lock.unlock()
    }

    func updateFrame(
        view: simd_float4x4, projection: simd_float4x4, time: Float,
        effectAge: Float = 0, effectActive: Bool = false
    ) {
        lock.lock()
        viewMatrix = view
        projectionMatrix = projection
        self.time = time
        self.effectAge = effectAge
        self.effectActive = effectActive
        lock.unlock()
    }

    func resetStats() {
        lock.lock()
        resetStatsLocked()
        lock.unlock()
    }

    func render(context: ARView.PostProcessContext) {
        lock.lock()
        let core = self.core
        let buffer = gaussianBuffer
        let count = gaussianCount
        let view = viewMatrix
        let projection = projectionMatrix
        let frameTime = time
        let scale = renderScale
        let burstAge = effectAge
        let burstActive = effectActive
        lock.unlock()
        guard let core, let buffer, count > 0 else { return }

        let start = CACurrentMediaTime()
        let outputTexture: MTLTexture
        if context.device.supportsFamily(.apple2) {
            outputTexture = context.targetColorTexture
        } else if let fallback = context.targetColorTexture.makeTextureView(pixelFormat: .bgra8Unorm) {
            outputTexture = fallback
        } else {
            return
        }
        do {
            try core.encodeOverlay(
                commandBuffer: context.commandBuffer,
                gaussians: buffer, count: count, time: frameTime,
                view: view, projection: projection,
                sourceColor: context.sourceColorTexture,
                targetColor: outputTexture,
                renderScale: scale,
                effectAge: burstAge,
                effectActive: burstActive
            )
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lock.lock()
            renderError = message
            lock.unlock()
            return
        }
        let cpuMilliseconds = (CACurrentMediaTime() - start) * 1000
        context.commandBuffer.addCompletedHandler { [weak self] buffer in
            let gpu = max(0, buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            self?.recordCompletion(gpuMilliseconds: gpu, cpuMilliseconds: cpuMilliseconds)
        }
    }

    func snapshot() -> (fps: Double, gpuMilliseconds: Double, cpuMilliseconds: Double, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (fpsValue, gpuEMA, cpuEMA, renderError)
    }

    private func resetStatsLocked() {
        completedFrames = 0
        fpsWindowStart = 0
        fpsValue = 0
        gpuEMA = 0
        cpuEMA = 0
    }

    private func recordCompletion(gpuMilliseconds sampleGPU: Double, cpuMilliseconds sampleCPU: Double) {
        let now = CACurrentMediaTime()
        lock.lock()
        cpuEMA = cpuEMA == 0 ? sampleCPU : cpuEMA * 0.85 + sampleCPU * 0.15
        if sampleGPU.isFinite, sampleGPU >= 0 {
            gpuEMA = gpuEMA == 0 ? sampleGPU : gpuEMA * 0.85 + sampleGPU * 0.15
        }
        completedFrames += 1
        if fpsWindowStart == 0 { fpsWindowStart = now }
        let elapsed = now - fpsWindowStart
        if elapsed >= 0.5 {
            fpsValue = Double(completedFrames) / elapsed
            completedFrames = 0
            fpsWindowStart = now
        }
        lock.unlock()
    }
}
