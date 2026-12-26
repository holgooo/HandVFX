import Foundation
import simd

enum ChristmasARPhase: String, Equatable, Sendable {
    case idle, hold, place, grow, done
}

struct ChristmasARInput: Sendable {
    var now: TimeInterval
    var handWorld: SIMD3<Float>?
    var handScreen: SIMD2<Float>?
    var handIsOpen: Bool
    var handConfidence: Float
    var surfacePoint: SIMD3<Float>?
    var surfaceDistance: Float?
}

enum ChristmasARAction: Equatable, Sendable {
    case none
    case spawnMini(SIMD3<Float>)
    case updateMini(SIMD3<Float>)
    case cancelMini
    case placeTree(SIMD3<Float>)
    case beginGrow
    case finishGrow
    case resetTree
}

/// Pure, time-based AR gameplay state machine. Rendering and raycasting live
/// outside this type so all timing rules can be unit tested without ARKit.
final class ChristmasARStateMachine {
    static let holdStableSeconds: TimeInterval = 0.30
    static let growSeconds: TimeInterval = 1.80
    static let doneResetDelay: TimeInterval = 3.0
    static let cooldownSeconds: TimeInterval = 1.0
    static let miniHeightMeters: Float = 0.13
    static let finalHeightMeters: Float = 2.20
    static let placeMinDistance: Float = 0.6
    static let placeMaxDistance: Float = 4.0
    static let minHandConfidence: Float = 0.15
    static let holdHandLostGrace: TimeInterval = 0.22

    private(set) var phase: ChristmasARPhase = .idle
    private(set) var holdElapsed: TimeInterval = 0
    private(set) var growElapsed: TimeInterval = 0
    private(set) var canPlace = false
    private(set) var placedPoint: SIMD3<Float>?
    private(set) var resetEnabledAt: TimeInterval?
    private(set) var cooldownUntil: TimeInterval = 0
    private(set) var lastHint: String?
    private(set) var lastHandPoint: SIMD3<Float>?
    private var lastUpdateAt: TimeInterval?
    private var pendingPlacePoint: SIMD3<Float>?
    private var holdHandLostSince: TimeInterval?

    var growProgress: Double {
        min(1, max(0, growElapsed / Self.growSeconds))
    }

    var isResetAvailable: Bool {
        phase == .done
    }

    func resetState() {
        phase = .idle
        holdElapsed = 0
        growElapsed = 0
        canPlace = false
        placedPoint = nil
        resetEnabledAt = nil
        cooldownUntil = 0
        lastHint = nil
        lastHandPoint = nil
        lastUpdateAt = nil
        pendingPlacePoint = nil
        holdHandLostSince = nil
    }

    @discardableResult
    func update(_ input: ChristmasARInput) -> ChristmasARAction {
        let dt = lastUpdateAt.map { max(0, min(input.now - $0, 0.1)) } ?? 0
        lastUpdateAt = input.now
        lastHint = nil

        switch phase {
        case .idle:
            guard input.now >= cooldownUntil else { return .none }
            guard let handWorld = input.handWorld, input.handConfidence >= Self.minHandConfidence else {
                return .none
            }
            phase = .hold
            holdElapsed = 0
            canPlace = false
            placedPoint = nil
            lastHandPoint = handWorld
            holdHandLostSince = nil
            return .spawnMini(handWorld)

        case .hold:
            guard let handWorld = input.handWorld, input.handConfidence >= Self.minHandConfidence else {
                if holdHandLostSince == nil { holdHandLostSince = input.now }
                if let lostAt = holdHandLostSince,
                   input.now - lostAt <= Self.holdHandLostGrace,
                   let cached = lastHandPoint {
                    // Keep the starter tree visible at its last stable palm
                    // position through short Vision/confidence flickers.
                    return .updateMini(cached)
                }
                phase = .idle
                holdElapsed = 0
                canPlace = false
                lastHandPoint = nil
                holdHandLostSince = nil
                return .cancelMini
            }
            holdHandLostSince = nil
            lastHandPoint = handWorld
            holdElapsed += dt
            if holdElapsed >= Self.holdStableSeconds { canPlace = true }
            guard canPlace, input.handIsOpen else {
                return .updateMini(handWorld)
            }
            guard let surface = input.surfacePoint else {
                lastHint = "请先缓慢移动手机扫描地面，找到可放置的水平面"
                return .updateMini(handWorld)
            }
            if let distance = input.surfaceDistance, distance < Self.placeMinDistance {
                lastHint = "太近了，请向前放远一点"
                return .updateMini(handWorld)
            }
            if let distance = input.surfaceDistance, distance > Self.placeMaxDistance {
                lastHint = "太远了，请靠近目标地面"
                return .updateMini(handWorld)
            }
            phase = .place
            placedPoint = surface
            pendingPlacePoint = surface
            canPlace = false
            return .placeTree(surface)

        case .place:
            phase = .grow
            growElapsed = 0
            pendingPlacePoint = nil
            return .beginGrow

        case .grow:
            growElapsed = min(Self.growSeconds, growElapsed + dt)
            if growElapsed >= Self.growSeconds {
                phase = .done
                resetEnabledAt = input.now + Self.doneResetDelay
                return .finishGrow
            }
            return .none

        case .done:
            return .none
        }
    }

    @discardableResult
    func requestReset(now: TimeInterval) -> ChristmasARAction {
        guard phase == .done, let readyAt = resetEnabledAt, now >= readyAt else { return .none }
        phase = .idle
        holdElapsed = 0
        growElapsed = 0
        canPlace = false
        placedPoint = nil
        pendingPlacePoint = nil
        holdHandLostSince = nil
        resetEnabledAt = nil
        cooldownUntil = now + Self.cooldownSeconds
        lastHandPoint = nil
        return .resetTree
    }
}
