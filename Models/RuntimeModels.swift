import Foundation
import CoreVideo
import CoreMedia

// MARK: - Capture configuration

enum CameraFacing: String, Codable, CaseIterable, Sendable {
    case back
    case front

    var title: String { self == .back ? "后置" : "前置" }
}

enum CaptureOrientation: String, Codable, Sendable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    var isPortrait: Bool { self == .portrait || self == .portraitUpsideDown }

    var localizedTitle: String {
        switch self {
        case .portrait: return "竖屏"
        case .portraitUpsideDown: return "竖屏倒置"
        case .landscapeLeft: return "横屏（左）"
        case .landscapeRight: return "横屏（右）"
        }
    }

    var videoRotationAngle: CGFloat {
        switch self {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        }
    }
}

struct CaptureFormat: Hashable, Identifiable, Codable, Sendable {
    let rawValue: String
    let width: Int
    let height: Int
    let fps: Int

    var id: String { rawValue }
    var title: String { "\(height >= 2160 ? "4K" : "1080p")\(fps)" }
    var shortTitle: String { "\(height >= 2160 ? "4K" : "1080p") / \(fps)fps" }
    var outputWidth: Int { width }
    var outputHeight: Int { height }

    func orientedSize(portrait: Bool) -> (width: Int, height: Int) {
        portrait ? (width: height, height: width) : (width: width, height: height)
    }

    static let hd30 = CaptureFormat(rawValue: "hd30", width: 1920, height: 1080, fps: 30)
    static let hd60 = CaptureFormat(rawValue: "hd60", width: 1920, height: 1080, fps: 60)
    static let uhd30 = CaptureFormat(rawValue: "uhd30", width: 3840, height: 2160, fps: 30)
    static let uhd60 = CaptureFormat(rawValue: "uhd60", width: 3840, height: 2160, fps: 60)
    static let all: [CaptureFormat] = [.hd30, .hd60, .uhd30, .uhd60]
}

struct FramePacket: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    let presentationTime: CMTime
    let hostTime: TimeInterval

    var seconds: Double { presentationTime.seconds.isFinite ? presentationTime.seconds : hostTime }
}

// MARK: - Tracking data

struct TrackedPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var z: Double = 0
    var confidence: Double
}

struct NormalizedRect: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct HandObservation: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var handedness: String
    var confidence: Double
    var palm: TrackedPoint
    var scale: Double
    var points: [TrackedPoint]
    var ageMs: Double = 0
}

struct FaceObservation: Codable, Hashable, Sendable {
    var confidence: Double
    var center: TrackedPoint
    var size: TrackedPoint
    var angle: Double
    var landmarks: [String: [TrackedPoint]]
    var ageMs: Double = 0
}

struct BodyObservation: Codable, Hashable, Sendable {
    var confidence: Double
    var joints: [String: TrackedPoint]
    var ageMs: Double = 0
}

struct SegmentationPayload: Codable, Hashable, Sendable {
    var available: Bool
    var bounds: NormalizedRect
    var coverage: Double
    var columns: Int
    var rows: Int
    var values: [Double]
    var ageMs: Double = 0
}

struct SegmentationRuntime: @unchecked Sendable {
    var payload: SegmentationPayload
    var pixelBuffer: CVPixelBuffer?
}

struct DepthPayload: Codable, Hashable, Sendable {
    var source: String
    var metric: Bool
    var columns: Int
    var rows: Int
    var values: [Double]
    var ageMs: Double = 0

    static let none = DepthPayload(source: "none", metric: false, columns: 0, rows: 0, values: [], ageMs: 0)
}

struct TrackingSnapshot: @unchecked Sendable {
    var hands: [HandObservation] = []
    var face: FaceObservation?
    var body: BodyObservation?
    var segmentation: SegmentationRuntime?
    var depth: DepthPayload = .none
    var timestamp: TimeInterval = 0

    static let empty = TrackingSnapshot()
}

// MARK: - Script frame input (pure Codable data)

struct FrameDescriptor: Codable, Sendable {
    var width: Int
    var height: Int
    var orientation: String
    var mirrored: Bool
}

struct ScriptFrameInput: Codable, Sendable {
    var time: Double
    var dt: Double
    var frame: FrameDescriptor
    var hands: [HandObservation]
    var face: FaceObservation?
    var body: BodyObservation?
    var segmentation: SegmentationPayload
    var depth: DepthPayload
    var params: [String: ParamValue]

    static let empty = ScriptFrameInput(
        time: 0, dt: 0,
        frame: FrameDescriptor(width: 1920, height: 1080, orientation: "portrait", mirrored: false),
        hands: [], face: nil, body: nil,
        segmentation: SegmentationPayload(
            available: false, bounds: NormalizedRect(x: 0, y: 0, width: 0, height: 0),
            coverage: 0, columns: 0, rows: 0, values: [], ageMs: 0
        ),
        depth: .none, params: [:]
    )
}

// MARK: - Script commands

enum ScriptCommand: Sendable, Equatable {
    case setUniform(key: String, value: ScriptScalar)
    case spawnParticle(ParticleSpec)
    case playSound(path: String)
}

enum ScriptScalar: Sendable, Equatable {
    case number(Double)
    case boolean(Bool)
    case color(String)
    case numbers([Double])
}

struct ParticleSpec: Sendable, Equatable {
    var x: Double
    var y: Double
    var vx: Double
    var vy: Double
    var life: Double
    var size: Double
    var color: String
    var endColor: String?
    var texture: String?
}

struct PostFXSettings: Sendable, Equatable {
    var bloom: Float = 0
    var chromatic: Float = 0
    var distortion: Float = 0
    var jitter: Float = 0

    var isActive: Bool { bloom > 0.001 || chromatic > 0.001 || distortion > 0.001 || jitter > 0.001 }
}

// MARK: - Errors

struct HandVFXError: LocalizedError, Sendable {
    let title: String
    let message: String
    init(_ title: String, _ message: String) {
        self.title = title
        self.message = message
    }
    var errorDescription: String? { message }
}

enum FollowUpAction: Sendable, Equatable {
    case none
    case retryRecording
    case retryRecordingSetup
    case retryCamera
    case openSettings
}

struct IdentifiedMessage: Identifiable, Equatable, Sendable {
    let id = UUID()
    let title: String
    let message: String
    let retryLabel: String?
    let secondaryLabel: String?
    let action: FollowUpAction

    init(title: String, message: String, retryLabel: String? = nil, secondaryLabel: String? = nil, action: FollowUpAction = .none) {
        self.title = title
        self.message = message
        self.retryLabel = retryLabel
        self.secondaryLabel = secondaryLabel
        self.action = action
    }
}
