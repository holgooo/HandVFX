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

final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.handvfx.camera.session")
    private let videoQueue = DispatchQueue(label: "com.handvfx.camera.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.handvfx.camera.audio", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var audioRequested = false
    private var audioConfigured = false
    private var currentPosition: CameraFacing = .back
    private var currentFormat: CaptureFormat = .hd60
    private var currentOrientation: CaptureOrientation = .portrait
    private var configured = false

    var onFrame: (@Sendable (FramePacket) -> Void)?
    var onAudio: (@Sendable (AudioPacket) -> Void)?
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

    private static func matchingFormat(for device: AVCaptureDevice, width: Int, height: Int, fps: Int) -> AVCaptureDevice.Format? {
        device.formats.first { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard Int(dimensions.width) == width, Int(dimensions.height) == height else { return false }
            return format.videoSupportedFrameRateRanges.contains { range in
                Double(fps) >= range.minFrameRate - 0.01 && Double(fps) <= range.maxFrameRate + 0.01
            }
        }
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
        guard let device = AVCaptureDevice.default(
            .builtInWideAngleCamera, for: .video,
            position: currentPosition == .back ? .back : .front
        ) else {
            throw HandVFXError("相机不可用", "当前设备没有可用的摄像头")
        }
        guard let format = Self.matchingFormat(for: device, width: currentFormat.width, height: currentFormat.height, fps: currentFormat.fps) else {
            throw HandVFXError("格式不支持", "当前摄像头不支持 \(currentFormat.shortTitle)")
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(currentFormat.fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            throw HandVFXError("相机配置失败", error.localizedDescription)
        }

        let newVideoInput: AVCaptureDeviceInput
        do {
            newVideoInput = try AVCaptureDeviceInput(device: device)
        } catch {
            throw HandVFXError("相机不可用", error.localizedDescription)
        }

        session.beginConfiguration()
        removeCurrentInputs()
        if session.outputs.contains(where: { $0 === videoOutput }) { session.removeOutput(videoOutput) }
        if session.outputs.contains(where: { $0 === audioOutput }) { session.removeOutput(audioOutput) }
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
        guard let connection = videoOutput.connection(with: .video) else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = currentPosition == .front
        }
        let angle = Self.videoRotationAngle(orientation: currentOrientation, facing: currentPosition)
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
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

    // MARK: - Session notifications

    @objc private func sessionWasInterrupted(_ notification: Notification) {
        onEvent?(.interrupted("相机被系统中断"))
    }

    @objc private func sessionInterruptionEnded(_ notification: Notification) {
        onEvent?(.interruptionEnded)
    }

    @objc private func sessionRuntimeError(_ notification: Notification) {
        let message: String
        if let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error {
            message = error.localizedDescription
        } else {
            message = "相机会话发生错误"
        }
        onEvent?(.failed(message))
    }
}
