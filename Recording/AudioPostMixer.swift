import Foundation
@preconcurrency import AVFoundation
import CoreMedia

/// One effect sound triggered while a recording was running. `offset` is the
/// wall-clock distance from the first accepted video frame.
struct EffectSoundEvent: Sendable {
    let url: URL
    let offset: TimeInterval
}

/// Adds effect sounds to a finished recording without changing the video.
///
/// The recorder writes HEVC video and (when enabled) one microphone AAC track.
/// Finished files are remuxed through an AVMutableComposition: the original
/// video/mic tracks are copied, and each effect sound is inserted as an extra
/// non-overlapping audio-track segment. An audio mix keeps every track audible.
/// A failed mix never discards the original recording; the caller falls back
/// to that URL and reports the failure.
enum AudioPostMixer {
    enum MixError: LocalizedError {
        case cannotCreateComposition
        case cannotCreateExporter
        case unsupportedFileType
        case exportFailed(String)
        case noAudio

        var errorDescription: String? {
            switch self {
            case .cannotCreateComposition: return "无法创建音效混合工程"
            case .cannotCreateExporter: return "无法创建音频混合导出器"
            case .unsupportedFileType: return "导出器不支持 MP4 容器"
            case .exportFailed(let reason): return "音效混合失败：\(reason)"
            case .noAudio: return "录制中没有可混合的音轨"
            }
        }
    }

    /// Greedily packs clips into non-overlapping groups. Each group becomes one
    /// composition audio track. Clips with overlapping ranges go to separate
    /// groups, so concurrent sound triggers stay audible.
    static func scheduleTracks(for events: [EffectSoundEvent], assets: [URL: AVURLAsset]) -> [[EffectSoundEvent]] {
        var tracks: [[EffectSoundEvent]] = []
        var occupiedUntil: [TimeInterval] = []
        for event in events.sorted(by: { $0.offset < $1.offset }) {
            guard let asset = assets[event.url],
                  let duration = try? asset.duration.seconds,
                  duration.isFinite, duration > 0 else { continue }
            let start = max(0, event.offset)
            let end = start + duration
            if let index = occupiedUntil.firstIndex(where: { $0 <= start + 0.001 }) {
                tracks[index].append(event)
                occupiedUntil[index] = end
            } else {
                tracks.append([event])
                occupiedUntil.append(end)
            }
        }
        return tracks
    }

    /// Returns the URL of a new MP4. On failure, the source URL is untouched.
    @MainActor
    static func mix(videoURL: URL, events: [EffectSoundEvent]) async throws -> URL {
        guard !events.isEmpty else { return videoURL }
        let fileManager = FileManager.default
        let source = AVURLAsset(url: videoURL)
        guard let sourceVideo = source.tracks(withMediaType: .video).first else {
            throw MixError.noAudio
        }

        var assets: [URL: AVURLAsset] = [:]
        for event in events {
            if assets[event.url] == nil {
                let asset = AVURLAsset(url: event.url)
                guard asset.tracks(withMediaType: .audio).first != nil else { continue }
                assets[event.url] = asset
            }
        }
        let scheduledTracks = scheduleTracks(for: events, assets: assets)
        guard !scheduledTracks.isEmpty else { throw MixError.noAudio }

        let composition = AVMutableComposition()
        let sourceDuration = source.duration
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MixError.cannotCreateComposition
        }
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: sourceDuration), of: sourceVideo, at: .zero)
        videoTrack.preferredTransform = sourceVideo.preferredTransform

        var mixInputs: [AVMutableAudioMixInputParameters] = []
        if let sourceAudio = source.tracks(withMediaType: .audio).first,
           let microphoneTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try microphoneTrack.insertTimeRange(CMTimeRange(start: .zero, duration: sourceDuration), of: sourceAudio, at: .zero)
            let parameters = AVMutableAudioMixInputParameters(track: microphoneTrack)
            parameters.setVolume(1, at: .zero)
            mixInputs.append(parameters)
        }

        for group in scheduledTracks {
            guard let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw MixError.cannotCreateComposition
            }
            for event in group {
                guard let asset = assets[event.url], let sourceTrack = asset.tracks(withMediaType: .audio).first else { continue }
                let duration = asset.duration
                let start = CMTime(seconds: max(0, event.offset), preferredTimescale: 600)
                let range = CMTimeRange(start: .zero, duration: duration)
                try audioTrack.insertTimeRange(range, of: sourceTrack, at: start)
            }
            let parameters = AVMutableAudioMixInputParameters(track: audioTrack)
            parameters.setVolume(1, at: .zero)
            mixInputs.append(parameters)
        }

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = mixInputs
        let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality)
        guard let export else { throw MixError.cannotCreateExporter }
        guard export.supportedFileTypes.contains(.mp4) else { throw MixError.unsupportedFileType }
        let output = fileManager.temporaryDirectory
            .appendingPathComponent("HandVFX-mixed-\(UUID().uuidString).mp4")
        if fileManager.fileExists(atPath: output.path) { try? fileManager.removeItem(at: output) }
        export.outputURL = output
        export.outputFileType = .mp4
        export.audioMix = audioMix
        export.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { continuation in
            export.exportAsynchronously {
                continuation.resume()
            }
        }
        guard export.status == .completed else {
            throw MixError.exportFailed(export.error?.localizedDescription ?? "导出器未完成")
        }
        return output
    }
}
