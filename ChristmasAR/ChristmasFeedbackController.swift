import Foundation
import AVFoundation
import CoreHaptics

/// Procedural ascending chime scale + CoreHaptics heartbeat for the growth
/// moment. No audio assets are bundled and playback respects the silent switch
/// via the ambient audio session category.
@MainActor
final class ChristmasFeedbackController {
    private let hapticEngine: CHHapticEngine?
    private let audioEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)
    private var prepared = false

    init() {
        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            hapticEngine = try? CHHapticEngine()
        } else {
            hapticEngine = nil
        }
    }

    func startGrowth() {
        prepareAudioIfNeeded()
        scheduleAscendingScale()
        playGrowthHaptics()
    }

    func stop() {
        player.stop()
        audioEngine.pause()
        hapticEngine?.stop()
        prepared = false
    }

    private func prepareAudioIfNeeded() {
        guard !prepared else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient, options: [.mixWithOthers])
            try session.setActive(true)
            audioEngine.attach(player)
            if let format {
                audioEngine.connect(player, to: audioEngine.mainMixerNode, format: format)
            }
            audioEngine.prepare()
            try audioEngine.start()
            prepared = true
        } catch {
            prepared = false
        }
    }

    private func scheduleAscendingScale() {
        guard let format, prepared else { return }
        let notes: [Double] = [523.25, 587.33, 659.25, 783.99, 880.0, 1046.5, 1174.66, 1318.51, 1567.98]
        let duration = 0.21
        let frames = AVAudioFrameCount(format.sampleRate * duration)
        player.stop()
        for (index, frequency) in notes.enumerated() {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            guard let channel = buffer.floatChannelData?[0] else { continue }
            let amplitude = Float(0.08 + 0.035 * Double(index))
            for frame in 0..<Int(frames) {
                let t = Double(frame) / format.sampleRate
                let attack = min(1, t / 0.015)
                let release = min(1, (duration - t) / 0.06)
                let envelope = max(0, attack * release)
                let fundamental = sin(2 * .pi * frequency * t)
                let overtone = 0.32 * sin(2 * .pi * frequency * 2 * t)
                channel[frame] = Float(fundamental + overtone) * amplitude * Float(envelope)
            }
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        }
        player.play()
    }

    private func playGrowthHaptics() {
        guard let hapticEngine else { return }
        do {
            try hapticEngine.start()
            var events: [CHHapticEvent] = []
            for index in 0..<9 {
                let time = Double(index) * 0.19
                events.append(CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(0.25 + 0.08 * Double(index))),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(0.35 + 0.06 * Double(index))),
                    ],
                    relativeTime: time
                ))
            }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let hapticPlayer = try hapticEngine.makePlayer(with: pattern)
            try hapticPlayer.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Haptics are best-effort on devices that do not expose them.
        }
    }
}
