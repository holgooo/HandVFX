import Foundation
import SwiftUI
import UIKit
@preconcurrency import ARKit
@preconcurrency import RealityKit
@preconcurrency import Vision
import CoreVideo
import simd

/// Owns the ARView, ARSession, RealityKit scene and the hand-driven placement.
/// M3 MVP: model follows a Vision palm point, places only on a detected
/// horizontal plane, grows with ease-out-back, and resets after the 3s lock.
@MainActor
final class ChristmasARController: NSObject, ObservableObject, ARSessionDelegate {
    let arView: ARView
    let modelName: String
    let modelURL: URL

    @Published private(set) var phase: ChristmasARPhase = .idle
    @Published private(set) var hint = "正在准备 AR 环境…"
    @Published private(set) var isModelReady = false
    @Published private(set) var canReset = false
    @Published private(set) var errorText: String?
    @Published private(set) var growDisplayProgress: Double = 0
    @Published private(set) var handVisible = false
    @Published private(set) var planeVisible = false
    @Published private(set) var fps: Int = 0
    @Published private(set) var degradedMode = false
    @Published private(set) var handConfidence: Float = 0
    @Published private(set) var worldPointAvailable = false

    private let state = ChristmasARStateMachine()
    private var miniAnchor: AnchorEntity?
    private var miniRoot: Entity?
    private var miniTemplate: Entity?
    private var finalTemplate: Entity?
    private var placedAnchor: ARAnchor?
    private var placedAnchorEntity: AnchorEntity?
    private var treeRoot: Entity?
    private var starEntity: Entity?
    private var groundGlow: ModelEntity?
    private var growthParticles: [GrowthParticle] = []
    private var groundRays: [ModelEntity] = []
    private var frameDelta: Float = 0

    private var latestFrame: ARFrame?
    private var latestHand: HandInfo?
    private var smoothedCameraSpacePoint: SIMD3<Float>?
    private var handBusy = false
    private var lastHandRequestTimestamp: TimeInterval = 0
    private let handQueue = DispatchQueue(label: "com.handvfx.christmasAR.hand", qos: .userInitiated)
    private var didStart = false
    private var lastProcessedTimestamp: TimeInterval?
    private var fpsEMA: Double = 0
    private var lastThermalCheck: TimeInterval = 0
    private var lastPerformancePublish: TimeInterval = 0
    private let feedback = ChristmasFeedbackController()
    private var diagnosticLines: [String] = []
    private var lastDiagnosticSampleAt: TimeInterval = 0
    private var lastDiagnosticPhase: ChristmasARPhase?
    private var lastDiagnosticHandValid: Bool?
    private var lastDiagnosticWorld = "-"
    private var lastDiagnosticViewPoint = "-"
    private var lastDiagnosticDepth: Float = 0

    private struct HandInfo {
        var viewPoint: CGPoint
        var normalizedTopLeft: SIMD2<Float>
        var openness: Float
        var confidence: Float
        var timestamp: TimeInterval
    }

    private struct GrowthParticle {
        let entity: ModelEntity
        var age: Float
        var life: Float
        var angle: Float
        var radius: Float
        var speed: Float
    }

    init(modelURL: URL, modelName: String) {
        self.modelURL = modelURL
        self.modelName = modelName
        self.arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        super.init()
        configureSession()
    }

    private func configureSession() {
        arView.session.delegate = self
        arView.environment.sceneUnderstanding.options.insert(.occlusion)
        arView.environment.sceneUnderstanding.options.insert(.collision)
        arView.backgroundColor = .black

        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        configuration.environmentTexturing = .automatic
        configuration.isLightEstimationEnabled = true
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            configuration.frameSemantics.insert(.personSegmentationWithDepth)
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        loadModels()
    }

    func stop() {
        arView.session.pause()
        feedback.stop()
    }

    // MARK: - Model loading

    private func loadModels() {
        do {
            let mini = try Entity.load(contentsOf: modelURL)
            let final = try Entity.load(contentsOf: modelURL)
            let miniNatural = max(mini.visualBounds(relativeTo: nil).extents.y, 0.001)
            let finalNatural = max(final.visualBounds(relativeTo: nil).extents.y, 0.001)
            let miniUnit = makeUnitEntity(from: mini, naturalHeight: miniNatural)
            miniUnit.scale = SIMD3<Float>(repeating: ChristmasARStateMachine.miniHeightMeters)
            miniTemplate = miniUnit
            finalTemplate = makeUnitEntity(from: final, naturalHeight: finalNatural)

            // The held starter tree is camera-relative (screen-space stable):
            // world-anchor reprojection made it jump when ARKit's camera pose
            // updated. Only the placed/growing tree becomes a world ARAnchor.
            let anchor = AnchorEntity(.camera)
            let root = miniUnit.clone(recursive: true)
            anchor.addChild(root)
            root.isEnabled = false
            miniAnchor = anchor
            miniRoot = root
            arView.scene.addAnchor(anchor)
            isModelReady = true
            hint = "举起一只手，掌心朝上托住小树（约 0.3 秒稳定）"
        } catch {
            errorText = "无法加载默认模型：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
            hint = "请先在 设置 → 3D 模型 导入可用的 USDZ 模型"
        }
    }

    /// Returns a unit-height (1m) root whose origin is the bottom centre of the
    /// model, so scaling the root grows it from the ground.
    private func makeUnitEntity(from model: Entity, naturalHeight: Float) -> Entity {
        let root = Entity()
        let bounds = model.visualBounds(relativeTo: nil)
        let invHeight = 1.0 / max(naturalHeight, 0.001)
        let center = bounds.center
        model.scale = SIMD3<Float>(repeating: invHeight)
        model.position = SIMD3<Float>(
            -center.x * invHeight,
            -bounds.min.y * invHeight,
            -center.z * invHeight
        )
        root.addChild(model)
        return root
    }

    // MARK: - Per-frame processing

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.handleFrame(frame) }
    }

    private func handleFrame(_ frame: ARFrame) {
        latestFrame = frame
        let now = frame.timestamp
        if let previous = lastProcessedTimestamp {
            let delta = now - previous
            frameDelta = delta > 0 ? Float(delta) : 0
            if delta > 0.001, delta < 0.5 {
                let instant = 1.0 / delta
                fpsEMA = fpsEMA == 0 ? instant : fpsEMA * 0.9 + instant * 0.1
            }
        } else {
            frameDelta = 0
        }
        if now - lastThermalCheck >= 1.0 {
            lastThermalCheck = now
            let thermal = ProcessInfo.processInfo.thermalState
            degradedMode = ProcessInfo.processInfo.isLowPowerModeEnabled || thermal == .serious || thermal == .critical
        }
        if now - lastPerformancePublish >= 0.5 {
            lastPerformancePublish = now
            fps = Int(fpsEMA.rounded())
        }

        if isModelReady {
            let handValid = latestHand.map { now - $0.timestamp < 0.50 } ?? false
            if !handValid {
                latestHand = nil
                smoothedCameraSpacePoint = nil
                lastDiagnosticWorld = "-"
                lastDiagnosticViewPoint = "-"
                lastDiagnosticDepth = 0
            }
            var handWorld: SIMD3<Float>?
            var handScreen: SIMD2<Float>?
            var handOpen = false
            var handConfidence: Float = 0
            var surfacePoint: SIMD3<Float>?
            var surfaceDistance: Float?
            if handValid, let hand = latestHand {
                let viewPoint = viewPoint(for: hand, in: frame)
                lastDiagnosticViewPoint = String(format: "(%.0f,%.0f)", viewPoint.x, viewPoint.y)
                // The starter tree only needs a stable, visible 3D anchor. Raw
                // LiDAR samples at a flat palm were pinning to the 0.28m floor
                // and jumping as the mesh updated; use one fixed depth instead.
                let targetDepth: Float = 0.42
                if let rawWorld = unproject(viewPoint: viewPoint, frame: frame, depth: targetDepth) {
                    let inverseCamera = simd_inverse(frame.camera.transform)
                    let rawLocal4 = simd_mul(
                        inverseCamera,
                        SIMD4<Float>(rawWorld.x, rawWorld.y, rawWorld.z, 1)
                    )
                    let rawLocal = SIMD3<Float>(rawLocal4.x, rawLocal4.y, rawLocal4.z)
                    if let previous = smoothedCameraSpacePoint {
                        smoothedCameraSpacePoint = previous * 0.82 + rawLocal * 0.18
                    } else {
                        smoothedCameraSpacePoint = rawLocal
                    }
                    if let local = smoothedCameraSpacePoint {
                        let world4 = simd_mul(
                            frame.camera.transform,
                            SIMD4<Float>(local.x, local.y, local.z, 1)
                        )
                        handWorld = SIMD3<Float>(world4.x, world4.y, world4.z)
                    }
                }
                lastDiagnosticDepth = targetDepth
                if let handWorld {
                    lastDiagnosticWorld = String(format: "(%.2f,%.2f,%.2f)", handWorld.x, handWorld.y, handWorld.z)
                } else {
                    lastDiagnosticWorld = "-"
                }
                handScreen = SIMD2<Float>(Float(viewPoint.x), Float(viewPoint.y))
                handOpen = hand.openness > 1.45
                handConfidence = hand.confidence
                if let hit = raycastSurface(at: viewPoint) {
                    surfacePoint = hit.point
                    surfaceDistance = hit.distance
                }
            }
            let input = ChristmasARInput(
                now: now, handWorld: handWorld, handScreen: handScreen,
                handIsOpen: handOpen, handConfidence: handConfidence,
                surfacePoint: surfacePoint, surfaceDistance: surfaceDistance
            )
            self.handConfidence = handConfidence
            worldPointAvailable = handWorld != nil
            let action = state.update(input)
            handle(action, handWorld: handWorld)
            updateTreeTransform()
            publishState(handVisible: handValid, planeVisible: surfacePoint != nil)
            recordDiagnosticSample(now: now, handValid: handValid, planeVisible: surfacePoint != nil)
        }

        // Vision runs at ~30Hz on a background queue, at most one request in flight.
        let handInterval = degradedMode ? 1.0 / 12.0 : 1.0 / 30.0
        if now - lastHandRequestTimestamp >= handInterval, !handBusy {
            handBusy = true
            lastHandRequestTimestamp = now
            let pixelBuffer = frame.capturedImage
            let timestamp = now
            let viewSize = arView.bounds.size
            handQueue.async { [weak self] in
                let observation = Self.detectHand(in: pixelBuffer)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.handBusy = false
                    if let observation {
                        self.accept(observation, timestamp: timestamp, viewSize: viewSize)
                    }
                    // A missed Vision pass keeps the last sample until it expires
                    // after 0.30s; this prevents one-frame hand flicker.
                }
            }
        }
        lastProcessedTimestamp = now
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

    private func accept(_ observation: VNHumanHandPoseObservation, timestamp: TimeInterval, viewSize: CGSize) {
        guard let recognized = try? observation.recognizedPoints(.all) else { return }
        let palmNames: [VNHumanHandPoseObservation.JointName] = [.wrist, .indexMCP, .middleMCP, .ringMCP, .littleMCP]
        let tipNames: [VNHumanHandPoseObservation.JointName] = [.thumbTip, .indexTip, .middleTip, .ringTip, .littleTip]
        var palmX = 0.0, palmY = 0.0, palmWeight = 0.0
        for name in palmNames {
            guard let p = recognized[name], p.confidence > 0.15 else { continue }
            palmX += Double(p.location.x) * Double(p.confidence)
            palmY += Double(p.location.y) * Double(p.confidence)
            palmWeight += Double(p.confidence)
        }
        guard palmWeight > 0 else { return }
        palmX /= palmWeight
        palmY /= palmWeight
        guard let wrist = recognized[.wrist], let middleMCP = recognized[.middleMCP],
              wrist.confidence > 0.15, middleMCP.confidence > 0.15 else { return }
        let palmSize = max(0.02, hypot(Double(wrist.location.x - middleMCP.location.x),
                                       Double(wrist.location.y - middleMCP.location.y)))
        var tipDistance = 0.0, tipCount = 0.0
        for name in tipNames {
            guard let p = recognized[name], p.confidence > 0.15 else { continue }
            tipDistance += hypot(Double(p.location.x) - palmX, Double(p.location.y) - palmY)
            tipCount += 1
        }
        guard tipCount >= 3 else { return }
        let openness = Float((tipDistance / tipCount) / palmSize)
        let viewPoint = CGPoint(
            x: CGFloat(palmX) * viewSize.width,
            y: CGFloat(1.0 - palmY) * viewSize.height
        )
        let poseConfidence = max(
            Float(observation.confidence),
            Float((wrist.confidence + middleMCP.confidence) * 0.5)
        )
        latestHand = HandInfo(
            viewPoint: viewPoint,
            normalizedTopLeft: SIMD2<Float>(Float(palmX), Float(1.0 - palmY)),
            openness: openness,
            confidence: poseConfidence, timestamp: timestamp
        )
    }

    /// Maps the upright portrait Vision point back into the raw landscape
    /// capture orientation, then uses ARKit's aspect-fill displayTransform so
    /// the unprojection/raycast pixel matches the hand the user sees.
    private func viewPoint(for hand: HandInfo, in frame: ARFrame) -> CGPoint {
        let viewSize = arView.bounds.size
        guard viewSize.width > 1, viewSize.height > 1 else { return hand.viewPoint }
        let rawNormalized = CGPoint(
            x: CGFloat(hand.normalizedTopLeft.y),
            y: CGFloat(1.0 - hand.normalizedTopLeft.x)
        )
        let mapped = rawNormalized.applying(
            frame.displayTransform(for: .portrait, viewportSize: viewSize)
        )
        guard mapped.x.isFinite, mapped.y.isFinite else { return hand.viewPoint }
        // Current SDK returns normalized view-space points; some OS versions
        // have returned view points directly. Accept both shapes so a valid
        // palm never falls outside the viewport because of a unit mismatch.
        let looksNormalized = mapped.x >= -0.75 && mapped.x <= 1.75 && mapped.y >= -0.75 && mapped.y <= 1.75
        let point = looksNormalized
            ? CGPoint(x: mapped.x * viewSize.width, y: mapped.y * viewSize.height)
            : mapped
        return CGPoint(
            x: min(max(point.x, 0), max(0, viewSize.width - 1)),
            y: min(max(point.y, 0), max(0, viewSize.height - 1))
        )
    }

    /// Samples LiDAR sceneDepth for the upright portrait Vision point. The
    /// depth map shares the raw landscape orientation of capturedImage, so the
    /// normalized point is inverse-rotated before reading.
    private func sceneDepthMeters(in frame: ARFrame, uprightTopLeft: SIMD2<Float>) -> Float? {
        guard let depthMap = frame.sceneDepth?.depthMap else { return nil }
        guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        guard width > 0, height > 0, CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32,
              let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let u = min(1, max(0, uprightTopLeft.x))
        let v = min(1, max(0, uprightTopLeft.y))
        let rawX = min(width - 1, max(0, Int(v * Float(width))))
        let rawY = min(height - 1, max(0, Int((1 - u) * Float(height))))
        let row = base.advanced(by: rawY * CVPixelBufferGetBytesPerRow(depthMap))
            .assumingMemoryBound(to: Float32.self)
        let value = row[rawX]
        guard value.isFinite, value > 0.10, value < 3.0 else { return nil }
        return value
    }

    private func unproject(viewPoint: CGPoint, frame: ARFrame, depth: Float) -> SIMD3<Float>? {
        let viewSize = arView.bounds.size
        guard viewSize.width > 1, viewSize.height > 1 else { return nil }
        var plane = matrix_identity_float4x4
        plane.columns.3 = SIMD4<Float>(0, 0, -depth, 1)
        let worldPlane = simd_mul(frame.camera.transform, plane)
        guard let world = frame.camera.unprojectPoint(
            viewPoint, ontoPlane: worldPlane, orientation: .portrait, viewportSize: viewSize
        ) else {
            // Last-resort safety net: keep the starter tree visible directly in
            // front of the camera instead of silently dropping the hand.
            // (The previous fallback returned the camera origin, inside the lens.)
            let transform = frame.camera.transform
            let position = SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
            let forward = -SIMD3<Float>(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
            return position + forward * depth
        }
        return SIMD3<Float>(world.x, world.y, world.z)
    }

    private func raycastSurface(at viewPoint: CGPoint) -> (point: SIMD3<Float>, distance: Float)? {
        let results = arView.raycast(
            from: viewPoint, allowing: .existingPlaneGeometry, alignment: .horizontal
        )
        guard let hit = results.first else { return nil }
        let t = hit.worldTransform.columns.3
        let point = SIMD3<Float>(t.x, t.y, t.z)
        let camera = arView.cameraTransform.translation
        return (point, simd_distance(camera, point))
    }

    // MARK: - Actions

    private func handle(_ action: ChristmasARAction, handWorld: SIMD3<Float>?) {
        switch action {
        case .none:
            break
        case .spawnMini:
            setSceneOcclusion(false)
            positionMiniTree()
        case .updateMini:
            positionMiniTree()
        case .cancelMini:
            miniRoot?.isEnabled = false
            setSceneOcclusion(true)
        case .placeTree(let point):
            miniRoot?.isEnabled = false
            setSceneOcclusion(true)
            placeTree(at: point)
        case .beginGrow:
            if treeRoot == nil, let point = state.placedPoint { placeTree(at: point) }
            updateTreeTransform()
            feedback.startGrowth()
            resetGrowthEffects()
        case .finishGrow:
            updateTreeTransform()
        case .resetTree:
            feedback.stop()
            removePlacedTree()
        }
    }

    private func positionMiniTree() {
        guard let miniRoot, let local = smoothedCameraSpacePoint else { return }
        miniRoot?.isEnabled = true
        // Camera space: +x right, +y up, -z into the scene. Raise slightly
        // above the palm and pull 10cm toward the lens so the reconstruction
        // mesh cannot occlude it; this is an overlay-like held state.
        miniRoot.position = local + SIMD3<Float>(0, 0.035, 0.10)
    }

    /// Scene reconstruction occlusion is valuable for a placed tree, but while
    /// the tiny starter tree is riding the palm its own hand mesh can poke
    /// through it and make it blink. Disable occlusion only during HOLD.
    private func setSceneOcclusion(_ enabled: Bool) {
        if enabled {
            arView.environment.sceneUnderstanding.options.insert(.occlusion)
        } else {
            arView.environment.sceneUnderstanding.options.remove(.occlusion)
        }
    }

    private func placeTree(at point: SIMD3<Float>) {
        guard let template = finalTemplate else { return }
        removePlacedTree()
        var transform = matrix_identity_float4x4
        transform.columns.3 = SIMD4<Float>(point.x, point.y, point.z, 1)
        let anchor = ARAnchor(name: "HandVFX.ChristmasTree", transform: transform)
        arView.session.add(anchor: anchor)
        let anchorEntity = AnchorEntity(anchor: anchor)
        let root = template.clone(recursive: true)
        root.scale = SIMD3<Float>(repeating: ChristmasARStateMachine.miniHeightMeters)
        if #available(iOS 18.0, *) {
            root.components.set(GroundingShadowComponent(castsShadow: true, receivesShadow: true))
        }
        let star = makeStarEntity()
        star.position = SIMD3<Float>(0, 1.06, 0)
        star.isEnabled = false
        root.addChild(star)
        let glow = ModelEntity(
            mesh: MeshResource.generateSphere(radius: 1),
            materials: [UnlitMaterial(color: UIColor(red: 0.24, green: 0.92, blue: 0.44, alpha: 1.0))]
        )
        glow.scale = SIMD3<Float>(0.04, 0.004, 0.04)
        glow.position = SIMD3<Float>(0, 0.006, 0)
        anchorEntity.addChild(glow)
        groundGlow = glow
        setupGrowthParticles(on: anchorEntity)
        setupGroundRays(on: anchorEntity)
        anchorEntity.addChild(root)
        arView.scene.addAnchor(anchorEntity)
        placedAnchor = anchor
        placedAnchorEntity = anchorEntity
        treeRoot = root
        starEntity = star
    }

    private func removePlacedTree() {
        if let entity = placedAnchorEntity { arView.scene.removeAnchor(entity) }
        if let anchor = placedAnchor { arView.session.remove(anchor: anchor) }
        treeRoot?.removeFromParent()
        placedAnchorEntity = nil
        placedAnchor = nil
        treeRoot = nil
        starEntity = nil
        groundGlow = nil
        growthParticles.removeAll()
        groundRays.removeAll()
    }

    private func updateTreeTransform() {
        guard let treeRoot else { return }
        let linear = state.growProgress
        let eased = Self.easeOutBack(linear)
        let height = ChristmasARStateMachine.miniHeightMeters
            + (ChristmasARStateMachine.finalHeightMeters - ChristmasARStateMachine.miniHeightMeters) * Float(eased)
        treeRoot.scale = SIMD3<Float>(repeating: max(0.02, height))
        starEntity?.isEnabled = state.growProgress > 0.82
        growDisplayProgress = eased
        updateGrowthEffects()
    }

    private func makeStarEntity() -> Entity {
        let root = Entity()
        let material = UnlitMaterial(color: UIColor(red: 1.0, green: 0.86, blue: 0.35, alpha: 1.0))
        let center = ModelEntity(
            mesh: MeshResource.generateSphere(radius: 0.042), materials: [material]
        )
        root.addChild(center)
        let bars: [(SIMD3<Float>, Float)] = [
            (SIMD3<Float>(0.18, 0.022, 0.022), 0),
            (SIMD3<Float>(0.022, 0.18, 0.022), 0),
            (SIMD3<Float>(0.155, 0.018, 0.022), .pi / 4),
            (SIMD3<Float>(0.155, 0.018, 0.022), -.pi / 4),
        ]
        for (size, angle) in bars {
            let bar = ModelEntity(
                mesh: MeshResource.generateBox(size: size, majorCornerRadius: 0.004, minorCornerRadius: 0.004),
                materials: [material]
            )
            bar.orientation = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 0, 1))
            root.addChild(bar)
        }
        return root
    }

    private func setupGroundRays(on anchor: AnchorEntity) {
        groundRays.removeAll()
        let mesh = MeshResource.generateBox(
            size: SIMD3<Float>(0.012, 0.003, 0.48),
            majorCornerRadius: 0.001, minorCornerRadius: 0.001
        )
        let material = UnlitMaterial(color: UIColor(red: 0.34, green: 1.0, blue: 0.56, alpha: 1.0))
        for index in 0..<8 {
            let ray = ModelEntity(mesh: mesh, materials: [material])
            let angle = Float(index) * (.pi / 4)
            ray.orientation = simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0))
            ray.isEnabled = false
            anchor.addChild(ray)
            groundRays.append(ray)
        }
    }

    private func setupGrowthParticles(on anchor: AnchorEntity) {
        growthParticles.removeAll()
        let mesh = MeshResource.generateSphere(radius: 0.020)
        for index in 0..<28 {
            let material = UnlitMaterial(color: index % 3 == 0
                ? UIColor(red: 1.0, green: 0.86, blue: 0.36, alpha: 1.0)
                : UIColor(red: 0.38, green: 1.0, blue: 0.55, alpha: 1.0))
            let entity = ModelEntity(mesh: mesh, materials: [material])
            entity.isEnabled = false
            anchor.addChild(entity)
            let f = Float(index)
            growthParticles.append(GrowthParticle(
                entity: entity, age: -1,
                life: 0.65 + 0.45 * (0.5 + 0.5 * sin(f * 1.31)),
                angle: f * 2.399963,
                radius: 0.22 + 0.34 * (0.5 + 0.5 * sin(f * 2.07)),
                speed: 0.65 + 0.65 * (0.5 + 0.5 * sin(f * 0.91))
            ))
        }
    }

    private func resetGrowthEffects() {
        groundGlow?.isEnabled = true
        for (index, ray) in groundRays.enumerated() {
            let angle = Float(index) * (.pi / 4)
            ray.isEnabled = true
            ray.scale = SIMD3<Float>(1, 1, 0.12)
            ray.position = SIMD3<Float>(sin(angle) * 0.24 * 0.12, 0.004, cos(angle) * 0.24 * 0.12)
        }
        for index in growthParticles.indices {
            growthParticles[index].age = -Float(index) * 0.045
            growthParticles[index].entity.isEnabled = false
            growthParticles[index].entity.scale = SIMD3<Float>(repeating: 1)
        }
    }

    private func updateGrowthEffects() {
        guard state.phase == .grow else {
            groundGlow?.isEnabled = false
            for ray in groundRays { ray.isEnabled = false }
            for particle in growthParticles { particle.entity.isEnabled = false }
            return
        }
        let progress = Float(state.growProgress)
        if let groundGlow {
            groundGlow.isEnabled = progress < 0.72
            let spread = Float(0.06 + 0.58 * min(1, progress / 0.62))
            groundGlow.scale = SIMD3<Float>(spread, 0.004, spread)
        }
        let rayLength = Float(0.12 + 0.88 * min(1, progress / 0.62))
        for (index, ray) in groundRays.enumerated() {
            ray.isEnabled = progress < 0.90
            let angle = Float(index) * (.pi / 4)
            ray.scale = SIMD3<Float>(1, 1, rayLength)
            ray.position = SIMD3<Float>(sin(angle) * 0.24 * rayLength, 0.004, cos(angle) * 0.24 * rayLength)
        }
        for index in growthParticles.indices {
            growthParticles[index].age += frameDelta
            let particle = growthParticles[index]
            let age = particle.age
            guard age >= 0, age <= particle.life else {
                particle.entity.isEnabled = false
                continue
            }
            let t = age / particle.life
            let radius = particle.radius * (1 - 0.55 * t)
            particle.entity.position = SIMD3<Float>(
                cos(particle.angle) * radius,
                0.035 + age * particle.speed * (0.75 + 0.6 * progress),
                sin(particle.angle) * radius
            )
            let size = max(0.35, 1 - 0.45 * t)
            particle.entity.scale = SIMD3<Float>(repeating: size)
            particle.entity.isEnabled = true
        }
    }

    private static func easeOutBack(_ t: Double) -> Double {
        let c1 = 1.70158
        let c3 = c1 + 1
        let x = min(1, max(0, t)) - 1
        return 1 + c3 * x * x * x + c1 * x * x
    }

    func resetTapped() {
        let now = latestFrame?.timestamp ?? ProcessInfo.processInfo.systemUptime
        let action = state.requestReset(now: now)
        guard action == .resetTree else { return }
        removePlacedTree()
        updateTreeTransform()
        publishState(handVisible: false, planeVisible: false)
    }

    private func publishState(handVisible: Bool, planeVisible: Bool) {
        self.phase = state.phase
        self.handVisible = handVisible
        self.planeVisible = planeVisible
        let now = latestFrame?.timestamp ?? ProcessInfo.processInfo.systemUptime
        self.canReset = state.phase == .done && (state.resetEnabledAt.map { now >= $0 } ?? false)
        if let hint = state.lastHint {
            self.hint = hint
        } else {
            switch state.phase {
            case .idle:
                hint = isModelReady ? "举起一只手，掌心朝上托住小树（约 0.3 秒稳定）" : "正在加载模型…"
            case .hold:
                hint = state.canPlace
                    ? (planeVisible ? "保持稳定后张开手掌，把小树放到地面上" : "继续缓慢移动手机扫描地面，再张开手掌")
                    : "保持手掌稳定 \(Int(ChristmasARStateMachine.holdStableSeconds * 1000))ms，让小树浮现…"
            case .place, .grow:
                hint = "小树正在长大…"
            case .done:
                hint = canReset ? "小树已固定在世界中，可绕行 360° 查看" : "继续绕行查看，3 秒后可重新摆放"
            }
        }
    }

    // MARK: - Lightweight remote diagnostics

    private func recordDiagnosticSample(now: TimeInterval, handValid: Bool, planeVisible: Bool) {
        let phaseChanged = state.phase != lastDiagnosticPhase
        let handChanged = handValid != lastDiagnosticHandValid
        guard phaseChanged || handChanged || now - lastDiagnosticSampleAt >= 0.25 else { return }
        lastDiagnosticSampleAt = now
        lastDiagnosticPhase = state.phase
        lastDiagnosticHandValid = handValid
        let fields = String(
            format: "t=%.2f phase=%@ hand=%@ conf=%.2f world=%@ vp=%@ depth=%.2f plane=%@ held=%.2f place=%@ fps=%d",
            now, state.phase.rawValue, handValid ? "Y" : "N", handConfidence,
            lastDiagnosticWorld, lastDiagnosticViewPoint, lastDiagnosticDepth,
            planeVisible ? "Y" : "N", state.holdElapsed, state.canPlace ? "Y" : "N", fps
        )
        diagnosticLines.append(fields)
        if diagnosticLines.count > 140 {
            diagnosticLines.removeFirst(diagnosticLines.count - 140)
        }
    }

    /// Copyable plain-text snapshot for remote support. Include recent phase,
    /// confidence, view point, smoothed world point, depth and plane state.
    func diagnosticReport() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var lines = [
            "HandVFX AR diagnostics",
            "app \(version) (\(build))",
            "model=\(modelName)",
            "nowPhase=\(state.phase.rawValue) hold=\(String(format: "%.2f", state.holdElapsed)) canPlace=\(state.canPlace) fps=\(fps) degraded=\(degradedMode) error=\(errorText ?? "-")",
            "recentSamples(\(diagnosticLines.count)):",
        ]
        lines.append(contentsOf: diagnosticLines)
        return lines.joined(separator: "\n")
    }

    func copyDiagnostics() {
        UIPasteboard.general.string = diagnosticReport()
    }

    // MARK: - ARSessionDelegate error handling

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.errorText = "AR 会话失败：\(error.localizedDescription)"
        }
    }
}
