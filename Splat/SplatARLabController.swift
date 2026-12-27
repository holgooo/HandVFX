import Foundation
import SwiftUI
import Metal
import QuartzCore
import simd
@preconcurrency import ARKit
@preconcurrency import RealityKit
@preconcurrency import Vision

enum SplatAREffectMode: String, CaseIterable, Identifiable {
    case orb
    case burst

    var id: String { rawValue }
    var title: String {
        switch self {
        case .orb: return "静态高斯球"
        case .burst: return "虚式·茈余烬"
        }
    }
}

/// Combined budget probe: ARWorldTracking + horizontal plane detection + ARView
/// camera + Vision hand pose every ~33ms + splats composited in ARView's own
/// post-process command buffer. No scene reconstruction/occlusion, MLP or
/// anisotropic real asset yet.
@MainActor
final class SplatARLabController: NSObject, ObservableObject, ARSessionDelegate {
    let arView: ARView

    @Published var selectedCount: Int = 100_000 {
        didSet {
            if oldValue != selectedCount { rebuildGaussians() }
        }
    }
    @Published var renderScale: CGFloat = 0.75 {
        didSet {
            if oldValue != renderScale {
                bridge.setRenderScale(renderScale)
                updateResolutionText()
            }
        }
    }
    @Published var heavyAREnabled = true {
        didSet {
            if oldValue != heavyAREnabled, didStart { restartARSession() }
        }
    }
    @Published var effectMode: SplatAREffectMode = .orb {
        didSet {
            if oldValue != effectMode {
                rebuildGaussians()
            }
        }
    }
    @Published private(set) var fps: Double = 0
    @Published private(set) var gpuMilliseconds: Double = 0
    @Published private(set) var cpuMilliseconds: Double = 0
    @Published private(set) var handVisible = false
    @Published private(set) var handConfidence: Float = 0
    @Published private(set) var resolutionText = "—"
    @Published private(set) var nativeResolutionText = "—"
    @Published private(set) var errorText: String?
    @Published private(set) var sceneModeText = "—"

    private let bridge = SplatPostProcessBridge()
    private let device: MTLDevice?
    private let core: SplatRenderCore?
    private var gaussianBuffer: MTLBuffer?
    private var gaussianCount = 0
    private var didStart = false
    private var lastStatsPublish: CFTimeInterval = 0
    private var lastHandRequest: TimeInterval = 0
    private var lastHandTimestamp: TimeInterval = 0
    private var burstStartTime: CFTimeInterval = 0
    private var handBusy = false
    private let handQueue = DispatchQueue(label: "com.handvfx.splatAR.hand", qos: .userInitiated)

    override init() {
        let metalDevice = MTLCreateSystemDefaultDevice()
        device = metalDevice
        arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        if let metalDevice {
            core = try? SplatRenderCore(device: metalDevice)
        } else {
            core = nil
        }
        super.init()
        arView.session.delegate = self
        bridge.attach(core: core)
        bridge.setRenderScale(renderScale)
        arView.renderCallbacks.postProcess = { [bridge] context in
            bridge.render(context: context)
        }
        if metalDevice == nil {
            errorText = "此设备没有可用的 Metal GPU"
        } else if core == nil {
            errorText = "Metal 管线或 shader 编译失败"
        }
        rebuildGaussians()
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        restartARSession()
    }

    private func restartARSession() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        configuration.environmentTexturing = .automatic
        configuration.isLightEstimationEnabled = true
        var features = ["水平平面"]
        if heavyAREnabled {
            arView.environment.sceneUnderstanding.options.insert(.occlusion)
            arView.environment.sceneUnderstanding.options.insert(.collision)
            if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
                configuration.sceneReconstruction = .meshWithClassification
                features.append("网格")
            }
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                configuration.frameSemantics.insert(.sceneDepth)
                features.append("深度")
            }
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
                configuration.frameSemantics.insert(.personSegmentationWithDepth)
                features.append("人物分割")
            }
            features.append("遮挡")
        } else {
            arView.environment.sceneUnderstanding.options.remove(.occlusion)
            arView.environment.sceneUnderstanding.options.remove(.collision)
            features.append("无遮挡")
        }
        sceneModeText = features.joined(separator: "+")
        bridge.resetStats()
        fps = 0
        gpuMilliseconds = 0
        cpuMilliseconds = 0
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        arView.session.pause()
        arView.renderCallbacks.postProcess = nil
    }

    private func rebuildGaussians() {
        guard let device else { return }
        let data = effectMode == .burst
            ? SplatBurstSample.generate(count: selectedCount)
            : SplatSample.generate(count: selectedCount)
        gaussianBuffer = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(
                bytes: base, length: data.count * MemoryLayout<SplatGPU>.stride,
                options: .storageModeShared
            )
        }
        gaussianCount = data.count
        bridge.setGaussians(gaussianBuffer, count: gaussianCount)
        if effectMode == .burst { burstStartTime = CACurrentMediaTime() }
        fps = 0
        gpuMilliseconds = 0
        cpuMilliseconds = 0
    }

    func retriggerBurst() {
        guard effectMode == .burst else {
            effectMode = .burst
            return
        }
        burstStartTime = CACurrentMediaTime()
        bridge.resetStats()
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.handleFrame(frame) }
    }

    private func handleFrame(_ frame: ARFrame) {
        let now = frame.timestamp
        let bounds = arView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return }

        // Camera-relative object at 3m: AR camera pose is still used for view
        // and intrinsics, while the probe orb stays centred for easy comparison.
        var translation = matrix_identity_float4x4
        translation.columns.3 = SIMD4<Float>(0, 0, -3.0, 1)
        let overlayView = simd_mul(translation, simd_inverse(frame.camera.transform))
        let projection = frame.camera.projectionMatrix(
            for: .portrait, viewportSize: bounds, zNear: 0.01, zFar: 100
        )
        let burstActive = effectMode == .burst
        let burstAge = burstActive ? Float(max(0, CACurrentMediaTime() - burstStartTime)) : 0
        bridge.updateFrame(
            view: overlayView, projection: projection, time: Float(now),
            effectAge: burstAge, effectActive: burstActive
        )

        if now - lastStatsPublish >= 0.5 {
            lastStatsPublish = now
            let stats = bridge.snapshot()
            fps = stats.fps
            gpuMilliseconds = stats.gpuMilliseconds
            cpuMilliseconds = stats.cpuMilliseconds
            if let error = stats.error { errorText = error }
            updateResolutionText()
        }
        if handVisible, now - lastHandTimestamp > 0.5 {
            handVisible = false
            handConfidence = 0
        }

        if now - lastHandRequest >= 1.0 / 30.0, !handBusy {
            handBusy = true
            lastHandRequest = now
            let pixelBuffer = frame.capturedImage
            let timestamp = now
            handQueue.async { [weak self] in
                let observation = Self.detectHand(in: pixelBuffer)
                Task { @MainActor [weak self] in
                    self?.finishHand(observation, timestamp: timestamp)
                }
            }
        }
    }

    private func finishHand(_ observation: VNHumanHandPoseObservation?, timestamp: TimeInterval) {
        handBusy = false
        guard let observation, let recognized = try? observation.recognizedPoints(.all) else { return }
        guard let wrist = recognized[.wrist], let middleMCP = recognized[.middleMCP],
              wrist.confidence > 0.15, middleMCP.confidence > 0.15 else { return }
        let palmNames: [VNHumanHandPoseObservation.JointName] = [.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP]
        let tipNames: [VNHumanHandPoseObservation.JointName] = [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
        var palmWeight = 0.0
        var tipCount = 0.0
        for name in palmNames where (recognized[name]?.confidence ?? 0) > 0.15 { palmWeight += 1 }
        for name in tipNames where (recognized[name]?.confidence ?? 0) > 0.15 { tipCount += 1 }
        guard palmWeight >= 2, tipCount >= 3 else { return }
        let confidence = max(
            Float(observation.confidence),
            Float((wrist.confidence + middleMCP.confidence) * 0.5)
        )
        handConfidence = confidence
        handVisible = true
        lastHandTimestamp = timestamp
    }

    nonisolated private static func detectHand(in pixelBuffer: CVPixelBuffer) -> VNHumanHandPoseObservation? {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 1
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
        do {
            try handler.perform([request])
            return request.results?.first
        } catch {
            return nil
        }
    }

    private func updateResolutionText() {
        let displayScale = arView.window?.screen.scale ?? arView.traitCollection.displayScale
        let nativeWidth = max(2, Int((arView.bounds.width * displayScale).rounded()))
        let nativeHeight = max(2, Int((arView.bounds.height * displayScale).rounded()))
        nativeResolutionText = "\(nativeWidth)×\(nativeHeight)"
        let renderWidth = max(2, Int((Double(nativeWidth) * renderScale).rounded()))
        let renderHeight = max(2, Int((Double(nativeHeight) * renderScale).rounded()))
        resolutionText = "\(renderWidth)×\(renderHeight)"
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.errorText = "AR 会话失败：\(error.localizedDescription)"
        }
    }
}
