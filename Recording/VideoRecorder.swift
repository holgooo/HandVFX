import Foundation
@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import AudioToolbox

final class VideoRecorder: @unchecked Sendable {
    let outputURL: URL
    let width: Int
    let height: Int
    let fps: Int
    let includeAudio: Bool

    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStarted = false
    private var finishing = false
    private(set) var acceptedVideoFrames = 0
    private(set) var droppedVideoFrames = 0
    private(set) var firstVideoTime: CMTime?

    init(outputURL: URL, width: Int, height: Int, fps: Int, includeAudio: Bool) {
        self.outputURL = outputURL
        self.width = width
        self.height = height
        self.fps = fps
        self.includeAudio = includeAudio
    }

    func start() throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: outputURL.path) {
            try fileManager.removeItem(at: outputURL)
        }
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw HandVFXError("无法开始录制", "创建视频文件失败：\(error.localizedDescription)")
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.bitrate(width: width, height: height, fps: fps),
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
        )
        guard writer.canAdd(videoInput) else {
            throw HandVFXError("无法开始录制", "视频编码器不接受当前参数")
        }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if includeAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000,
            ]
            let candidate = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            candidate.expectsMediaDataInRealTime = true
            if writer.canAdd(candidate) {
                writer.add(candidate)
                audioInput = candidate
            }
        }
        guard writer.startWriting() else {
            throw HandVFXError("无法开始录制", writer.error?.localizedDescription ?? "编码器启动失败")
        }

        lock.lock()
        self.writer = writer
        self.videoInput = videoInput
        self.audioInput = audioInput
        self.adaptor = adaptor
        self.sessionStarted = false
        self.finishing = false
        self.acceptedVideoFrames = 0
        self.droppedVideoFrames = 0
        self.firstVideoTime = nil
        lock.unlock()
    }

    @discardableResult
    func appendVideo(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) -> Bool {
        lock.lock()
        guard !finishing, let writer, writer.status == .writing,
              let videoInput, let adaptor else {
            lock.unlock()
            return false
        }
        if !sessionStarted {
            writer.startSession(atSourceTime: presentationTime)
            sessionStarted = true
            firstVideoTime = presentationTime
        }
        guard videoInput.isReadyForMoreMediaData else {
            droppedVideoFrames += 1
            lock.unlock()
            return false
        }
        let accepted = adaptor.append(pixelBuffer, withPresentationTime: presentationTime)
        if accepted {
            acceptedVideoFrames += 1
        } else {
            droppedVideoFrames += 1
        }
        lock.unlock()
        return accepted
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !finishing, sessionStarted, let writer, writer.status == .writing,
              let audioInput, audioInput.isReadyForMoreMediaData else { return }
        _ = audioInput.append(sampleBuffer)
    }

    func finish(completion: @escaping @Sendable (Result<URL, HandVFXError>) -> Void) {
        lock.lock()
        guard let writer, let videoInput, !finishing else {
            lock.unlock()
            completion(.failure(HandVFXError("录制未开始", "没有可保存的录制")))
            return
        }
        finishing = true
        let audioInput = self.audioInput
        let accepted = acceptedVideoFrames
        lock.unlock()

        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        let url = outputURL
        writer.finishWriting {
            if writer.status == .completed, accepted > 0 {
                completion(.success(url))
            } else {
                let message = writer.error?.localizedDescription ?? (accepted == 0 ? "没有录到有效视频帧" : "视频封装失败")
                completion(.failure(HandVFXError("保存录制失败", message)))
            }
        }
    }

    private static func bitrate(width: Int, height: Int, fps: Int) -> Int {
        let is4K = width >= 2160 || height >= 2160
        if is4K { return fps >= 60 ? 52_000_000 : 32_000_000 }
        return fps >= 60 ? 16_000_000 : 10_000_000
    }
}
