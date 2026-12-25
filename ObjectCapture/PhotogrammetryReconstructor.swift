#if !targetEnvironment(simulator)
import Foundation
import RealityKit

/// Local-only reconstruction. Images and checkpoints never leave the device.
@MainActor
enum PhotogrammetryReconstructor {
    static func reconstruct(
        imagesDirectory: URL,
        checkpointsDirectory: URL,
        outputURL: URL,
        quality: ScanQuality,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws -> URL {
        guard PhotogrammetrySession.isSupported else { throw ScanSessionError.unsupportedDevice }
        var configuration = PhotogrammetrySession.Configuration()
        configuration.checkpointDirectory = checkpointsDirectory
        let session = try PhotogrammetrySession(input: imagesDirectory, configuration: configuration)
        // The iOS SDK exposes only `.reduced` for on-device reconstruction;
        // medium/full are macOS-only capabilities.
        let detail: PhotogrammetrySession.Request.Detail = .reduced
        _ = quality
        let request = PhotogrammetrySession.Request.modelFile(url: outputURL, detail: detail)
        try session.process(requests: [request])
        for try await output in session.outputs {
            if Task.isCancelled {
                session.cancel()
                throw CancellationError()
            }
            switch output {
            case .requestProgress(let request, let fraction):
                if case .modelFile = request {
                    progress(min(1, max(0, fraction)))
                }
            case .requestComplete(let request, let result):
                if case .modelFile = request, case .modelFile(let url) = result {
                    return url
                }
            case .processingComplete:
                if FileManager.default.fileExists(atPath: outputURL.path) {
                    return outputURL
                }
            case .requestError(let request, let error):
                if case .modelFile = request {
                    throw NSError(
                        domain: "HandVFX.Photogrammetry", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: error.localizedDescription]
                    )
                }
            default:
                continue
            }
        }
        if FileManager.default.fileExists(atPath: outputURL.path) {
            return outputURL
        }
        throw ScanSessionError.reconstructionFailed
    }
}
#endif
