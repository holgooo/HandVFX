import Foundation
@preconcurrency import AVFoundation
import CoreMedia

final class AudioPacket: @unchecked Sendable {
    let sampleBuffer: CMSampleBuffer
    init(_ sampleBuffer: CMSampleBuffer) { self.sampleBuffer = sampleBuffer }
}

enum CameraEvent: Sendable {
    case started
    case stopped
    case interrupted(String)
    case interruptionEnded
    case failed(String)
}

final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate, @unchecked Sendable {
    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.handvfx.camera.session")
    private let videoQueue = DispatchQueue(label: "com.handvfx.camera.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.handvfx.camera.audio", qos: .userInitiated)
    private let depthQueue = DispatchQueue(label: "com.handvfx.camera.depth", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var audioRequested = false
    private var audioConfigured = false
    private var depthRequested = false
    private var currentPosition: CameraFacing = .back
    private var currentFormat: CaptureFormat = .hd60
    private var currentOrientation: CaptureOrientation = .portrait
    private var configured = false
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?

    var onFrame: (@Sendable (FramePacket) -> Void)?
    var onAudio: (@Sendable (AudioPacket) -> Void)?
    var onDepth: (@Sendable (DepthPayload) -> Void)?
    var onEvent: (@Sendable (CameraEvent) -> Void)?

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sessionWasInterrupted(_:)), name: .AVCaptureSessionWasInterrupted, object: session)
        center.addObserver(self, selector: #selector(sessionInterruptionEnded(_:)), name: .AVCaptureSessionInterruptionEnded, object: session)
        center.addObserver(self, selector: #selector(sessionRuntimeError(_:)), name: .AVCaptureSessionRuntimeError, object: session)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Capability discovery

    static func supportedFormats(for facing: CameraFacing) -> [CaptureFormat] {
        let position: AVCaptureDevice.Position = facing == .back ? .back : .front
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            return []
        }
        return CaptureFormat.all.filter { matchingFormat(for: device, width: $0.width, height: $0.height, fps: $0.fps) != nil }
    }

    private static func matchingFormat(
        for device: AVCaptureDevice, width: Int, height: Int, fps: Int, preferDepth: Bool = false
    ) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard Int(dimensions.width) == width, Int(dimensions.height) == height else { return false }
            return format.videoSupportedFrameRateRanges.contains { range in
                Double(fps) >= range.minFrameRate - 0.01 && Double(fps) <= range.maxFrameRate + 0.01
            }
        }
        if preferDepth, let withDepth = candidates.first(where: { !$0.supportedDepthDataFormats.isEmpty }) {
            return withDepth
        }
        return candidates.first
    }

    // MARK: - Session control

    func start(position: CameraFacing, format: CaptureFormat, orientation: CaptureOrientation, audioEnabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            do {
                self.currentPosition = position
                self.currentFormat = format
                self.currentOrientation = orientation
                self.audioRequested = audioEnabled
                try self.configureSession()
                if !self.session.isRunning { self.session.startRunning() }
                self.configured = true
                self.onEvent?(.started)
            } catch {
                self.onEvent?(.failed(error.localizedDescription))
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
            self.onEvent?(.stopped)
        }
    }

    /// Reconfigure only while not recording. The caller is responsible for
    /// disabling this while a recorder is active.
    func reconfigure(position: CameraFacing, format: CaptureFormat, orientation: CaptureOrientation) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.currentPosition = position
            self.currentFormat = format
            self.currentOrientation = orientation
            do {
                try self.configureSession()
                if !self.session.isRunning { self.session.startRunning() }
                self.onEvent?(.started)
            } catch {
                self.onEvent?(.failed(error.localizedDescription))
            }
        }
    }

    func updateOrientation(_ orientation: CaptureOrientation) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.currentOrientation = orientation
            self.updateVideoConnection()
        }
    }

    /// Depth is only attempted on the back camera when the active effect asks
    /// for `.depth`. Without compatible hardware/formats the controller keeps
    /// running and the script runtime receives the estimated2D fallback.
    func setDepthEnabled(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.depthRequested != enabled else { return }
            self.depthRequested = enabled
            guard self.configured else { return }
            do {
                try self.configureSession()
                if !self.session.isRunning { self.session.startRunning() }
                self.onEvent?(.started)
            } catch {
                self.onEvent?(.failed(error.localizedDescription))
            }
        }
    }

    func enableAudio(completion: @escaping @Sendable (Bool) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self else {
                completion(false)
                return
            }
            self.audioRequested = true
            if self.audioConfigured {
                completion(true)
                return
            }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                completion(false)
                return
            }
            self.session.beginConfiguration()
            self.addAudioIfPossible()
            self.session.commitConfiguration()
            completion(self.audioConfigured)
        }
    }

    // MARK: - Configuration (sessionQueue only)

    private func configureSession() throws {
        let position: AVCaptureDevice.Position = currentPosition == .back ? .back : .front
        var chosenDevice: AVCaptureDevice?
        var chosenFormat: AVCaptureDevice.Format?

        // Prefer the LiDAR depth camera only when this effect asks for depth and
        // the requested video format exists on it. Otherwise keep the normal
        // wide camera (and the estimated2D fallback); never fail recording just
        // because a particular format cannot carry depth.
        if depthRequested && currentPosition == .back,
           let lidar = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back),
           let lidarFormat = Self.matchingFormat(
               for: lidar, width: currentFormat.width, height: currentFormat.height,
               fps: currentFormat.fps, preferDepth: true
           ),
           !lidarFormat.supportedDepthDataFormats.isEmpty {
            chosenDevice = lidar
            chosenFormat = lidarFormat
        } else if let wide = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            chosenDevice = wide
            chosenFormat = Self.matchingFormat(
                for: wide, width: currentFormat.width, height: currentFormat.height,
                fps: currentFormat.fps, preferDepth: depthRequested && currentPosition == .back
            )
        }
        guard let device = chosenDevice, let format = chosenFormat else {
            throw HandVFXError("格式不支持", "当前摄像头不支持 \(currentFormat.shortTitle)")
        }
        // RotationCoordinator accounts for the actual sensor orientation of the
        // current iPhone (including newer front-camera layouts); the previous
        // fixed front/back table rotated front portrait video by 90 degrees.
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)

        var selectedDepthFormat: AVCaptureDevice.Format?
        if depthRequested && currentPosition == .back {
            let supported = format.supportedDepthDataFormats
            selectedDepthFormat = supported.last(where: {
                CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16
            }) ?? supported.first(where: {
                CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat32
            }) ?? supported.first
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            if let selectedDepthFormat { device.activeDepthDataFormat = selectedDepthFormat }
            let duration = CMTime(value: 1, timescale: CMTimeScale(currentFormat.fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            throw HandVFXError(
                "相机配置失败",
                "摄像头可能正被其他 App 占用（如微信视频通话）。请结束通话或关闭其他相机 App 后点重试。原始错误：\(error.localizedDescription)"
            )
        }

        let newVideoInput: AVCaptureDeviceInput
        do {
            newVideoInput = try AVCaptureDeviceInput(device: device)
        } catch {
            throw HandVFXError(
                "相机不可用",
                "摄像头可能正被其他 App 占用（如微信视频通话）。请结束通话或关闭其他相机 App 后点重试。原始错误：\(error.localizedDescription)"
            )
        }

        session.beginConfiguration()
        removeCurrentInputs()
        if session.outputs.contains(where: { $0 === videoOutput }) { session.removeOutput(videoOutput) }
        if session.outputs.contains(where: { $0 === audioOutput }) { session.removeOutput(audioOutput) }
        if session.outputs.contains(where: { $0 === depthOutput }) { session.removeOutput(depthOutput) }
        audioConfigured = false
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard session.canAddInput(newVideoInput) else {
            session.commitConfiguration()
            throw HandVFXError("相机配置失败", "无法添加摄像头输入")
        }
        session.addInput(newVideoInput)
        videoInput = newVideoInput

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        guard session.canAddOutput(videoOutput) else {
            session.commitConfiguration()
            throw HandVFXError("相机配置失败", "无法添加视频输出")
        }
        session.addOutput(videoOutput)
        if depthRequested && currentPosition == .back && selectedDepthFormat != nil {
            depthOutput.isFilteringEnabled = true
            depthOutput.alwaysDiscardsLateDepthData = true
            depthOutput.setDelegate(self, callbackQueue: depthQueue)
            if session.canAddOutput(depthOutput) {
                session.addOutput(depthOutput)
            }
        }
        if audioRequested { addAudioIfPossible() }
        session.commitConfiguration()
        updateVideoConnection()
    }

    private func removeCurrentInputs() {
        if let videoInput, session.inputs.contains(where: { $0 === videoInput }) {
            session.removeInput(videoInput)
        }
        if let audioInput, session.inputs.contains(where: { $0 === audioInput }) {
            session.removeInput(audioInput)
        }
        videoInput = nil
        audioInput = nil
    }

    private func addAudioIfPossible() {
        guard !audioConfigured,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        audioInput = input
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        guard session.canAddOutput(audioOutput) else {
            session.removeInput(input)
            audioInput = nil
            return
        }
        session.addOutput(audioOutput)
        audioConfigured = true
    }

    private func updateVideoConnection() {
        for output in [videoOutput, depthOutput] as [AVCaptureOutput] {
            let mediaType: AVMediaType = output === videoOutput ? .video : .depthData
            guard let connection = output.connection(with: mediaType) else { continue }
            if output === videoOutput, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = currentPosition == .front
            }
            let angle = rotationCoordinator?.videoRotationAngleForHorizonLevelCapture
                ?? Self.videoRotationAngle(orientation: currentOrientation, facing: currentPosition)
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }

    private static func videoRotationAngle(orientation: CaptureOrientation, facing: CameraFacing) -> CGFloat {
        switch orientation {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return facing == .front ? 0 : 180
        case .landscapeRight: return facing == .front ? 180 : 0
        }
    }

    // MARK: - Sample buffers

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            onFrame?(FramePacket(pixelBuffer: pixelBuffer, presentationTime: time, hostTime: ProcessInfo.processInfo.systemUptime))
        } else if output === audioOutput {
            onAudio?(AudioPacket(sampleBuffer))
        }
    }

    /// AVDepthData may arrive as Float16 depth or disparity. Convert to
    /// float32 depth in meters, then downsample to the script's fixed grid.
    func depthDataOutput(
        _ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData,
        timestamp: CMTime, connection: AVCaptureConnection
    ) {
        let converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        guard let payload = DepthFrameSampler.payload(
            fromDepthBuffer: converted.depthDataMap,
            metric: converted.depthDataAccuracy == .absolute
        ) else { return }
        onDepth?(payload)
    }

    // MARK: - Session notifications

    @objc private func sessionWasInterrupted(_ notification: Notification) {
        var message = "相机被系统中断，请稍后点重试。"
        if let raw = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
           let reason = AVCaptureSession.InterruptionReason(rawValue: raw) {
            switch reason {
            case .videoDeviceInUseByAnotherClient:
                message = "摄像头正被其他 App 使用（如微信视频通话）。请先结束通话或关闭视频，再点重试。"
            case .audioDeviceInUseByAnotherClient:
                message = "麦克风正被其他 App 使用（如微信通话）。请先结束通话，再点重试。"
            case .videoDeviceNotAvailableWithMultipleForegroundApps:
                message = "多个 App 同时在前台，相机暂时不可用，请稍后点重试。"
            case .videoDeviceNotAvailableInBackground:
                message = "App 在后台时相机不可用，请回到前台。"
            case .videoDeviceNotAvailableDueToSystemPressure:
                message = "设备温度或负载过高，相机暂时不可用，请稍后点重试。"
            @unknown default:
                break
            }
        }
        onEvent?(.interrupted(message))
    }

    @objc private func sessionInterruptionEnded(_ notification: Notification) {
        onEvent?(.interruptionEnded)
    }

    @objc private func sessionRuntimeError(_ notification: Notification) {
        let message: String
        if let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError {
            if error.domain == AVFoundationErrorDomain,
               error.code == AVError.mediaServicesWereReset.rawValue {
                message = "系统媒体服务被重置，相机正在恢复，请稍后点重试。"
            } else {
                message = "相机运行出错（\(error.localizedDescription)）。若正在微信/其他 App 视频通话，摄像头会被占用，请先结束通话或关闭视频后点重试。"
            }
        } else {
            message = "相机会话发生错误。若正在微信/其他 App 视频通话，请先结束通话后点重试。"
        }
        onEvent?(.failed(message))
    }
}
