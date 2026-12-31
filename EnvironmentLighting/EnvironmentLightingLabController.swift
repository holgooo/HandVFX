import Foundation
import SwiftUI
import UIKit
import Metal
import QuartzCore
import simd
import CoreVideo
@preconcurrency import ARKit
@preconcurrency import RealityKit

@MainActor
final class EnvironmentLightingLabController: NSObject, ObservableObject, ARSessionDelegate {
    let arView: ARView
    @Published private(set) var meshAnchorCount = 0
    @Published private(set) var meshTriangles = 0
    @Published private(set) var isLightDemoActive = false
    @Published private(set) var fps: Double = 0
    @Published private(set) var gpuMilliseconds: Double = 0
    @Published private(set) var cpuMilliseconds: Double = 0
    @Published private(set) var errorText: String?
    /// 0 = normal lighting, 1 = depth, 2 = normal, 3 = gloss/roughness G-buffer.
    @Published var gbufferDebugMode: Int = 0
    @Published var reflectionsEnabled = true
    @Published var roughnessScale: Double = 1.0
    @Published var reflectionStrength: Double = 1.0
    @Published var orbDistance: Double = 0.85 {
        didSet {
            if oldValue != orbDistance, isLightDemoActive {
                orbCameraPosition.z = -Float(orbDistance)
            }
        }
    }

    private let bridge = EnvironmentLightingBridge()
    private let core: EnvironmentLightingCore?
    private let device: MTLDevice?
    private var orbCameraPosition = SIMD3<Float>(0, 0, -0.85)
    private var dragStartPosition: SIMD3<Float>?
    private var latestProjectionX: Float = 1
    private var latestProjectionY: Float = 1
    private var didStart = false
    private var lastPublish: CFTimeInterval = 0
    private var didInstallPostProcess = false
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
            errorText = "环境光 shader 编译失败"
        }
    }

    func start() {
        guard !didStart else { return }
        didStart = true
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
        arView.session.pause()
        arView.renderCallbacks.postProcess = nil
        denseDepthValid = false
        bridge.setDepthTexture(nil)
    }

    func captureEnvironmentAndStartLightDemo() {
        guard let frame = arView.session.currentFrame else {
            errorText = "AR 相机尚未就绪"
            return
        }
        let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
        let environment = EnvironmentMesh(anchors: anchors, maxTriangles: 80_000)
        guard !environment.indices.isEmpty, environment.triangleCount >= 20,
              let device else {
            errorText = "还没有足够的房间网格。请先缓慢移动手机扫描 3–10 秒，让地面/墙面/桌面出现网格再点亮光球。"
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
        let indicesBuffer = environment.indices.withUnsafeBytes { raw -> MTLBuffer? in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared)
        }
        let materialsBuffer = environment.materials.withUnsafeBytes { raw -> MTLBuffer? in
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
        // Start the orb in front of whatever surface is at the centre of the
        // frame. A fixed 0.85 m start was often already behind a desk/window
        // and the orb was correctly hidden by the mesh — which looked like the
        // feature was broken. LiDAR centre depth gives a better default; the
        // distance slider still allows manual control.
        if let depthMap = frame.sceneDepth?.depthMap,
           let centerDepth = Self.centerDepth(of: depthMap) {
            orbDistance = Double(min(2.5, max(0.35, centerDepth - 0.25)))
        }
        orbCameraPosition = SIMD3<Float>(0, 0, -Float(orbDistance))
        dragStartPosition = nil
        isLightDemoActive = true
        errorText = nil
    }

    func restartScan() {
        isLightDemoActive = false
        arView.renderCallbacks.postProcess = nil
        didInstallPostProcess = false
        bridge.setMesh(nil)
        bridge.resetStats()
        denseDepthValid = false
        bridge.setDepthTexture(nil)
        orbCameraPosition = SIMD3<Float>(0, 0, -Float(orbDistance))
        dragStartPosition = nil
        meshTriangles = 0
        meshAnchorCount = 0
        fps = 0
        gpuMilliseconds = 0
        cpuMilliseconds = 0
        errorText = nil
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

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.handleFrame(frame) }
    }

    private func handleFrame(_ frame: ARFrame) {
        let now = CACurrentMediaTime()
        if !isLightDemoActive {
            if now - lastPublish >= 0.25 {
                lastPublish = now
                let anchors = frame.anchors.compactMap { $0 as? ARMeshAnchor }
                meshAnchorCount = anchors.count
                meshTriangles = anchors.reduce(0) { $0 + $1.geometry.faces.count }
            }
            return
        }
        let camera = frame.camera.transform
        let cameraPosition = SIMD3<Float>(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
        let bounds = arView.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return }
        // `camera.transform` uses the camera sensor's native orientation. Use
        // ARKit's oriented view matrix (it includes the sensor -> screen
        // rotation) instead of `inverse(camera.transform)`; otherwise the
        // mesh G-buffer is rotated 90 degrees in portrait and misaligned in
        // landscape.
        let orientation = currentInterfaceOrientation()
        let viewMatrix = frame.camera.viewMatrix(for: orientation)
        let projection = frame.camera.projectionMatrix(
            for: orientation, viewportSize: bounds, zNear: 0.01, zFar: 50
        )
        let viewProjection = projection * viewMatrix
        latestProjectionX = projection.columns.0.x
        latestProjectionY = projection.columns.1.y
        copyDenseDepth(frame: frame, orientation: orientation, viewportSize: bounds)
        // Orb position is authored in oriented view space (x right, y up,
        // -z forward), so convert it to world space with the same oriented
        // view matrix used for the G-buffer.
        let cameraToWorld = simd_inverse(viewMatrix)
        let orbWorld4 = cameraToWorld * SIMD4<Float>(
            orbCameraPosition.x, orbCameraPosition.y, orbCameraPosition.z, 1
        )
        let orb = SIMD3<Float>(orbWorld4.x, orbWorld4.y, orbWorld4.z)
        let uniforms = EnvironmentLightUniforms(
            viewProjection: viewProjection,
            viewMatrix: viewMatrix,
            worldFromView: cameraToWorld,
            cameraPosition: SIMD4<Float>(cameraPosition.x, cameraPosition.y, cameraPosition.z, 1),
            orbPositionRadius: SIMD4<Float>(orb.x, orb.y, orb.z, 0.12),
            orbColorIntensity: SIMD4<Float>(0.68, 0.42, 1.0, 1.4),
            params: SIMD4<Float>(1, projection.columns.0.x, projection.columns.1.y, Float(gbufferDebugMode)),
            lightingParams: SIMD4<Float>(
                reflectionsEnabled ? 1 : 0,
                Float(roughnessScale), Float(reflectionStrength), 0
            ),
            depthTransformX: depthTransformX,
            depthTransformY: depthTransformY,
            depthParams: SIMD4<Float>(
                denseDepthValid ? 1 : 0, Float(denseDepthWidth), Float(denseDepthHeight), 0
            )
        )
        bridge.update(uniforms)
        if now - lastPublish >= 0.5 {
            lastPublish = now
            let stats = bridge.snapshot()
            fps = stats.fps
            gpuMilliseconds = stats.gpuMs
            cpuMilliseconds = stats.cpuMs
            if let error = stats.error { errorText = error }
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.errorText = "AR 会话失败：\(error.localizedDescription)"
        }
    }

    func beginOrbDrag() {
        guard isLightDemoActive, dragStartPosition == nil else { return }
        dragStartPosition = orbCameraPosition
    }

    func dragOrb(translation: CGSize, viewSize: CGSize) {
        guard isLightDemoActive, let start = dragStartPosition,
              viewSize.width > 1, viewSize.height > 1 else { return }
        let depth = abs(orbCameraPosition.z)
        let dx = Float(translation.width) * 2 * depth
            / max(0.01, latestProjectionX * Float(viewSize.width))
        let dy = -Float(translation.height) * 2 * depth
            / max(0.01, latestProjectionY * Float(viewSize.height))
        orbCameraPosition = SIMD3<Float>(start.x + dx, start.y + dy, -depth)
    }

    func endOrbDrag() {
        dragStartPosition = nil
    }

    func resetOrbToCenter() {
        dragStartPosition = nil
        orbCameraPosition = SIMD3<Float>(0, 0, -Float(orbDistance))
    }

    private func currentInterfaceOrientation() -> UIInterfaceOrientation {
        if let scene = arView.window?.windowScene {
            return scene.interfaceOrientation
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        return scene?.interfaceOrientation ?? .portrait
    }

    /// Copies the current LiDAR scene depth into a small R32Float texture and
    /// computes the inverse display transform for this frame. The depth map is
    /// in camera-sensor orientation (landscape); the inverse transform maps
    /// normalized oriented viewport UV to normalized depth-map UV.
    private func copyDenseDepth(frame: ARFrame, orientation: UIInterfaceOrientation, viewportSize: CGSize) {
        guard let depthMap = frame.sceneDepth?.depthMap,
              let device,
              CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else {
            denseDepthValid = false
            return
        }
        let w = CVPixelBufferGetWidth(depthMap)
        let h = CVPixelBufferGetHeight(depthMap)
        guard w > 0, h > 0 else { denseDepthValid = false; return }
        if denseDepthTexture == nil || denseDepthWidth != w || denseDepthHeight != h {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float, width: w, height: h, mipmapped: false
            )
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .shared
            denseDepthTexture = device.makeTexture(descriptor: descriptor)
            denseDepthWidth = w
            denseDepthHeight = h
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
        let inv = display.inverted()
        texture.replace(
            region: MTLRegionMake2D(0, 0, w, h),
            mipmapLevel: 0,
            withBytes: base,
            bytesPerRow: CVPixelBufferGetBytesPerRow(depthMap)
        )
        depthTransformX = SIMD4<Float>(Float(inv.a), Float(inv.c), Float(inv.tx), 0)
        depthTransformY = SIMD4<Float>(Float(inv.b), Float(inv.d), Float(inv.ty), 0)
        bridge.setDepthTexture(texture)
        denseDepthValid = true
    }

    /// Reads the LiDAR depth at the centre of the camera image. The depth map
    /// is stored in sensor orientation, but the centre pixel is the centre in
    /// any rotation, so no display transform is needed here.
    private static func centerDepth(of depthMap: CVPixelBuffer) -> Float? {
        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let row = base.advanced(by: (height / 2) * CVPixelBufferGetBytesPerRow(depthMap))
            .assumingMemoryBound(to: Float32.self)
        let value = row[width / 2]
        guard value.isFinite, value > 0.05, value < 10 else { return nil }
        return value
    }
}
