import Foundation
import SwiftUI
import UIKit
import Metal
import QuartzCore
import simd
import CoreVideo
import ReplayKit
@preconcurrency import ARKit
@preconcurrency import RealityKit

/// AR fireworks lab: scan a room once, drag a ground point, then play a
/// fountain firework. The firework lights the real surfaces with the shared
/// dense-depth lighting pipeline (diffuse, GGX specular, shadows, SSR) and is
/// drawn as a separate particle overlay that the SSR pass also reflects.
@MainActor
final class FireworksLabController: NSObject, ObservableObject, ARSessionDelegate {
    let arView: ARView
    @Published private(set) var meshAnchorCount = 0
    @Published private(set) var meshTriangles = 0
    @Published private(set) var isScanComplete = false
    @Published private(set) var isFireworkPlaying = false
    @Published private(set) var hasLaunchPoint = false
    @Published private(set) var fps: Double = 0
    @Published private(set) var gpuMilliseconds: Double = 0
    @Published private(set) var particleCount = 0
    @Published private(set) var errorText: String?
    @Published private(set) var isScreenRecording = false
    @Published private(set) var isSavingRecording = false
    @Published private(set) var recordingNotice: String?

    private let bridge = EnvironmentLightingBridge()
    private let core: EnvironmentLightingCore?
    private let device: MTLDevice?
    private let simulation = FireworkSimulation()

    private var didStart = false
    private var lastPublish: CFTimeInterval = 0
    private var didInstallPostProcess = false
    private var launchPoint: SIMD3<Float>?
    private var particleBuffers: [MTLBuffer?] = [nil, nil]
    private var particleBufferIndex = 0
    private var lastTimestamp: Double?

    private var denseDepthTexture: MTLTexture?
    private var denseDepthWidth = 0
    private var denseDepthHeight = 0
    private var denseDepthValid = false
    private var depthTransformX = SIMD4<Float>.zero
    private var depthTransformY = SIMD4<Float>.zero

    override init() {
        let metalDevice = MTLCreateSystemDefaultDevice()
        device = metalDevice
        arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        if let metalDevice {
            core = try? EnvironmentLightingCore(device: metalDevice)
        } else {
            core = nil
        }
        super.init()
        arView.session.delegate = self
        bridge.attach(core: core)
        if metalDevice == nil {
            errorText = "此设备没有可用的 Metal GPU"
        } else if core == nil {
            errorText = "烟花渲染器初始化失败"
        }
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        runSession()
    }

    private func runSession() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        configuration.environmentTexturing = .automatic
        configuration.isLightEstimationEnabled = true
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    func stop() {
        if RPScreenRecorder.shared().isRecording {
            RPScreenRecorder.shared().discardRecording {}
        }
        isScreenRecording = false
        isSavingRecording = false
        arView.session.pause()
        arView.renderCallbacks.postProcess = nil
        didInstallPostProcess = false
        denseDepthValid = false
        bridge.setDepthTexture(nil)
        bridge.setFirework(nil)
        simulation.stop()
    }

    func completeScan() {
        guard let frame = arView.session.currentFrame else {
            errorText = "AR 相机尚未就绪"
            return
        }
        let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
        let environment = EnvironmentMesh(anchors: anchors, maxTriangles: 80_000)
        guard !environment.indices.isEmpty, environment.triangleCount >= 20,
              let device else {
            errorText = "还没有足够的房间网格。请先缓慢移动手机扫描 3–10 秒。"
            return
        }
        let positionsBuffer = environment.positions.withUnsafeBytes { raw -> MTLBuffer? in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        let normalsBuffer = environment.normals.withUnsafeBytes { raw -> MTLBuffer? in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        let materialsBuffer = environment.materials.withUnsafeBytes { raw -> MTLBuffer? in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        let indicesBuffer = environment.indices.withUnsafeBytes { raw -> MTLBuffer? in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        guard let positionsBuffer, let normalsBuffer, let materialsBuffer, let indicesBuffer else {
            errorText = "无法创建环境网格 GPU 缓冲"
            return
        }
        let mesh = EnvironmentLightingMeshBuffers(
            positions: positionsBuffer, normals: normalsBuffer, materials: materialsBuffer,
            indices: indicesBuffer, indexCount: environment.indices.count
        )
        bridge.setMesh(mesh)
        bridge.resetStats()
        if !didInstallPostProcess {
            didInstallPostProcess = true
            arView.renderCallbacks.postProcess = { [bridge] context in
                bridge.render(context: context)
            }
        }
        meshTriangles = environment.triangleCount
        meshAnchorCount = anchors.count
        isScanComplete = true
        isFireworkPlaying = false
        lastTimestamp = nil
        errorText = nil
        placeInitialPoint()
    }

    func restartScan() {
        guard !isScreenRecording, !isSavingRecording else { return }
        isScanComplete = false
        isFireworkPlaying = false
        hasLaunchPoint = false
        launchPoint = nil
        simulation.stop()
        simulation.markerPoint = nil
        arView.renderCallbacks.postProcess = nil
        didInstallPostProcess = false
        bridge.setMesh(nil)
        bridge.setFirework(nil)
        bridge.setDepthTexture(nil)
        bridge.resetStats()
        denseDepthValid = false
        particleBuffers = [nil, nil]
        particleBufferIndex = 0
        lastTimestamp = nil
        meshAnchorCount = 0
        meshTriangles = 0
        particleCount = 0
        fps = 0
        gpuMilliseconds = 0
        errorText = nil
        runSession()
    }

    func playFireworks() {
        guard let launchPoint else {
            errorText = "请先在画面上拖动选择地面落点。"
            return
        }
        guard !simulation.isRunning else { return }
        simulation.markerPoint = launchPoint
        simulation.start(at: launchPoint)
        isFireworkPlaying = true
        errorText = nil
    }

    // MARK: - Screen recording (ReplayKit)

    /// Toggles a ReplayKit screen recording of the AR fireworks view. Recording
    /// captures the final post-processed AR image (fireworks, dynamic lighting,
    /// shadows and reflections), not just the raw camera feed. When stopped the
    /// movie is saved to Photos with the existing add-only PhotoSaver flow.
    func toggleScreenRecording() {
        guard isScanComplete, !isSavingRecording else { return }
        if isScreenRecording {
            stopScreenRecording()
        } else {
            startScreenRecording()
        }
    }

    private func startScreenRecording() {
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable else {
            errorText = "此设备暂不支持屏幕录制"
            return
        }
        recorder.isMicrophoneEnabled = false
        recorder.isCameraEnabled = false
        errorText = nil
        recorder.startRecording { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    self.errorText = "无法开始录制：\(error.localizedDescription)"
                    self.isScreenRecording = false
                } else {
                    self.isScreenRecording = true
                    self.errorText = nil
                }
            }
        }
    }

    private func stopScreenRecording() {
        guard isScreenRecording, !isSavingRecording else { return }
        isSavingRecording = true
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandVFX-fireworks-\(UUID().uuidString).mov")
        RPScreenRecorder.shared().stopRecording(withOutput: url) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isScreenRecording = false
                if let error {
                    self.isSavingRecording = false
                    self.errorText = "录制保存失败：\(error.localizedDescription)"
                    return
                }
                do {
                    try await PhotoSaver.saveVideo(at: url)
                    try? FileManager.default.removeItem(at: url)
                    self.recordingNotice = "已保存到相册"
                    let notice = self.recordingNotice
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        if self?.recordingNotice == notice { self?.recordingNotice = nil }
                    }
                } catch {
                    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.errorText = "录制文件已生成，但未能写入相册：\(detail)"
                }
                self.isSavingRecording = false
            }
        }
    }

    /// Called by the SwiftUI drag gesture. The point snaps onto a detected
    /// horizontal plane (or, if unavailable, the real LiDAR surface under the
    /// finger), so the firework base stays on the ground.
    func moveLaunchPoint(toViewPoint viewPoint: CGPoint) {
        guard isScanComplete, !simulation.isRunning else { return }
        guard let point = groundPoint(at: viewPoint) else { return }
        setLaunchPoint(point)
    }

    private func setLaunchPoint(_ point: SIMD3<Float>) {
        launchPoint = point
        simulation.markerPoint = point
        hasLaunchPoint = true
        errorText = nil
    }

    private func placeInitialPoint() {
        let bounds = arView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return }
        // Prefer lower parts of the screen so the first placement lands on the
        // floor a few metres ahead instead of far down a corridor.
        for fraction in [0.78, 0.72, 0.66, 0.60, 0.54, 0.48] as [CGFloat] {
            let candidate = CGPoint(x: bounds.width / 2, y: bounds.height * fraction)
            if let point = groundPoint(at: candidate) {
                setLaunchPoint(point)
                return
            }
        }
        hasLaunchPoint = false
        errorText = "没有找到可放置烟花的地面，请在画面中拖动选择地面位置。"
    }

    private func groundPoint(at viewPoint: CGPoint) -> SIMD3<Float>? {
        let bounds = arView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let clamped = CGPoint(
            x: min(max(viewPoint.x, 0), bounds.width),
            y: min(max(viewPoint.y, 0), bounds.height)
        )
        let cameraPosition = currentCameraPosition()
        let targets: [ARRaycastQuery.Target] = [.existingPlaneGeometry, .estimatedPlane]
        for target in targets {
            if let hit = arView.raycast(from: clamped, allowing: target, alignment: .horizontal).first {
                let col = hit.worldTransform.columns.3
                let point = SIMD3<Float>(col.x, col.y, col.z)
                if simd_distance(point, cameraPosition) < 12 {
                    return point
                }
            }
        }
        if let depthPoint = denseDepthWorldPoint(atViewPoint: clamped) {
            return depthPoint
        }
        return fallbackGroundPoint(at: clamped)
    }

    private func currentCameraPosition() -> SIMD3<Float> {
        guard let camera = arView.session.currentFrame?.camera.transform else { return .zero }
        return SIMD3<Float>(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
    }

    private func fallbackGroundPoint(at viewPoint: CGPoint) -> SIMD3<Float>? {
        guard let frame = arView.session.currentFrame else { return nil }
        let bounds = arView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let orientation = currentInterfaceOrientation()
        let projection = frame.camera.projectionMatrix(
            for: orientation, viewportSize: bounds, zNear: 0.01, zFar: 50
        )
        let viewMatrix = frame.camera.viewMatrix(for: orientation)
        let worldFromView = simd_inverse(viewMatrix)
        let ndcX = Float(viewPoint.x / bounds.width * 2 - 1)
        let ndcY = Float(1 - viewPoint.y / bounds.height * 2)
        let viewDirection = SIMD3<Float>(
            ndcX / projection.columns.0.x,
            ndcY / projection.columns.1.y,
            -1
        )
        let worldDirection4 = worldFromView * SIMD4<Float>(viewDirection, 0)
        let direction = simd_normalize(SIMD3<Float>(worldDirection4.x, worldDirection4.y, worldDirection4.z))
        let cameraPosition = currentCameraPosition()
        guard direction.y < -0.02 else { return nil }
        let planeY = cameraPosition.y - 1.35
        let distance = (planeY - cameraPosition.y) / direction.y
        guard distance > 0.2, distance < 8 else { return nil }
        return cameraPosition + direction * distance
    }

    private func denseDepthWorldPoint(atViewPoint point: CGPoint) -> SIMD3<Float>? {
        guard let frame = arView.session.currentFrame,
              let depthMap = frame.sceneDepth?.depthMap,
              CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }
        let bounds = arView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let orientation = currentInterfaceOrientation()
        let display = frame.displayTransform(for: orientation, viewportSize: bounds)
        let determinant = display.a * display.d - display.b * display.c
        guard abs(determinant) > 1e-6 else { return nil }
        let viewUV = CGPoint(x: point.x / bounds.width, y: point.y / bounds.height)
        let imageUV = viewUV.applying(display.inverted())
        guard imageUV.x >= 0, imageUV.x <= 1, imageUV.y >= 0, imageUV.y <= 1 else { return nil }
        guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let px = min(width - 1, max(0, Int(imageUV.x * CGFloat(width))))
        let py = min(height - 1, max(0, Int(imageUV.y * CGFloat(height))))
        let row = base.advanced(by: py * CVPixelBufferGetBytesPerRow(depthMap))
            .assumingMemoryBound(to: Float32.self)
        let depth = row[px]
        guard depth.isFinite, depth > 0.08, depth < 6.5 else { return nil }
        let projection = frame.camera.projectionMatrix(
            for: orientation, viewportSize: bounds, zNear: 0.01, zFar: 50
        )
        let viewMatrix = frame.camera.viewMatrix(for: orientation)
        let ndcX = Float(viewUV.x * 2 - 1)
        let ndcY = Float(1 - viewUV.y * 2)
        let viewPosition = SIMD3<Float>(
            ndcX * depth / projection.columns.0.x,
            ndcY * depth / projection.columns.1.y,
            -depth
        )
        let world = simd_inverse(viewMatrix) * SIMD4<Float>(viewPosition, 1)
        return SIMD3<Float>(world.x, world.y, world.z)
    }

    // MARK: - Per-frame update

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.handleFrame(frame) }
    }

    private func handleFrame(_ frame: ARFrame) {
        let now = CACurrentMediaTime()
        if !isScanComplete {
            if now - lastPublish >= 0.25 {
                lastPublish = now
                let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
                meshAnchorCount = anchors.count
                meshTriangles = anchors.reduce(0) { $0 + $1.geometry.faces.count }
            }
            return
        }
        let bounds = arView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return }
        let orientation = currentInterfaceOrientation()
        let camera = frame.camera.transform
        let cameraPosition = SIMD3<Float>(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
        let viewMatrix = frame.camera.viewMatrix(for: orientation)
        let projection = frame.camera.projectionMatrix(
            for: orientation, viewportSize: bounds, zNear: 0.01, zFar: 50
        )
        let viewProjection = projection * viewMatrix
        let worldFromView = simd_inverse(viewMatrix)
        copyDenseDepth(frame: frame, orientation: orientation, viewportSize: bounds)

        let dt: Float
        if let last = lastTimestamp {
            dt = Float(min(max(frame.timestamp - last, 0), 0.05))
        } else {
            dt = 0
        }
        lastTimestamp = frame.timestamp
        simulation.markerPoint = launchPoint
        simulation.update(dt: dt)
        if isFireworkPlaying != simulation.isRunning {
            isFireworkPlaying = simulation.isRunning
        }
        uploadParticles(cameraPosition: cameraPosition)

        let lights = simulation.lights
        func lightPosition(_ index: Int) -> SIMD4<Float> {
            guard index < lights.count else { return .zero }
            let p = lights[index].position
            return SIMD4<Float>(p.x, p.y, p.z, 0)
        }
        func lightColor(_ index: Int) -> SIMD4<Float> {
            guard index < lights.count else { return .zero }
            let c = lights[index].color
            return SIMD4<Float>(c.x, c.y, c.z, lights[index].intensity)
        }
        let uniforms = EnvironmentLightUniforms(
            viewProjection: viewProjection,
            viewMatrix: viewMatrix,
            worldFromView: worldFromView,
            cameraPosition: SIMD4<Float>(cameraPosition.x, cameraPosition.y, cameraPosition.z, 1),
            orbPositionRadius: SIMD4<Float>(0, 0, 0, 0.06),
            orbColorIntensity: .zero,
            params: SIMD4<Float>(0, projection.columns.0.x, projection.columns.1.y, 0),
            lightingParams: SIMD4<Float>(1, 1, 1, 0),
            depthTransformX: depthTransformX,
            depthTransformY: depthTransformY,
            depthParams: SIMD4<Float>(
                denseDepthValid ? 1 : 0, Float(denseDepthWidth), Float(denseDepthHeight), 0
            ),
            fireworkPos0: lightPosition(0), fireworkColor0: lightColor(0),
            fireworkPos1: lightPosition(1), fireworkColor1: lightColor(1),
            fireworkPos2: lightPosition(2), fireworkColor2: lightColor(2),
            frameParams: .zero,
            mirrorParams: SIMD4<Float>(
                simulation.isRunning ? 1 : 0,
                launchPoint?.y ?? 0,
                1.0, 0
            )
        )
        bridge.update(uniforms)

        if now - lastPublish >= 0.5 {
            lastPublish = now
            let stats = bridge.snapshot()
            fps = stats.fps
            gpuMilliseconds = stats.gpuMs
            particleCount = simulation.sparks.count + simulation.smoke.count
            if let error = stats.error { errorText = error }
        }
    }

    private func uploadParticles(cameraPosition: SIMD3<Float>) {
        guard let device else { return }
        // Back-to-front so overlapping smoke puffs blend smoothly.
        var smokeParticles = simulation.smoke
        smokeParticles.sort {
            simd_distance_squared($0.position, cameraPosition)
                > simd_distance_squared($1.position, cameraPosition)
        }
        let smokeCount = smokeParticles.count
        let otherCount = simulation.sparks.count
        guard smokeCount + otherCount > 0 else {
            bridge.setFirework(nil)
            return
        }
        var render: [FireworkParticle] = []
        render.reserveCapacity(smokeCount + otherCount)
        render.append(contentsOf: smokeParticles)
        render.append(contentsOf: simulation.sparks)
        let stride = MemoryLayout<FireworkParticle>.stride
        let length = render.count * stride
        var buffer = particleBuffers[particleBufferIndex]
        if buffer == nil || buffer!.length < length {
            var capacity = 2048
            while capacity < render.count { capacity *= 2 }
            buffer = device.makeBuffer(length: capacity * stride, options: .storageModeShared)
            particleBuffers[particleBufferIndex] = buffer
        }
        guard let buffer else {
            bridge.setFirework(nil)
            return
        }
        render.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                buffer.contents().copyMemory(from: base, byteCount: length)
            }
        }
        bridge.setFirework(
            FireworkOverlayBuffers(
                particleBuffer: buffer, smokeCount: smokeCount,
                otherCount: otherCount, enabled: true
            )
        )
        particleBufferIndex = (particleBufferIndex + 1) % 2
    }

    private func copyDenseDepth(frame: ARFrame, orientation: UIInterfaceOrientation, viewportSize: CGSize) {
        guard let depthMap = frame.sceneDepth?.depthMap,
              let device,
              CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else {
            denseDepthValid = false
            return
        }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0 else { denseDepthValid = false; return }
        if denseDepthTexture == nil || denseDepthWidth != width || denseDepthHeight != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float, width: width, height: height, mipmapped: false
            )
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .shared
            denseDepthTexture = device.makeTexture(descriptor: descriptor)
            denseDepthWidth = width
            denseDepthHeight = height
        }
        let display = frame.displayTransform(for: orientation, viewportSize: viewportSize)
        let determinant = display.a * display.d - display.b * display.c
        guard abs(determinant) > 1e-6, let texture = denseDepthTexture,
              CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else {
            denseDepthValid = false
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else {
            denseDepthValid = false
            return
        }
        let inverse = display.inverted()
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: base,
            bytesPerRow: CVPixelBufferGetBytesPerRow(depthMap)
        )
        depthTransformX = SIMD4<Float>(Float(inverse.a), Float(inverse.c), Float(inverse.tx), 0)
        depthTransformY = SIMD4<Float>(Float(inverse.b), Float(inverse.d), Float(inverse.ty), 0)
        bridge.setDepthTexture(texture)
        denseDepthValid = true
    }

    private func currentInterfaceOrientation() -> UIInterfaceOrientation {
        if let scene = arView.window?.windowScene {
            return scene.interfaceOrientation
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        return scene?.interfaceOrientation ?? .portrait
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.errorText = "AR 会话失败：\(error.localizedDescription)"
        }
    }
}
