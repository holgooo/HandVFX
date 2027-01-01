import Foundation
import SwiftUI
import Combine
@preconcurrency import AVFoundation
@preconcurrency import Photos
import UIKit

enum EffectRuntimeStatus: Equatable {
    case idle
    case loading
    case ready
    case failed(String)
}

struct EditorSession: Identifiable {
    let id = UUID()
    let effectID: String
    let effectName: String
}

struct ExportedShare: Identifiable {
    let id = UUID()
    let url: URL
}

struct ScriptSaveOutcome {
    let success: Bool
    let message: String
}

@MainActor
final class AppModel: ObservableObject {
    // MARK: - Published UI state

    @Published var cameraAccess: AVAuthorizationStatus
    @Published var microphoneAccess: AVAuthorizationStatus
    @Published var photoAccess: PHAuthorizationStatus
    @Published var effects: [InstalledEffect] = []
    @Published var selectedEffectID: String?
    @Published var paramValues: [String: ParamValue] = [:]
    @Published var facing: CameraFacing = .back
    @Published var format: CaptureFormat = .hd60
    @Published var availableFormats: [CaptureFormat] = CaptureFormat.all
    @Published var orientation: CaptureOrientation = .portrait
    @Published var isSessionRunning = false
    @Published var isRecording = false
    @Published var isPreparingRecording = false
    @Published var isFinalizing = false
    @Published var isSaving = false
    @Published var recordingElapsed: TimeInterval = 0
    @Published var recordingIsSilent = false
    @Published var runtimeStatus: EffectRuntimeStatus = .idle
    @Published var runtimeNotice: String?
    @Published var cameraMessage: String?
    @Published var alert: IdentifiedMessage?
    @Published var toast: String?
    @Published private(set) var diagnostics: [DiagnosticLine] = []
    @Published var pendingImport: InspectedPackage?
    @Published var editorSession: EditorSession?
    @Published var shareFile: ExportedShare?
    @Published var showMicrophonePrompt = false
    @Published var isLibraryPresented = false
    @Published var isSettingsPresented = false
    @Published var isParamSheetPresented = false
    @Published var pendingRecordingURL: URL?
    @Published var isModelLibraryPresented = false
    @Published var isChristmasARPresented = false
    @Published var hollowDebugOverlay = false
    @Published var hollowDebugTick = 0
    var hollowLastFrameMs: Double = 0
    var hollowLastStateMs: Double = 0
    @Published var reviewMode: Bool {
        didSet {
            guard oldValue != reviewMode else { return }
            UserDefaults.standard.set(reviewMode, forKey: Self.reviewModeKey)
            applyReviewModeChange()
        }
    }

    // MARK: - Services and private runtime state

    private(set) var repository: EffectRepository?
    let modelRepository: ModelRepository?
    private(set) var repositoryInitError: String?
    let renderer: Renderer?
    let cameraController = CameraController()
    let tracker = VisionTracker()
    let hollowStateMachine = HollowPurpleStateMachine()
    var runtime = ScriptRuntime()
    var recorder: VideoRecorder?

    var activeManifest: EffectManifest?
    var generation: UUID?
    var pendingLoadGeneration: UUID?
    var previousEffectID: String?
    var effectStartedAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    var lastEffectTime: Double?
    var latestTracking = TrackingSnapshot.empty
    var latestLiDARDepth: (payload: DepthPayload, hostTime: TimeInterval)?
    var recordingStartHost: TimeInterval?
    var recordingIncludeAudio = false
    var recordingSoundEvents: [EffectSoundEvent] = []
    var recoveryAttempts = 0
    var recoveryTask: Task<Void, Never>?
    var paramSaveTask: Task<Void, Never>?
    var toastTask: Task<Void, Never>?
    var audioPlayers: [AVAudioPlayer] = []
    var lastTrackingDiagnosticAt: TimeInterval = 0
    var lastCommandDiagnosticAt: TimeInterval = 0
    var lastNativeHollowDiagnosticAt: TimeInterval = 0
    var lastHollowPhase: HollowPurplePhase = .idle
    var lastHollowDebugPublishAt: TimeInterval = 0
    static let hollowNativeID = "com.handvfx.builtin.hollow-purple"
    var bootstrapped = false

    static let reviewModeKey = "handvfx.reviewMode"

    // MARK: - Init

    init() {
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
        microphoneAccess = AVCaptureDevice.authorizationStatus(for: .audio)
        photoAccess = PhotoSaver.authorizationStatus()
        reviewMode = UserDefaults.standard.bool(forKey: Self.reviewModeKey)
        do {
            repository = try EffectRepository()
        } catch {
            repository = nil
            repositoryInitError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        modelRepository = try? ModelRepository()
        renderer = Renderer()
        configureCameraCallbacks()
        configureTrackerCallbacks()
        configureRuntimeCallbacks(for: runtime)
        loadDiagnostics()
        logDiagnostic("应用启动 · \(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)")
        if let repositoryInitError {
            logDiagnostic("本地特效库初始化失败 · \(repositoryInitError)")
        }
    }

    // MARK: - Bootstrap and lifecycle

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        if let repository {
            do {
                try repository.bootstrapBuiltIns()
                try reloadEffects()
            } catch {
                let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                logDiagnostic("本地特效库初始化失败，尝试自动重建 · \(detail)")
                // The store opened but fetch/save failed. Quarantine it and
                // rebuild the metadata from the effect packages on disk.
                EffectRepository.quarantineDefaultStore()
                if let recovered = try? EffectRepository() {
                    self.repository = recovered
                    do {
                        try recovered.bootstrapBuiltIns()
                        try reloadEffects()
                        alert = IdentifiedMessage(
                            title: "本地特效库已自动重建",
                            message: "检测到本地特效元数据异常，已备份旧数据并从磁盘重新建立。\n原因：\(detail)"
                        )
                    } catch {
                        let retryDetail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        logDiagnostic("本地特效库重建后仍失败 · \(retryDetail)")
                        alert = IdentifiedMessage(
                            title: "内置效果初始化失败",
                            message: retryDetail + "\n相机与设置仍可使用。"
                        )
                    }
                } else {
                    self.repository = nil
                    alert = IdentifiedMessage(
                        title: "本地特效库不可用",
                        message: detail + "\n相机与设置仍可使用。"
                    )
                }
            }
        } else {
            EffectRepository.quarantineDefaultStore()
            if let recovered = try? EffectRepository() {
                self.repository = recovered
                do {
                    try recovered.bootstrapBuiltIns()
                    try reloadEffects()
                } catch {
                    let retryDetail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    alert = IdentifiedMessage(
                        title: "内置效果初始化失败",
                        message: retryDetail + "\n相机与设置仍可使用。"
                    )
                }
            } else {
                let detail = repositoryInitError ?? "无法打开 Application Support 中的 HandVFX 数据目录。"
                alert = IdentifiedMessage(
                    title: "本地特效库不可用",
                    message: detail + "\n相机与设置仍可使用。请重启 App 重试。"
                )
            }
        }
        refreshPermissions()
        refreshOrientation()
        refreshAvailableFormats(preferHD60: true)
        logDiagnostic("初始化完成 · 效果=\(effects.count) 已启用=\(effects.filter(\.enabled).count) 可用格式=\(availableFormats.map(\.shortTitle).joined(separator: ","))")
        if cameraAccess == .authorized { startCameraIfAuthorized() }
        let preferred = effects.first(where: { $0.isBuiltIn && $0.enabled && $0.id.contains("hollow-purple") })
            ?? effects.first(where: { $0.enabled && (!reviewMode || $0.isBuiltIn) })
        if let preferred, let manifest = preferred.manifest {
            startActivation(preferred, manifest: manifest, previousID: nil)
        }
    }

    func reloadEffects() throws {
        guard let repository else { return }
        effects = try repository.fetchEffects()
    }

    func requestCameraAccess() {
        if cameraAccess == .denied || cameraAccess == .restricted {
            openSystemSettings()
            return
        }
        let current = cameraAccess
        if current == .authorized {
            startCameraIfAuthorized()
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cameraAccess = granted ? .authorized : .denied
                if granted {
                    self.bootstrapIfNeeded()
                    self.startCameraIfAuthorized()
                }
            }
        }
    }

    private func bootstrapIfNeeded() {
        if !bootstrapped { bootstrap() }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func refreshPermissions() {
        let newCamera = AVCaptureDevice.authorizationStatus(for: .video)
        let wasAuthorized = cameraAccess == .authorized
        cameraAccess = newCamera
        microphoneAccess = AVCaptureDevice.authorizationStatus(for: .audio)
        photoAccess = PhotoSaver.authorizationStatus()
        if wasAuthorized, newCamera != .authorized {
            if isRecording || isPreparingRecording { stopRecording() }
            cameraController.stop()
            isSessionRunning = false
            cameraMessage = "相机权限已更改，请重新授权。"
        }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            refreshPermissions()
            refreshOrientation()
            if cameraAccess == .authorized {
                if !isRecording, !isPreparingRecording, !isFinalizing {
                    startCameraIfAuthorized()
                }
            }
        case .background:
            persistParamsNow()
            recoveryTask?.cancel()
            if isRecording { stopRecording() }
            cameraController.stop()
            isSessionRunning = false
        case .inactive:
            persistParamsNow()
        @unknown default:
            break
        }
    }

    func refreshOrientation() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let scene else { return }
        let newOrientation: CaptureOrientation
        switch scene.interfaceOrientation {
        case .portrait: newOrientation = .portrait
        case .portraitUpsideDown: newOrientation = .portraitUpsideDown
        case .landscapeLeft: newOrientation = .landscapeLeft
        case .landscapeRight: newOrientation = .landscapeRight
        @unknown default: newOrientation = .portrait
        }
        guard newOrientation != orientation else { return }
        orientation = newOrientation
        // The recording orientation stays locked from the first frame to stop.
        if !isRecording, !isFinalizing {
            cameraController.updateOrientation(newOrientation)
        }
    }

    // MARK: - Camera configuration

    /// Stops the 2D capture pipeline before a feature that owns the camera
    /// (AR) starts. Refuses while a recording is in progress.
    @discardableResult
    func suspendCameraForExclusiveFeature() -> Bool {
        guard !isRecording, !isPreparingRecording, !isFinalizing else { return false }
        cameraController.stop()
        isSessionRunning = false
        return true
    }

    func resumeCameraAfterExclusiveFeature() {
        Task { @MainActor [weak self] in
            // ARKit needs a moment to release the camera after an exclusive AR
            // screen is dismissed; restarting too early makes AVFoundation fail
            // with a generic "operation couldn't be completed" error.
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, self.cameraAccess == .authorized, !self.isRecording else { return }
            self.startCameraIfAuthorized()
        }
    }

    func startCameraIfAuthorized() {
        guard cameraAccess == .authorized else { return }
        refreshAvailableFormats(preferHD60: true)
        if let lastEffectTime {
            effectStartedAt = ProcessInfo.processInfo.systemUptime - lastEffectTime
        }
        cameraController.start(
            position: facing, format: format, orientation: orientation,
            audioEnabled: microphoneAccess == .authorized
        )
    }

    func refreshAvailableFormats(preferHD60: Bool = false) {
        let supported = CameraController.supportedFormats(for: facing)
        guard !supported.isEmpty else {
            availableFormats = [format]
            return
        }
        availableFormats = supported
        if !supported.contains(format) {
            if preferHD60, let hd = supported.first(where: { $0 == .hd60 }) {
                format = hd
            } else {
                format = supported.first ?? .hd60
            }
        }
    }

    func switchCamera() {
        guard !isRecording, !isFinalizing, !isPreparingRecording else { return }
        persistParamsNow()
        facing = facing == .back ? .front : .back
        refreshAvailableFormats(preferHD60: true)
        if cameraAccess == .authorized {
            cameraController.reconfigure(position: facing, format: format, orientation: orientation)
        }
    }

    func setFormat(_ newFormat: CaptureFormat) {
        guard !isRecording, !isFinalizing, !isPreparingRecording, availableFormats.contains(newFormat), newFormat != format else { return }
        persistParamsNow()
        format = newFormat
        if cameraAccess == .authorized {
            cameraController.reconfigure(position: facing, format: format, orientation: orientation)
        }
    }

    private func configureCameraCallbacks() {
        cameraController.onFrame = { [weak self] packet in
            Task { @MainActor [weak self] in self?.handleVideoFrame(packet) }
        }
        cameraController.onAudio = { [weak self] packet in
            Task { @MainActor [weak self] in self?.handleAudioPacket(packet) }
        }
        cameraController.onDepth = { [weak self] payload in
            let received = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                self?.latestLiDARDepth = (payload, received)
            }
        }
        cameraController.onEvent = { [weak self] event in
            Task { @MainActor [weak self] in self?.handleCameraEvent(event) }
        }
    }

    private func handleCameraEvent(_ event: CameraEvent) {
        switch event {
        case .started:
            logDiagnostic("相机已启动 · \(format.shortTitle) · \(facing.title) · \(orientation.localizedTitle)")
            recoveryAttempts = 0
            isSessionRunning = true
            cameraMessage = nil
        case .stopped:
            logDiagnostic("相机已停止")
            isSessionRunning = false
        case .interrupted(let reason):
            logDiagnostic("相机被中断：\(reason)")
            isSessionRunning = false
            cameraMessage = reason
            if isRecording || isPreparingRecording { stopRecording() }
        case .interruptionEnded:
            isSessionRunning = false
            cameraMessage = nil
            if cameraAccess == .authorized, !isRecording {
                startCameraIfAuthorized()
            }
        case .failed(let message):
            logDiagnostic("相机错误：\(message)")
            isSessionRunning = false
            cameraMessage = message
            if isRecording || isPreparingRecording { stopRecording() }
            scheduleCameraRecovery()
        }
    }

    private func scheduleCameraRecovery() {
        guard cameraAccess == .authorized, recoveryAttempts < 4 else {
            let detail = cameraMessage ?? "相机启动失败，请稍后重试。"
            alert = IdentifiedMessage(
                title: "相机暂时不可用",
                message: detail + "\n请关闭其他正在使用相机的 App，稍等片刻后重试；若仍失败，请重启设备或到系统设置检查相机权限。",
                retryLabel: "重试", secondaryLabel: "取消", action: .retryCamera
            )
            return
        }
        recoveryTask?.cancel()
        recoveryAttempts += 1
        let attempt = recoveryAttempts
        recoveryTask = Task { [weak self] in
            // Progressive backoff: 1.0s, 1.4s, 1.8s, 2.2s. This covers the
            // common cases of ARKit releasing the camera late or another app
            // briefly holding it before surfacing an alert.
            let delay = UInt64(600_000_000 + attempt * 400_000_000)
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            if self.cameraAccess == .authorized, !self.isRecording {
                self.startCameraIfAuthorized()
            }
        }
    }

    func retryCamera() {
        recoveryAttempts = 0
        alert = nil
        startCameraIfAuthorized()
    }

    // MARK: - Video frame pipeline

    private func handleVideoFrame(_ packet: FramePacket) {
        guard cameraAccess == .authorized else { return }
        let now = packet.hostTime - effectStartedAt
        let time = max(0, now)
        let dt = lastEffectTime.map { max(0, min(time - $0, 0.1)) } ?? 0
        lastEffectTime = time
        let target = renderTargetSize()

        if let manifest = activeManifest {
            let permissions = manifest.permissionSet
            if permissions.contains(.handPose) || permissions.contains(.face) ||
                permissions.contains(.bodyPose) || permissions.contains(.segmentation) ||
                permissions.contains(.depth) {
                tracker.submit(packet: packet, permissions: permissions)
            }
            if !isNativeHollowActive, let generation, runtimeStatus == .ready {
                let input = makeScriptInput(time: time, dt: dt)
                runtime.submit(frame: input, generation: generation)
            }
        }

        guard let renderer else { return }
        let age = latestTracking.timestamp > 0 ? ProcessInfo.processInfo.systemUptime - latestTracking.timestamp : 999
        let mask = age <= 0.15 ? latestTracking.segmentation?.pixelBuffer : nil
        let aspect = Float(target.width) / Float(target.height)
        let output: CVPixelBuffer?
        if isNativeHollowActive {
            applyHollowVisualParams()
            // Native Hollow Purple should stop quickly when the physical hand
            // is pulled away; do not keep stale Vision hand samples alive for
            // 150ms. Script effects keep their original 150ms tracking grace.
            let hands = age <= 0.08 ? latestTracking.hands : []
            let nativeStart = DispatchTime.now().uptimeNanoseconds
            let nativeState = hollowStateMachine.update(
                hands: hands, at: time, aspect: aspect, isFrontCamera: facing == .front
            )
            hollowLastStateMs = Double(DispatchTime.now().uptimeNanoseconds - nativeStart) / 1_000_000
            if nativeState.phase != lastHollowPhase {
                logDiagnostic("虚式·茈 状态 → \(nativeState.phase.rawValue) · charge=\(String(format: "%.2f", nativeState.charge))")
                lastHollowPhase = nativeState.phase
            }
            if time - lastNativeHollowDiagnosticAt >= 1.0 {
                lastNativeHollowDiagnosticAt = time
                logDiagnostic(String(
                    format: "原生输出 · %@ charge=%.2f 指尖距=%.3f 汇聚=%.2f 蓝=%.2f 红=%.2f 掌速=%.2f 粒子=%d",
                    nativeState.phase.rawValue, nativeState.charge, nativeState.tipDistance,
                    nativeState.gatherProgress, nativeState.blueOrbProgress, nativeState.redOrbProgress,
                    nativeState.palmSpeed, nativeState.particles.count
                ))
            }
            if hollowDebugOverlay {
                let hostNow = ProcessInfo.processInfo.systemUptime
                if hostNow - lastHollowDebugPublishAt >= 0.1 {
                    lastHollowDebugPublishAt = hostNow
                    hollowDebugTick &+= 1
                }
            }
            output = renderer.renderHollowPurple(
                camera: packet.pixelBuffer, width: target.width, height: target.height, state: nativeState
            )
            hollowLastFrameMs = Double(DispatchTime.now().uptimeNanoseconds - nativeStart) / 1_000_000
        } else {
            renderer.beginFrame(time: Float(time), dt: Float(dt), aspect: aspect)
            output = renderer.renderFrame(
                camera: packet.pixelBuffer, width: target.width, height: target.height, mask: mask
            )
        }
        guard let output else { return }

        if isRecording, let recorder {
            let accepted = recorder.appendVideo(output, presentationTime: packet.presentationTime)
            if accepted {
                if recordingStartHost == nil {
                    recordingStartHost = packet.hostTime
                    recordingElapsed = 0
                } else if let start = recordingStartHost {
                    recordingElapsed = max(0, packet.hostTime - start)
                }
            }
        }
    }

    private func renderTargetSize() -> (width: Int, height: Int) {
        if isRecording {
            return format.orientedSize(portrait: orientation.isPortrait)
        }
        return orientation.isPortrait ? (width: 1080, height: 1920) : (width: 1920, height: 1080)
    }

    private func handleAudioPacket(_ packet: AudioPacket) {
        guard isRecording, !isFinalizing else { return }
        recorder?.appendAudio(packet.sampleBuffer)
    }

    private func configureTrackerCallbacks() {
        tracker.onSnapshot = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let manifest = self.activeManifest, self.runtimeStatus == .ready || self.runtimeStatus == .loading {
                    // Only keep inputs the active manifest asked for.
                    var filtered = snapshot
                    if !manifest.permissionSet.contains(.segmentation) { filtered.segmentation = nil }
                    self.latestTracking = filtered
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - self.lastTrackingDiagnosticAt >= 1.0 {
                        self.lastTrackingDiagnosticAt = now
                        var parts: [String] = []
                        for (index, hand) in snapshot.hands.enumerated() {
                            let tip = hand.points.indices.contains(8) ? hand.points[8] : TrackedPoint(x: -1, y: -1, z: 0, confidence: 0)
                            parts.append("手\(index + 1)=\(hand.handedness)/\(String(format: "%.2f", hand.confidence))/指尖\(String(format: "%.2f", tip.confidence))")
                        }
                        var summary = "识别 · 手=\(snapshot.hands.count)"
                        if !parts.isEmpty { summary += " [\(parts.joined(separator: " "))]" }
                        summary += " 脸=\(snapshot.face == nil ? 0 : 1)"
                        if snapshot.hands.count >= 2 {
                            let tip0 = snapshot.hands[0].points.indices.contains(8) ? snapshot.hands[0].points[8] : TrackedPoint(x: -1, y: -1, z: 0, confidence: 0)
                            let tip1 = snapshot.hands[1].points.indices.contains(8) ? snapshot.hands[1].points[8] : TrackedPoint(x: -1, y: -1, z: 0, confidence: 0)
                            let tipDistance = hypot(tip0.x - tip1.x, tip0.y - tip1.y)
                            let palmDistance = hypot(snapshot.hands[0].palm.x - snapshot.hands[1].palm.x, snapshot.hands[0].palm.y - snapshot.hands[1].palm.y)
                            let threshold = min(0.55, max(0.16, (snapshot.hands[0].scale + snapshot.hands[1].scale) * 1.45))
                            summary += " 掌距=\(String(format: "%.3f", palmDistance)) 掌距阈值=\(String(format: "%.3f", threshold)) 指尖距=\(String(format: "%.3f", tipDistance))"
                        }
                        self.logDiagnostic(summary)
                    }
                }
            }
        }
    }

    // MARK: - Script input and callbacks

    func makeScriptInput(time: Double, dt: Double, tracking override: TrackingSnapshot? = nil) -> ScriptFrameInput {
        let tracking = override ?? latestTracking
        let manifest = activeManifest
        let now = ProcessInfo.processInfo.systemUptime
        let age = tracking.timestamp > 0 ? max(0, now - tracking.timestamp) : 999
        let fresh = age <= 0.15
        var hands = fresh ? tracking.hands : []
        var face = fresh ? tracking.face : nil
        var body = fresh ? tracking.body : nil
        let ageMs = min(age, 9999) * 1000
        for index in hands.indices { hands[index].ageMs = ageMs }
        face?.ageMs = ageMs
        body?.ageMs = ageMs

        let emptySegmentation = SegmentationPayload(
            available: false, bounds: NormalizedRect(x: 0, y: 0, width: 0, height: 0),
            coverage: 0, columns: 0, rows: 0, values: [], ageMs: ageMs
        )
        var segmentation = emptySegmentation
        if fresh, manifest?.permissionSet.contains(.segmentation) == true,
           let payload = tracking.segmentation?.payload, payload.available {
            segmentation = payload
            segmentation.ageMs = ageMs
        }
        var depth = DepthPayload.none
        if manifest?.permissionSet.contains(.depth) == true,
           let lidar = latestLiDARDepth, now - lidar.hostTime <= 0.15 {
            depth = lidar.payload
            depth.ageMs = min(max(0, now - lidar.hostTime), 9999) * 1000
        } else if fresh, tracking.depth.source != "none" {
            depth = tracking.depth
            depth.ageMs = ageMs
        }
        let oriented = format.orientedSize(portrait: orientation.isPortrait)
        return ScriptFrameInput(
            time: time, dt: dt,
            frame: FrameDescriptor(
                width: oriented.width, height: oriented.height,
                orientation: orientation.rawValue, mirrored: facing == .front
            ),
            hands: hands, face: face, body: body,
            segmentation: segmentation, depth: depth, params: paramValues
        )
    }

    private func configureRuntimeCallbacks(for runtime: ScriptRuntime) {
        runtime.onCommands = { [weak self, weak runtime] commands in
            Task { @MainActor [weak self, weak runtime] in
                guard let self, let runtime, self.runtime === runtime else { return }
                self.applyRuntimeCommands(commands)
            }
        }
        runtime.onFault = { [weak self, weak runtime] error in
            Task { @MainActor [weak self, weak runtime] in
                guard let self, let runtime, self.runtime === runtime else { return }
                self.handleRuntimeFault(error)
            }
        }
        runtime.onLoaded = { [weak self, weak runtime] generation, result in
            Task { @MainActor [weak self, weak runtime] in
                guard let self, let runtime, self.runtime === runtime else { return }
                self.handleRuntimeLoaded(generation: generation, result: result)
            }
        }
        runtime.onLoadTimeout = { [weak self, weak runtime] generation, error in
            Task { @MainActor [weak self, weak runtime] in
                guard let self, let runtime, self.runtime === runtime else { return }
                guard generation == self.pendingLoadGeneration else { return }
                self.handleRuntimeLoadTimeout(generation: generation, error: error)
            }
        }
    }

    private func handleRuntimeLoaded(generation: UUID, result: Result<ScriptLoadResult, ScriptError>) {
        guard generation == pendingLoadGeneration else { return }
        pendingLoadGeneration = nil
        switch result {
        case .success(let loaded):
            guard loaded.generation == self.generation else { return }
            runtimeStatus = .ready
            runtimeNotice = nil
            logDiagnostic("脚本就绪 · \(activeManifest?.name ?? "?") · 初始化命令=\(loaded.commands.count)")
            applyRuntimeCommands(loaded.commands)
        case .failure(let error):
            logDiagnostic("脚本加载失败 · \(error.errorDescription ?? error.message)")
            runtimeStatus = .failed(error.errorDescription ?? "脚本加载失败")
            runtimeNotice = error.errorDescription
            let message = error.errorDescription ?? "脚本加载失败"
            rollbackAfterActivationFailure(message: "效果脚本未能加载：\(message)")
        }
    }

    private func handleRuntimeLoadTimeout(generation: UUID, error: ScriptError) {
        guard generation == pendingLoadGeneration else { return }
        pendingLoadGeneration = nil
        logDiagnostic("脚本初始化超时 · \(error.errorDescription ?? error.message)")
        runtimeStatus = .failed(error.errorDescription ?? "脚本初始化超时")
        runtimeNotice = error.errorDescription
        let message = error.errorDescription ?? "初始化超时"
        replaceRuntimeAfterFault()
        rollbackAfterActivationFailure(message: "该效果初始化超过安全预算，已取消加载。\(message)")
    }

    private func applyRuntimeCommands(_ commands: [ScriptCommand]) {
        guard runtimeStatus == .ready, let renderer else { return }
        var particleAdds = 0
        var soundAdds = 0
        for command in commands {
            switch command {
            case .setUniform(let key, let value):
                renderer.applyUniform(key: key, value: value)
            case .spawnParticle(let spec):
                renderer.spawnParticle(spec)
                particleAdds += 1
            case .playSound(let path):
                playAssetSound(path)
                soundAdds += 1
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !commands.isEmpty, now - lastCommandDiagnosticAt >= 1.0 {
            lastCommandDiagnosticAt = now
            let extras = renderer.uniforms.extras
            logDiagnostic(String(
                format: "脚本输出 · 命令=%d 粒子新增=%d 音效=%d extra=[%.3f %.3f %.3f %.3f]",
                commands.count, particleAdds, soundAdds, extras.x, extras.y, extras.z, extras.w
            ))
        }
    }

    private func handleRuntimeFault(_ error: ScriptError) {
        let message = error.errorDescription ?? "脚本运行时错误"
        logDiagnostic("运行时故障 · \(activeManifest?.name ?? "?") · \(message)")
        runtimeNotice = message
        let failedID = selectedEffectID
        clearActiveEffect()
        if let failedID, let effect = effects.first(where: { $0.id == failedID }) {
            try? repository?.setEnabled(effect, enabled: false)
            try? reloadEffects()
        }
        replaceRuntimeAfterFault()
        alert = IdentifiedMessage(
            title: "已停用该效果",
            message: "\(message)。为保护相机，脚本已停止并切回原始取景；可在特效库中重新启用或编辑后再试。"
        )
    }

    private func replaceRuntimeAfterFault() {
        runtime.unload()
        runtime = ScriptRuntime()
        configureRuntimeCallbacks(for: runtime)
        pendingLoadGeneration = nil
    }

    private func playAssetSound(_ path: String) {
        guard let repository, let effect = effects.first(where: { $0.id == selectedEffectID }) else { return }
        let url = repository.packageURL(for: effect).appendingPathComponent("assets/" + path)
        if isRecording, let start = recordingStartHost {
            // Schedule the bundled sound into the post-roll mix instead of
            // playing it through the speaker where the microphone could
            // capture it a second time.
            let offset = max(0, ProcessInfo.processInfo.systemUptime - start)
            recordingSoundEvents.append(EffectSoundEvent(url: url, offset: offset))
        } else if !isRecording, let player = try? AVAudioPlayer(contentsOf: url) {
            player.prepareToPlay()
            player.play()
            audioPlayers.append(player)
            if audioPlayers.count > 8 {
                audioPlayers.removeFirst(audioPlayers.count - 8)
            }
        }
    }

    // MARK: - Effect activation

    func selectEffect(_ id: String?) {
        guard !isRecording, !isPreparingRecording, !isFinalizing else { return }
        if let id {
            guard let effect = effects.first(where: { $0.id == id && $0.enabled }) else { return }
            if reviewMode && !effect.isBuiltIn {
                alert = IdentifiedMessage(title: "审查模式已开启", message: "当前仅允许使用内置特效。可在设置中关闭“仅内置特效”后再选择此效果。")
                return
            }
            persistParamsNow()
            let previous = selectedEffectID
            if previous == id, runtimeStatus == .ready { return }
            guard let manifest = effect.manifest else {
                alert = IdentifiedMessage(title: "效果已损坏", message: "manifest 无法读取，请从特效库删除或重新导入。")
                return
            }
            startActivation(effect, manifest: manifest, previousID: previous)
        } else {
            persistParamsNow()
            previousEffectID = selectedEffectID
            clearActiveEffect()
        }
    }

    func startActivation(_ effect: InstalledEffect, manifest: EffectManifest, previousID: String?) {
        guard let repository, let renderer else {
            alert = IdentifiedMessage(title: "无法启用效果", message: "Metal 渲染器不可用或本地库未打开。")
            return
        }
        logDiagnostic("启用效果 · \(manifest.name) · 权限=\(manifest.permissions.map(\.rawValue).joined(separator: ","))")
        let merged = mergedParams(for: manifest, saved: effect.savedParamValues)
        if manifest.id == Self.hollowNativeID {
            do {
                try renderer.loadHollowPurpleNative()
            } catch {
                logDiagnostic("原生 Metal 加载失败 · \(error.localizedDescription)")
                alert = IdentifiedMessage(
                    title: "效果未能加载",
                    message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                )
                return
            }
            runtime.unload()
            generation = nil
            pendingLoadGeneration = nil
            previousEffectID = previousID
            selectedEffectID = effect.id
            activeManifest = manifest
            paramValues = merged
            latestTracking = .empty
            runtimeStatus = .ready
            runtimeNotice = nil
            effectStartedAt = ProcessInfo.processInfo.systemUptime
            lastEffectTime = nil
            recordingElapsed = 0
            cameraController.setDepthEnabled(false)
            latestLiDARDepth = nil
            lastHollowPhase = .idle
            hollowStateMachine.reset(at: 0)
            applyHollowVisualParams()
            logDiagnostic("原生特效就绪 · 虚式·茈 · 单手模式（食指=蓝 拇指=红）")
            return
        }
        let shader: String
        do {
            shader = try repository.loadShader(for: effect)
            try renderer.loadEffect(id: effect.id, metalSource: shader)
            try renderer.loadParticleTextures(
                packageRoot: repository.packageURL(for: effect), assetPaths: manifest.assets
            )
            logDiagnostic("Metal 就绪 · \(manifest.name) · 图片资源=\(manifest.assets.filter { EffectPackageRules.assetKind(for: $0) == .image }.count)")
        } catch {
            renderer.clearEffect()
            logDiagnostic("Metal 加载失败 · \(manifest.name) · \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            alert = IdentifiedMessage(
                title: "效果未能加载",
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
            return
        }
        guard let source = repository.loadActiveSource(for: effect) else {
            logDiagnostic("脚本源缺失 · \(manifest.name)")
            alert = IdentifiedMessage(title: "脚本缺失", message: "effect.js 无法读取，效果未启用。")
            renderer.clearEffect()
            return
        }
        cameraController.setDepthEnabled(manifest.permissionSet.contains(.depth))

        selectedEffectID = effect.id
        activeManifest = manifest
        paramValues = merged
        latestTracking = .empty
        runtimeStatus = .loading
        runtimeNotice = nil
        previousEffectID = previousID
        effectStartedAt = ProcessInfo.processInfo.systemUptime
        lastEffectTime = nil
        recordingElapsed = 0
        let newGeneration = UUID()
        generation = newGeneration
        pendingLoadGeneration = newGeneration
        let setupInput = makeScriptInput(time: 0, dt: 0, tracking: .empty)
        runtime.load(
            generation: newGeneration, source: source, setupInput: setupInput,
            allowedAssets: Set(manifest.assets)
        )
    }

    private func rollbackAfterActivationFailure(message: String) {
        let failedID = selectedEffectID
        if let previousID = previousEffectID, previousID != failedID,
           let previous = effects.first(where: { $0.id == previousID && $0.enabled }),
           let manifest = previous.manifest,
           !(reviewMode && !previous.isBuiltIn) {
            previousEffectID = nil
            alert = IdentifiedMessage(title: "效果未能加载", message: "\(message)\n已回退到之前的效果。")
            startActivation(previous, manifest: manifest, previousID: nil)
        } else {
            previousEffectID = nil
            alert = IdentifiedMessage(title: "效果未能加载", message: message)
            clearActiveEffect()
        }
    }

    func clearActiveEffect() {
        selectedEffectID = nil
        activeManifest = nil
        paramValues = [:]
        generation = nil
        pendingLoadGeneration = nil
        runtimeNotice = nil
        runtimeStatus = .idle
        latestTracking = .empty
        latestLiDARDepth = nil
        lastEffectTime = nil
        lastHollowPhase = .idle
        hollowStateMachine.reset(at: 0)
        runtime.unload()
        renderer?.clearEffect()
        cameraController.setDepthEnabled(false)
    }

    func mergedParams(for manifest: EffectManifest, saved: [String: ParamValue]) -> [String: ParamValue] {
        var values: [String: ParamValue] = [:]
        for spec in manifest.params {
            if let savedValue = saved[spec.key], savedValue.kind == spec.type {
                values[spec.key] = spec.clamped(savedValue)
            } else {
                values[spec.key] = spec.defaultValue
            }
        }
        return values
    }

    var activeEffect: InstalledEffect? {
        guard let selectedEffectID else { return nil }
        return effects.first(where: { $0.id == selectedEffectID })
    }

    var isNativeHollowActive: Bool {
        activeManifest?.id == Self.hollowNativeID && generation == nil && runtimeStatus == .ready
    }

    var visibleEffects: [InstalledEffect] {
        effects.filter { $0.enabled && (!reviewMode || $0.isBuiltIn) }
    }

    // MARK: - Parameters

    func updateParam(key: String, value: ParamValue) {
        guard let spec = activeManifest?.params.first(where: { $0.key == key }) else { return }
        let clamped = spec.clamped(value)
        guard paramValues[key] != clamped else { return }
        paramValues[key] = clamped
        if isNativeHollowActive { applyHollowVisualParams() }
        paramSaveTask?.cancel()
        paramSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled else { return }
            self?.persistParamsNow()
        }
    }

    func resetParams() {
        guard let manifest = activeManifest else { return }
        paramValues = manifest.defaultParams
        if isNativeHollowActive { applyHollowVisualParams() }
        persistParamsNow()
    }

    func persistParamsNow() {
        paramSaveTask?.cancel()
        paramSaveTask = nil
        guard let repository, let effect = activeEffect, activeManifest != nil else { return }
        try? repository.saveParamValues(paramValues, for: effect)
    }

    private func applyReviewModeChange() {
        if reviewMode {
            if let selected = activeEffect, !selected.isBuiltIn {
                persistParamsNow()
                previousEffectID = nil
                clearActiveEffect()
            }
            editorSession = nil
            if let inspected = pendingImport {
                repository?.cancelImport(inspected)
                pendingImport = nil
            }
        }
    }

    // MARK: - Local diagnostics

    var diagnosticReport: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return diagnostics.map { "\(formatter.string(from: $0.date))  \($0.message)" }.joined(separator: "\n")
    }

    func logDiagnostic(_ message: String) {
        diagnostics.append(DiagnosticLine(message: message))
        if diagnostics.count > 400 {
            diagnostics.removeFirst(diagnostics.count - 400)
        }
        persistDiagnostics()
    }

    func clearDiagnostics() {
        diagnostics.removeAll()
        persistDiagnostics()
    }

    private func applyHollowVisualParams() {
        hollowStateMachine.strength = Float(paramValues["strength"]?.number ?? 1)
        hollowStateMachine.glow = paramValues["glow"]?.boolean ?? true
        if let hex = paramValues["color"]?.colorHex {
            let cleaned = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            if (cleaned.count == 6 || cleaned.count == 8), let value = UInt64(cleaned, radix: 16) {
                let r: UInt64, g: UInt64, b: UInt64, a: UInt64
                if cleaned.count == 6 {
                    r = (value >> 16) & 0xFF; g = (value >> 8) & 0xFF; b = value & 0xFF; a = 255
                } else {
                    r = (value >> 24) & 0xFF; g = (value >> 16) & 0xFF; b = (value >> 8) & 0xFF; a = value & 0xFF
                }
                hollowStateMachine.purpleColor = SIMD4<Float>(
                    Float(r) / 255, Float(g) / 255, Float(b) / 255, Float(a) / 255
                )
            }
        }
    }

    func forceHollowReleaseForDebug() {
        guard isNativeHollowActive else { return }
        let now = max(0, ProcessInfo.processInfo.systemUptime - effectStartedAt)
        hollowStateMachine.debugForceRelease(at: now)
        logDiagnostic("调试：强制释放虚式·茈")
    }

    private var diagnosticFileURL: URL? {
        repository?.root.appendingPathComponent("diagnostics.json")
    }

    private func loadDiagnostics() {
        guard let url = diagnosticFileURL,
              let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([DiagnosticLine].self, from: data) else { return }
        diagnostics = Array(saved.suffix(400))
    }

    private func persistDiagnostics() {
        guard let url = diagnosticFileURL,
              let data = try? JSONEncoder().encode(diagnostics) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
