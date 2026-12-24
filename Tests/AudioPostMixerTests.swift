import XCTest
import AVFoundation
import CoreVideo
import Darwin
@testable import HandVFX

@MainActor
final class AudioPostMixerTests: XCTestCase {
    /// End-to-end simulator smoke test: synthesize a tiny H.264 source clip and
    /// a WAV effect, run the same post-mix path as recording finalization, and
    /// verify that the output MP4 has both an image and an audio track.
    func testMixAddsEffectAudioToVideoFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandVFX-mix-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let videoURL = directory.appendingPathComponent("source.mp4")
        let soundURL = directory.appendingPathComponent("effect.wav")
        try await makeSilentVideo(at: videoURL, frames: 18, fps: 30)
        try makeTone(at: soundURL, duration: 0.2)
        let before = AVURLAsset(url: videoURL)
        XCTAssertEqual(before.tracks(withMediaType: .audio).count, 0)

        let mixedURL = try await AudioPostMixer.mix(
            videoURL: videoURL,
            events: [
                EffectSoundEvent(url: soundURL, offset: 0.1),
                EffectSoundEvent(url: soundURL, offset: 0.12),
            ]
        )
        defer { try? FileManager.default.removeItem(at: mixedURL) }
        XCTAssertNotEqual(mixedURL, videoURL)
        XCTAssertEqual(mixedURL.pathExtension, "mp4")

        let mixed = AVURLAsset(url: mixedURL)
        XCTAssertEqual(mixed.tracks(withMediaType: .video).count, 1)
        XCTAssertEqual(mixed.tracks(withMediaType: .audio).count, 1)
        XCTAssertGreaterThanOrEqual(mixed.duration.seconds, 0.59)
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))
    }

    private func makeSilentVideo(at url: URL, frames: Int, fps: Int) async throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: 64,
                AVVideoHeightKey: 64,
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64,
            ]
        )
        guard writer.canAdd(input) else { throw MixTestError.cannotAddInput }
        writer.add(input)
        guard writer.startWriting() else { throw MixTestError.writer(writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary,
                &pixelBuffer
            )
            guard status == kCVReturnSuccess, let pixelBuffer else { throw MixTestError.pixelBuffer }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, 0x28, CVPixelBufferGetDataSize(pixelBuffer))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
            guard adaptor.append(pixelBuffer, withPresentationTime: time) else {
                throw MixTestError.writer(writer.error?.localizedDescription ?? "append")
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else {
            throw MixTestError.writer(writer.error?.localizedDescription ?? "finish")
        }
    }

    private func makeTone(at url: URL, duration: TimeInterval) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1) else {
            throw MixTestError.audioFormat
        }
        let audioFile = try AVAudioFile(forWriting: url, settings: format.settings)
        let frameCount = AVAudioFrameCount(48_000 * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let samples = buffer.floatChannelData?[0] else {
            throw MixTestError.audioBuffer
        }
        buffer.frameLength = frameCount
        for index in 0..<Int(frameCount) {
            samples[index] = 0.12 * sin(Float(index) * 2 * .pi * 440 / 48_000)
        }
        try audioFile.write(from: buffer)
    }
}

private enum MixTestError: LocalizedError {
    case cannotAddInput
    case pixelBuffer
    case audioFormat
    case audioBuffer
    case writer(String)

    var errorDescription: String? {
        switch self {
        case .cannotAddInput: return "test writer rejected video input"
        case .pixelBuffer: return "test pixel buffer allocation failed"
        case .audioFormat, .audioBuffer: return "test audio buffer allocation failed"
        case .writer(let message): return "test asset writer failed: \(message)"
        }
    }
}
