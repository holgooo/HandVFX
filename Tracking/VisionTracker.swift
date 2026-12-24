import Foundation
@preconcurrency import Vision
import CoreImage
import CoreVideo
import ImageIO

/// Vision runs off the render loop. At most one tracking pass is in flight, and
/// each pass always uses the latest submitted frame. All coordinates exposed to
/// scripts/rendering are top-left normalized coordinates in the displayed frame.
final class VisionTracker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.handvfx.tracking", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false

    private let sequenceHandler = VNSequenceRequestHandler()
    private let ciContext = CIContext(options: nil)

    var onSnapshot: (@Sendable (TrackingSnapshot) -> Void)?

    func submit(packet: FramePacket, permissions: Set<EffectPermission>) {
        lock.lock()
        guard !busy else {
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.track(pixelBuffer: packet.pixelBuffer, permissions: permissions)
            self.lock.lock()
            self.busy = false
            self.lock.unlock()
            self.onSnapshot?(snapshot)
        }
    }

    private func track(pixelBuffer: CVPixelBuffer, permissions: Set<EffectPermission>) -> TrackingSnapshot {
        var snapshot = TrackingSnapshot.empty
        snapshot.timestamp = ProcessInfo.processInfo.systemUptime
        guard permissions.contains(.handPose) || permissions.contains(.face) ||
              permissions.contains(.bodyPose) || permissions.contains(.segmentation) else {
            snapshot.depth = makeFallbackDepth(snapshot)
            return snapshot
        }

        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = source.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else { return snapshot }
        let scale = min(1, 1280 / extent.width, 720 / extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        var requests: [VNRequest] = []
        let handRequest: VNDetectHumanHandPoseRequest?
        if permissions.contains(.handPose) {
            let request = VNDetectHumanHandPoseRequest()
            request.maximumHandCount = 2
            requests.append(request)
            handRequest = request
        } else { handRequest = nil }
        let faceRequest: VNDetectFaceLandmarksRequest?
        if permissions.contains(.face) {
            let request = VNDetectFaceLandmarksRequest()
            requests.append(request)
            faceRequest = request
        } else { faceRequest = nil }
        let bodyRequest: VNDetectHumanBodyPoseRequest?
        if permissions.contains(.bodyPose) {
            let request = VNDetectHumanBodyPoseRequest()
            requests.append(request)
            bodyRequest = request
        } else { bodyRequest = nil }
        let segmentationRequest: VNGeneratePersonSegmentationRequest?
        if permissions.contains(.segmentation) {
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .balanced
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            requests.append(request)
            segmentationRequest = request
        } else { segmentationRequest = nil }

        do {
            try sequenceHandler.perform(requests, on: scaled, orientation: .up)
        } catch {
            return snapshot
        }

        if let handRequest {
            let observations = (handRequest.results ?? []).prefix(2)
            for (index, observation) in observations.enumerated() {
                if let hand = makeHand(observation, id: index) { snapshot.hands.append(hand) }
            }
        }
        if let faceRequest, let observation = faceRequest.results?.first {
            snapshot.face = makeFace(observation)
        }
        if let bodyRequest, let observation = bodyRequest.results?.first {
            snapshot.body = makeBody(observation)
        }
        if let segmentationRequest, let pixelBuffer = segmentationRequest.results?.first?.pixelBuffer {
            snapshot.segmentation = SegmentationRuntime(payload: makeSegmentationPayload(pixelBuffer), pixelBuffer: pixelBuffer)
        }
        snapshot.depth = makeFallbackDepth(snapshot)
        return snapshot
    }

    // MARK: - Hands

    private static let handJoints: [VNHumanHandPoseObservation.JointName] = [
        .wrist,
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    private func makeHand(_ observation: VNHumanHandPoseObservation, id: Int) -> HandObservation? {
        guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
        var points: [TrackedPoint] = []
        points.reserveCapacity(21)
        for joint in Self.handJoints {
            if let point = recognized[joint], point.confidence > 0.15 {
                points.append(TrackedPoint(
                    x: clamp01(Double(point.location.x)), y: clamp01(1 - Double(point.location.y)),
                    z: 0, confidence: Double(point.confidence)
                ))
            } else {
                points.append(TrackedPoint(x: -1, y: -1, z: 0, confidence: 0))
            }
        }
        guard points.filter({ $0.confidence > 0 }).count >= 6 else { return nil }
        let wrist = points[0]
        let middleMCP = points[9]
        let valid = wrist.confidence > 0 && middleMCP.confidence > 0
        let palm = valid
            ? TrackedPoint(x: (wrist.x + middleMCP.x) / 2, y: (wrist.y + middleMCP.y) / 2, confidence: min(wrist.confidence, middleMCP.confidence))
            : points.first(where: { $0.confidence > 0 }) ?? wrist
        let scale = valid ? max(0.02, hypot(wrist.x - middleMCP.x, wrist.y - middleMCP.y)) : 0.12
        let handedness: String
        switch observation.chirality {
        case .left: handedness = "left"
        case .right: handedness = "right"
        default: handedness = "unknown"
        }
        return HandObservation(
            id: id, handedness: handedness, confidence: Double(observation.confidence),
            palm: palm, scale: scale, points: points, ageMs: 0
        )
    }

    // MARK: - Face

    private func makeFace(_ observation: VNFaceObservation) -> FaceObservation {
        let box = observation.boundingBox
        let topLeftY = 1 - box.origin.y - box.height
        let center = TrackedPoint(
            x: Double(box.midX), y: Double(topLeftY + box.height / 2),
            confidence: Double(observation.confidence)
        )
        let size = TrackedPoint(
            x: Double(box.width), y: Double(box.height),
            confidence: Double(observation.confidence)
        )
        var landmarks: [String: [TrackedPoint]] = [:]
        func add(_ name: String, _ region: VNFaceLandmarkRegion2D?) {
            guard let region else { return }
            landmarks[name] = region.normalizedPoints.map { local in
                let x = box.minX + local.x * box.width
                let yBottom = box.minY + local.y * box.height
                return TrackedPoint(x: clamp01(Double(x)), y: clamp01(Double(1 - yBottom)), confidence: Double(observation.confidence))
            }
        }
        if let facial = observation.landmarks {
            add("faceContour", facial.faceContour)
            add("leftEye", facial.leftEye)
            add("rightEye", facial.rightEye)
            add("leftEyebrow", facial.leftEyebrow)
            add("rightEyebrow", facial.rightEyebrow)
            add("nose", facial.nose)
            add("noseCrest", facial.noseCrest)
            add("medianLine", facial.medianLine)
            add("outerLips", facial.outerLips)
            add("innerLips", facial.innerLips)
            add("leftPupil", facial.leftPupil)
            add("rightPupil", facial.rightPupil)
        }
        return FaceObservation(
            confidence: Double(observation.confidence), center: center, size: size,
            angle: Double(observation.roll?.doubleValue ?? 0), landmarks: landmarks, ageMs: 0
        )
    }

    // MARK: - Body

    private func makeBody(_ observation: VNHumanBodyPoseObservation) -> BodyObservation {
        var joints: [String: TrackedPoint] = [:]
        if let recognized = try? observation.recognizedPoints(.all) {
            for (name, point) in recognized where point.confidence > 0.15 {
                joints[name.rawValue.rawValue] = TrackedPoint(
                    x: clamp01(Double(point.location.x)), y: clamp01(1 - Double(point.location.y)),
                    z: 0, confidence: Double(point.confidence)
                )
            }
        }
        return BodyObservation(confidence: Double(observation.confidence), joints: joints, ageMs: 0)
    }

    // MARK: - Segmentation

    private func makeSegmentationPayload(_ pixelBuffer: CVPixelBuffer) -> SegmentationPayload {
        let columns = 32
        let rows = 32
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return SegmentationPayload(
                available: false, bounds: NormalizedRect(x: 0, y: 0, width: 0, height: 0),
                coverage: 0, columns: 0, rows: 0, values: [], ageMs: 0
            )
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let pointer = base.assumingMemoryBound(to: UInt8.self)
        guard width > 0, height > 0 else {
            return SegmentationPayload(
                available: false, bounds: NormalizedRect(x: 0, y: 0, width: 0, height: 0),
                coverage: 0, columns: 0, rows: 0, values: [], ageMs: 0
            )
        }
        var values: [Double] = []
        values.reserveCapacity(columns * rows)
        var minCol = columns, minRow = rows, maxCol = -1, maxRow = -1
        var sum = 0.0
        for row in 0..<rows {
            for col in 0..<columns {
                let px = min(width - 1, Int((Double(col) + 0.5) / Double(columns) * Double(width)))
                let py = min(height - 1, Int((Double(row) + 0.5) / Double(rows) * Double(height)))
                let raw = Double(pointer[py * bytesPerRow + px]) / 255.0
                values.append(raw)
                sum += raw
                if raw > 0.2 {
                    minCol = min(minCol, col); maxCol = max(maxCol, col)
                    minRow = min(minRow, row); maxRow = max(maxRow, row)
                }
            }
        }
        let bounds: NormalizedRect
        if maxCol >= minCol, maxRow >= minRow {
            bounds = NormalizedRect(
                x: Double(minCol) / Double(columns), y: Double(minRow) / Double(rows),
                width: Double(maxCol - minCol + 1) / Double(columns),
                height: Double(maxRow - minRow + 1) / Double(rows)
            )
        } else {
            bounds = NormalizedRect(x: 0, y: 0, width: 0, height: 0)
        }
        return SegmentationPayload(
            available: true, bounds: bounds, coverage: sum / Double(columns * rows),
            columns: columns, rows: rows, values: values, ageMs: 0
        )
    }

    // MARK: - 2D depth fallback

    private func makeFallbackDepth(_ snapshot: TrackingSnapshot) -> DepthPayload {
        var bounds: NormalizedRect?
        if let segmentation = snapshot.segmentation?.payload, segmentation.available, segmentation.coverage > 0.01 {
            bounds = segmentation.bounds
        } else if let face = snapshot.face {
            bounds = NormalizedRect(
                x: face.center.x - face.size.x * 0.7, y: face.center.y - face.size.y * 0.7,
                width: face.size.x * 1.4, height: face.size.y * 1.4
            )
        } else if let hand = snapshot.hands.first {
            let radius = max(0.08, hand.scale * 2.2)
            bounds = NormalizedRect(
                x: hand.palm.x - radius, y: hand.palm.y - radius, width: radius * 2, height: radius * 2
            )
        }
        guard let bounds else { return .none }
        let cols = 16
        let rows = 16
        let centerX = bounds.x + bounds.width / 2
        let centerY = bounds.y + bounds.height / 2
        let rx = max(0.05, bounds.width / 2)
        let ry = max(0.05, bounds.height / 2)
        var values: [Double] = []
        values.reserveCapacity(cols * rows)
        for row in 0..<rows {
            for col in 0..<cols {
                let x = (Double(col) + 0.5) / Double(cols)
                let y = (Double(row) + 0.5) / Double(rows)
                let dx = (x - centerX) / rx
                let dy = (y - centerY) / ry
                let distance = sqrt(dx * dx + dy * dy)
                let value = max(0.05, 1.0 - 0.42 * min(distance, 1.5))
                values.append(value)
            }
        }
        return DepthPayload(source: "estimated2D", metric: false, columns: cols, rows: rows, values: values, ageMs: 0)
    }

    private func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }
}
