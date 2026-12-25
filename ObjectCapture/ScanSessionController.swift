#if !targetEnvironment(simulator)
import Foundation
import SwiftUI
import RealityKit

enum ScanQuality: String, CaseIterable, Identifiable {
    case reduced, medium, full

    var id: String { rawValue }
    var title: String {
        switch self {
        case .reduced: return "快速"
        case .medium: return "均衡"
        case .full: return "精细"
        }
    }
}

enum ScanStage: Equatable {
    case idle
    case ready
    case detecting
    case capturing
    case finishing
    case reconstructing
    case reconstructed
    case failed(String)
}

enum ScanSessionError: LocalizedError {
    case unsupportedDevice
    case sessionUnavailable
    case reconstructionFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedDevice: return "此设备不支持 Object Capture 扫描（需要带 LiDAR 的 iPhone）。"
        case .sessionUnavailable: return "扫描会话不可用或已经结束。"
        case .reconstructionFailed: return "端上重建失败，请检查光照与覆盖后重试。"
        }
    }
}

@MainActor
final class ScanSessionController: ObservableObject {
    @Published private(set) var session: ObjectCaptureSession?
    @Published private(set) var stage: ScanStage = .idle
    @Published private(set) var shotCount = 0
    @Published private(set) var feedbackTexts: [String] = []
    @Published private(set) var scanPassCompleted = false
    @Published private(set) var completedPasses = 0
    @Published private(set) var reconstructionProgress: Double = 0
    @Published private(set) var outputURL: URL?
    @Published private(set) var objectCannotFlip = false
    @Published var quality: ScanQuality = .medium

    let jobDirectory: URL
    let imagesDirectory: URL
    let checkpointsDirectory: URL
    let outputFileURL: URL

    private var observationTasks: [Task<Void, Never>] = []
    private var reconstructionTask: Task<Void, Never>?
    private var hasStartedReconstruction = false

    init(baseDirectory: URL? = nil) {
        let fileManager = FileManager.default
        let base: URL
        if let baseDirectory {
            base = baseDirectory
        } else {
            base = (try? fileManager.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            ))?.appendingPathComponent("HandVFX/Scan", isDirectory: true)
                ?? fileManager.temporaryDirectory.appendingPathComponent("HandVFX/Scan", isDirectory: true)
        }
        jobDirectory = base.appendingPathComponent("job-\(UUID().uuidString)", isDirectory: true)
        imagesDirectory = jobDirectory.appendingPathComponent("Images", isDirectory: true)
        checkpointsDirectory = jobDirectory.appendingPathComponent("Checkpoints", isDirectory: true)
        outputFileURL = jobDirectory.appendingPathComponent("model.usdz")
        session = ObjectCaptureSession()
    }

    deinit {
        observationTasks.forEach { $0.cancel() }
        reconstructionTask?.cancel()
    }

    func start() async {
        guard stage == .idle, let session else { return }
        do {
            try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: checkpointsDirectory, withIntermediateDirectories: true)
            var configuration = ObjectCaptureSession.Configuration()
            configuration.checkpointDirectory = checkpointsDirectory
            session.start(imagesDirectory: imagesDirectory, configuration: configuration)
            observe(session)
        } catch {
            stage = .failed("无法创建扫描目录：\(error.localizedDescription)")
        }
    }

    private func observe(_ session: ObjectCaptureSession) {
        observationTasks.append(Task { @MainActor [weak self] in
            for await newState in session.stateUpdates {
                guard let self else { return }
                self.apply(newState)
                if self.stage == .reconstructing { return }
            }
        })
        observationTasks.append(Task { @MainActor [weak self] in
            for await count in session.numberOfShotsTakenUpdates {
                self?.shotCount = count
            }
        })
        observationTasks.append(Task { @MainActor [weak self] in
            for await feedback in session.feedbackUpdates {
                guard let self else { return }
                self.feedbackTexts = self.describe(feedback)
                self.objectCannotFlip = feedback.contains(.objectNotFlippable)
            }
        })
        observationTasks.append(Task { @MainActor [weak self] in
            for await completed in session.userCompletedScanPassUpdates {
                guard let self else { return }
                self.scanPassCompleted = completed
                if completed {
                    self.completedPasses = min(3, self.completedPasses + 1)
                }
            }
        })
    }

    private func apply(_ state: ObjectCaptureSession.CaptureState) {
        switch state {
        case .initializing:
            stage = .idle
        case .ready:
            stage = .ready
            feedbackTexts = []
        case .detecting:
            stage = .detecting
        case .capturing:
            stage = .capturing
        case .finishing:
            stage = .finishing
        case .completed:
            stage = .reconstructing
            let completedSession = session
            observationTasks.forEach { $0.cancel() }
            observationTasks.removeAll()
            session = nil
            _ = completedSession
            beginReconstruction()
        case .failed(let error):
            observationTasks.forEach { $0.cancel() }
            observationTasks.removeAll()
            session = nil
            stage = .failed(userMessage(for: error))
        @unknown default:
            break
        }
    }

    @discardableResult
    func beginDetection() -> Bool {
        guard let session else { return false }
        let started = session.startDetecting()
        return started
    }

    func startCapturing() {
        session?.startCapturing()
    }

    func beginNextPass() {
        guard let session else { return }
        if objectCannotFlip {
            session.beginNewScanPass()
        } else {
            // Three height layers without requiring the user to flip a tree.
            session.beginNewScanPass()
        }
        scanPassCompleted = false
    }

    func requestManualShot() {
        session?.requestImageCapture()
    }

    var canRequestManualShot: Bool { session?.canRequestImageCapture ?? false }

    func finish() {
        session?.finish()
    }

    func cancel() {
        observationTasks.forEach { $0.cancel() }
        observationTasks.removeAll()
        reconstructionTask?.cancel()
        reconstructionTask = nil
        session?.cancel()
        session = nil
        cleanupWorkingDirectory()
    }

    func cleanupWorkingDirectory() {
        try? FileManager.default.removeItem(at: jobDirectory)
    }

    private func beginReconstruction() {
        guard !hasStartedReconstruction else { return }
        hasStartedReconstruction = true
        reconstructionProgress = 0
        let images = imagesDirectory
        let checkpoints = checkpointsDirectory
        let output = outputFileURL
        let quality = quality
        reconstructionTask = Task { @MainActor [weak self] in
            do {
                let url = try await PhotogrammetryReconstructor.reconstruct(
                    imagesDirectory: images, checkpointsDirectory: checkpoints,
                    outputURL: output, quality: quality
                ) { [weak self] progress in
                    self?.reconstructionProgress = progress
                }
                guard let self else { return }
                self.reconstructionProgress = 1
                self.outputURL = url
                self.stage = .reconstructed
            } catch is CancellationError {
                return
            } catch {
                self?.stage = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func describe(_ feedback: Set<ObjectCaptureSession.Feedback>) -> [String] {
        var result: [String] = []
        for item in feedback {
            switch item {
            case .objectTooClose: result.append("请把手机稍微拿远一点")
            case .objectTooFar: result.append("请靠近物体一些")
            case .movingTooFast: result.append("移动太快，请放慢")
            case .environmentLowLight: result.append("光线偏暗，请增加照明")
            case .environmentTooDark: result.append("环境太暗，请开灯")
            case .outOfFieldOfView: result.append("请把物体放回画面内")
            case .objectNotDetected: result.append("没识别到物体，请对准并调整取景框")
            case .overCapturing: result.append("拍摄已足够，可继续下一圈或结束")
            case .objectNotFlippable: result.append("该物体不适合翻面，保持直立多绕几圈")
            default: result.append("请按画面提示调整")
            }
        }
        return result.sorted()
    }

    private func userMessage(for error: Error) -> String {
        let description = error.localizedDescription
        let lower = description.lowercased()
        if lower.contains("light") {
            return "光照不足或过暗，无法完成扫描。请增加均匀照明后重试。"
        }
        if lower.contains("capture") || lower.contains("image") || lower.contains("object") {
            return "采集数据不足或覆盖不完整。请绕物体完成三层拍摄环，约 20–60 张，并保持物体静止。"
        }
        return "扫描失败：\(description)"
    }
}
#endif
