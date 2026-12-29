import Foundation
import simd

private func hpLength(_ x: Float, _ y: Float) -> Float { sqrt(x * x + y * y) }
private func hpPow(_ base: Float, _ exponent: Float) -> Float {
    Float(pow(Double(base), Double(exponent)))
}

enum HollowPurplePhase: String, Sendable {
    case idle, gather, charge, release, flight, impact, cooldown
}

/// All tunable timing, distance and color values for the native built-in.
/// Distances are in screen widths unless the name says pixels; times are seconds.
enum HollowPurpleConfig {
    static let gatherDistance: Float = 0.20
    static let gatherExitDistance: Float = 0.24
    static let releaseDistance: Float = 0.32
    static let gatherConvergeStart: Float = 0.30
    static let gatherRadiusStartPx: Float = 80
    static let gatherRadiusReadyPx: Float = 80
    static let gatherRadiusFusedPx: Float = 160
    static let gatherConfirm: Double = 0.12
    static let gatherDuration: Double = 0.50
    static let chargeDuration: Double = 1.20
    static let releaseDuration: Double = 0.15
    static let flightDuration: Double = 0.55
    static let flightShrink: Float = 0.78
    static let flightDropW: Float = 0.11
    static let flightArcW: Float = 0.028
    static let impactDuration: Double = 0.80
    static let cooldownDuration: Double = 1.00
    static let lostCancel: Double = 0.50
    static let pushSpeed: Float = 1.20
    static let palmGrowth: Float = 0.10
    static let palmGrowthWindow: Double = 0.10
    static let singleFuseFactor: Float = 0.55
    static let singleExitFactor: Float = 0.78
    static let singleConvergeStartFactor: Float = 1.40
    static let singleReleaseFactor: Float = 1.05
    static let singlePushGrowth: Float = 0.065
    static let singlePushSustain: Double = 0.045
    static let singlePushSpeed: Float = 1.65
    static let singleLostCancel: Double = 2.0
    static let outOfViewGrace: Double = 0.08
    static let referenceWidth: Float = 1280
    static let maxParticles = 1500
    static let gatherBlue = SIMD4<Float>(70.0 / 255, 150.0 / 255, 1, 1)
    static let gatherRed = SIMD4<Float>(1, 70.0 / 255, 90.0 / 255, 1)
    static let purple = SIMD4<Float>(170.0 / 255, 90.0 / 255, 1, 1)
    static let hotWhite = SIMD4<Float>(1.0, 0.96, 1.0, 1)
    static let blueTint = SIMD4<Float>(0.36, 0.64, 1.0, 1)
}

struct HollowParticle: Sendable {
    var x: Float
    var y: Float
    /// Screen-normalized coordinates/sec. Speeds specified in widths/sec are
    /// converted using the current aspect before being stored.
    var vx: Float
    var vy: Float
    var age: Float
    var life: Float
    var size: Float // fraction of screen height, matching host particle shader
    var start: SIMD4<Float>
    var end: SIMD4<Float>
    var gravity: Float
    var drag: Float
}

struct HollowPurpleRenderState: Sendable {
    var phase: HollowPurplePhase
    var time: Float
    var dt: Float
    var aspect: Float
    var leftPalm: SIMD2<Float>
    var rightPalm: SIMD2<Float>
    var leftTip: SIMD2<Float>
    var rightTip: SIMD2<Float>
    var palmMid: SIMD2<Float>
    var tipDistance: Float
    var palmSize: Float
    var palmSpeed: Float
    var gatherProgress: Float
    var blueOrbProgress: Float
    var redOrbProgress: Float
    var hasSecondHand: Bool
    var orbMid: SIMD2<Float>
    var charge: Float
    var releaseAge: Float
    var flightProgress: Float
    var flightCenter: SIMD2<Float>
    var flightRadius: Float
    var flightDirection: SIMD2<Float>
    var impactAge: Float
    var impactStrength: Float
    var shakePixels: Float
    var flash: Float
    var strength: Float
    var glow: Bool
    var purpleColor: SIMD4<Float>
    var particles: [HollowParticle]
}

private struct HollowHand {
    var palm: SIMD2<Float>
    var tip: SIMD2<Float>
    var size: Float
    var confidence: Float
}

private struct HollowKeyedHand {
    let key: String
    let hand: HollowHand
}

private struct OneEuroFilter {
    var minCutoff: Double
    var beta: Double
    var dCutoff: Double
    var lastTime: Double?
    var lastValue: Double = 0
    var lastDerivative: Double = 0

    mutating func reset() { lastTime = nil; lastValue = 0; lastDerivative = 0 }

    mutating func filter(_ value: Double, time: Double) -> Double {
        guard let lastTime else {
            self.lastTime = time
            lastValue = value
            return value
        }
        let dt = max(1.0 / 240.0, time - lastTime)
        self.lastTime = time
        let rawDerivative = (value - lastValue) / dt
        let derivativeAlpha = Self.alpha(cutoff: dCutoff, dt: dt)
        let smoothedDerivative = derivativeAlpha * rawDerivative + (1 - derivativeAlpha) * lastDerivative
        lastDerivative = smoothedDerivative
        let cutoff = minCutoff + beta * abs(smoothedDerivative)
        let valueAlpha = Self.alpha(cutoff: cutoff, dt: dt)
        lastValue = valueAlpha * value + (1 - valueAlpha) * lastValue
        return lastValue
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * .pi * max(0.001, cutoff))
        return 1.0 / (1.0 + tau / dt)
    }
}

/// Native, time-driven implementation of 虚式·茈. The controller does not
/// depend on Metal or UIKit so its state machine can be unit-tested with
/// synthetic 21-point hands.
final class HollowPurpleStateMachine {
    /// true: one physical hand drives both orbs (index = blue, thumb = red).
    /// false: legacy two-hand mode, kept for regression tests/optional use.
    let singleHandMode: Bool
    private(set) var phase: HollowPurplePhase = .idle
    private(set) var phaseStartedAt = 0.0
    private(set) var releaseStartedAt = 0.0
    private(set) var impactStartedAt = 0.0

    private var lastUpdate: Double?
    private var closeSince: Double?
    private var lastBothHandsAt: Double = 0
    private var lastFirstSeenAt: Double = 0
    private var lastAnyHandSeenAt: Double = 0
    private var lastCenteredHandSeenAt: Double = 0
    private var firstHandKey: String?
    private var blueStartedAt: Double = 0
    private var redEnteredAt: Double?
    private var fusionHoldSince: Double?
    private var pushReleaseSince: Double?
    private var blueGrowth: Float = 0
    private var redGrowth: Float = 0
    private var convergenceProgress: Float = 0
    private var chargeStartTipDistance: Float = 0
    private var lastOrbMid = SIMD2<Float>(0.5, 0.5)
    private var gatherElapsed: Double = 0
    private var chargeElapsed: Double = 0
    private var releaseCharge: Float = 0
    private var flightOrigin = SIMD2<Float>(0.5, 0.5)
    private var flightDirection = SIMD2<Float>(0, -1)
    private var flightRangeW: Float = 0.82
    private var impactCenter = SIMD2<Float>(0.5, 0.5)
    private var resolvedAspect: Float = 9.0 / 16.0
    private var shake: Float = 0
    private var flash: Float = 0
    private var impactStrength: Float = 0
    private var leftFilter: (x: OneEuroFilter, y: OneEuroFilter, sx: OneEuroFilter, sy: OneEuroFilter, size: OneEuroFilter) = HollowPurpleStateMachine.makeFilter()
    private var rightFilter: (x: OneEuroFilter, y: OneEuroFilter, sx: OneEuroFilter, sy: OneEuroFilter, size: OneEuroFilter) = HollowPurpleStateMachine.makeFilter()
    private var leftTarget: HollowHand?
    private var rightTarget: HollowHand?
    private var previousFilteredLeft: HollowHand?
    private var previousFilteredRight: HollowHand?
    private var previousHandTime: Double?
    private var leftSpeed: Float = 0
    private var rightSpeed: Float = 0
    private var sizeHistory: [(time: Double, size: Float)] = []
    private var usesFrontCamera = false
    private var awaitingHandReset = false
    private var reopenNeedsOpenHand = false
    private var handAbsentSince: TimeInterval?
    private var postReleasePinchLostSince: TimeInterval?
    private static let handResetAbsentSeconds: TimeInterval = 0.45
    private var gatherAccumulator: Float = 0
    private var chargeAccumulator: Float = 0
    private(set) var particles: [HollowParticle] = []
    private var smoothedHands: [HollowHand] = []
    private(set) var lastTipDistance: Float = -1
    private(set) var lastPalmSize: Float = -1
    private(set) var lastPalmSpeed: Float = 0
    private(set) var lastCharge: Float = 0
    private(set) var lastPalmMid = SIMD2<Float>(0.5, 0.5)
    var strength: Float = 1
    var glow: Bool = true
    var purpleColor = HollowPurpleConfig.purple

    init(singleHandMode: Bool = true) {
        self.singleHandMode = singleHandMode
    }

    private static func makeFilter() -> (x: OneEuroFilter, y: OneEuroFilter, sx: OneEuroFilter, sy: OneEuroFilter, size: OneEuroFilter) {
        (
            OneEuroFilter(minCutoff: 1.7, beta: 0.012, dCutoff: 1.0),
            OneEuroFilter(minCutoff: 1.7, beta: 0.012, dCutoff: 1.0),
            OneEuroFilter(minCutoff: 2.0, beta: 0.018, dCutoff: 1.0),
            OneEuroFilter(minCutoff: 2.0, beta: 0.018, dCutoff: 1.0),
            OneEuroFilter(minCutoff: 1.2, beta: 0.01, dCutoff: 1.0)
        )
    }

    func reset(at time: Double = 0) {
        phase = .idle
        phaseStartedAt = time
        lastUpdate = time
        closeSince = nil
        lastBothHandsAt = time
        lastFirstSeenAt = time
        lastAnyHandSeenAt = time
        lastCenteredHandSeenAt = time
        awaitingHandReset = false
        reopenNeedsOpenHand = false
        handAbsentSince = nil
        postReleasePinchLostSince = nil
        firstHandKey = nil
        blueStartedAt = time
        redEnteredAt = nil
        fusionHoldSince = nil
        pushReleaseSince = nil
        blueGrowth = 0
        redGrowth = 0
        convergenceProgress = 0
        impactStrength = 0
        releaseCharge = 0
        flash = 0
        shake = 0
        postReleasePinchLostSince = nil
        chargeStartTipDistance = 0
        lastOrbMid = SIMD2<Float>(0.5, 0.5)
        impactCenter = SIMD2<Float>(0.5, 0.5)
        flightRangeW = 0.82
        gatherElapsed = 0
        chargeElapsed = 0
        releaseCharge = 0
        shake = 0
        flash = 0
        impactStrength = 0
        lastTipDistance = -1
        lastPalmSize = -1
        lastPalmSpeed = 0
        lastCharge = 0
        particles.removeAll(keepingCapacity: true)
        sizeHistory.removeAll(keepingCapacity: true)
        previousFilteredLeft = nil
        previousFilteredRight = nil
        previousHandTime = nil
        leftSpeed = 0
        rightSpeed = 0
        leftFilter = Self.makeFilter()
        rightFilter = Self.makeFilter()
        leftTarget = nil
        rightTarget = nil
        smoothedHands.removeAll()
    }

    /// Debug-only: jump straight to a fully charged release from IDLE/GATHER/CHARGE.
    func debugForceRelease(at now: Double) {
        guard phase == .idle || phase == .gather || phase == .charge else { return }
        lastCharge = max(lastCharge, 0.82)
        phase = .charge
        pushReleaseSince = nil
        gatherElapsed = HollowPurpleConfig.gatherDuration
        releaseCharge = lastCharge
        fire(at: now, directionSpeed: 0, mid: lastOrbMid)
    }

    /// Advances by real time (not frame count). Call once per render tick.
    @discardableResult
    func update(hands: [HandObservation], at now: Double, aspect: Float, isFrontCamera: Bool = false) -> HollowPurpleRenderState {
        let dt = lastUpdate.map { max(0, min(now - $0, 0.1)) } ?? 0
        lastUpdate = now
        resolvedAspect = max(0.2, aspect)
        usesFrontCamera = isFrontCamera
        let rawHands = makeHands(from: hands)
        if hands.isEmpty {
            if handAbsentSince == nil { handAbsentSince = now }
            if let absentSince = handAbsentSince,
               now - absentSince >= Self.handResetAbsentSeconds {
                awaitingHandReset = false
            }
        } else {
            handAbsentSince = nil
        }
        if !hands.isEmpty { lastAnyHandSeenAt = now }
        var rearmOpenEnough = true
        if reopenNeedsOpenHand, singleHandMode {
            if rawHands.count >= 2 {
                let a = rawHands[0].hand.tip
                let b = rawHands[1].hand.tip
                let tipGap = hpLength(a.x - b.x, (a.y - b.y) / resolvedAspect)
                rearmOpenEnough = tipGap > max(0.12, rawHands[0].hand.size * 1.25)
            } else {
                rearmOpenEnough = false
            }
        }
        if firstHandKey == nil, phase == .idle, !awaitingHandReset, rearmOpenEnough, let first = rawHands.first {
            // The first hand that enters owns the blue orb. It may be either the
            // physical left or right hand; internal slot "left" means first.
            firstHandKey = first.key
            blueStartedAt = now
            blueGrowth = 0
            redGrowth = 0
            redEnteredAt = nil
            fusionHoldSince = nil
            pushReleaseSince = nil
            convergenceProgress = 0
            lastFirstSeenAt = now
            lastAnyHandSeenAt = now
            phase = .gather
            phaseStartedAt = now
            gatherElapsed = 0
            chargeElapsed = 0
            lastCharge = 0
            reopenNeedsOpenHand = false
        }
        let firstRaw = firstHandKey == nil ? nil : rawHands.first(where: { $0.key == firstHandKey })
        let secondRaw = firstHandKey == nil ? nil : rawHands.first(where: { $0.key != firstHandKey })
        if firstRaw != nil { lastFirstSeenAt = now }
        if let firstRaw {
            // The primary hand only counts as "in frame" while its palm is
            // meaningfully inside the viewport. Vision can keep reporting a
            // blurry hand for many frames after the user has thrown it out;
            // treating edge-clamped palms as gone makes the effect stop at
            // the gesture's exit instead of waiting for Vision to lose it.
            let palm = firstRaw.hand.palm
            let margin: Float = 0.055
            if palm.x >= margin, palm.x <= 1 - margin,
               palm.y >= margin, palm.y <= 1 - margin {
                lastCenteredHandSeenAt = now
            }
        }
        if let firstRaw { leftTarget = filter(firstRaw.hand, filter: &leftFilter, time: now) }
        else { leftFilter = Self.makeFilter(); leftTarget = nil }
        if let secondRaw { rightTarget = filter(secondRaw.hand, filter: &rightFilter, time: now) }
        else { rightFilter = Self.makeFilter(); rightTarget = nil }

        let left = firstRaw == nil ? nil : leftTarget
        let right = secondRaw == nil ? nil : rightTarget
        let filteredBoth = left != nil && right != nil
        smoothedHands = [left, right].compactMap { $0 }

        var tipDistance: Float = -1
        var palmSize: Float = -1
        var speed: Float = 0
        var growth: Float = 0
        var mid = lastOrbMid
        if let left, let right {
            let dx = left.tip.x - right.tip.x
            let dy = (left.tip.y - right.tip.y) / resolvedAspect
            tipDistance = hpLength(dx, dy)
            palmSize = (left.size + right.size) * 0.5
            mid = (left.tip + right.tip) * 0.5
            lastOrbMid = mid
            lastTipDistance = tipDistance
            lastPalmSize = palmSize
            lastPalmSpeed = singleHandMode ? leftSpeed : (leftSpeed + rightSpeed) * 0.5
            speed = lastPalmSpeed
            sizeHistory.append((now, palmSize))
            while let first = sizeHistory.first, now - first.time > 0.35 { sizeHistory.removeFirst() }
            let candidates = sizeHistory.filter { now - $0.time >= HollowPurpleConfig.palmGrowthWindow }
            if let reference = candidates.min(by: {
                abs((now - $0.time) - 0.12) < abs((now - $1.time) - 0.12)
            }), reference.size > 0.001 {
                growth = palmSize / reference.size - 1
            }
        } else {
            lastTipDistance = -1
            lastPalmSize = -1
            lastPalmSpeed = 0
            sizeHistory.removeAll(keepingCapacity: true)
        }

        let bothValid = filteredBoth
        if bothValid { lastBothHandsAt = now }
        // If the physical hand leaves the camera during an in-hand phase, the
        // effect must stop promptly instead of hanging around for the old 2s
        // landmark-dropout grace. A launched orb finishes its flight/impact.
        // Any visible effect (including a fired projectile, IMPACT and the
        // post-impact cloud) belongs to the hand gesture. If the physical hand
        // leaves the camera, stop the whole effect after a short tracking grace
        // instead of leaving a large residual purple cloud on screen.
        let isInHandPhase: Bool = phase != .idle
        if isInHandPhase, now - lastCenteredHandSeenAt > HollowPurpleConfig.outOfViewGrace {
            // Cancellation is also a reset boundary: a brief/partial hand
            // re-detection right after pulling away must not immediately start
            // a fresh gather/charge at the centre of the screen.
            awaitingHandReset = true
            reopenNeedsOpenHand = true
            pushReleaseSince = nil
            cancelGather(at: now)
            // An out-of-view stop should clear residual plasma too, not leave
            // a fading cloud hanging in the empty camera scene.
            particles.removeAll(keepingCapacity: true)
            flash = 0
            shake = 0
        }
        let handScale = max(0.05, left?.size ?? 0.12)
        let gatherDistanceUse = singleHandMode
            ? min(0.11, max(0.045, handScale * HollowPurpleConfig.singleFuseFactor))
            : HollowPurpleConfig.gatherDistance
        let gatherExitUse = singleHandMode
            ? min(0.14, max(gatherDistanceUse + 0.02, handScale * HollowPurpleConfig.singleExitFactor))
            : HollowPurpleConfig.gatherExitDistance
        let convergeStartUse = singleHandMode
            ? min(0.34, max(gatherDistanceUse + 0.05, handScale * HollowPurpleConfig.singleConvergeStartFactor))
            : HollowPurpleConfig.gatherConvergeStart
        let releaseDistance = singleHandMode
            ? max(chargeStartTipDistance + 0.055, gatherDistanceUse * 2.1, handScale * HollowPurpleConfig.singleReleaseFactor)
            : max(HollowPurpleConfig.releaseDistance, chargeStartTipDistance + 0.12)
        let shouldRelease = tipDistance > releaseDistance ||
            speed > HollowPurpleConfig.pushSpeed || growth > HollowPurpleConfig.palmGrowth
        let lostCancelDuration = singleHandMode ? HollowPurpleConfig.singleLostCancel : HollowPurpleConfig.lostCancel

        // After a single-hand shot, keeping the thumb/index pinch is the
        // "hold the spell" signal. If the user opens the fingers or the hand
        // is no longer fully tracked for ~100ms, abort flight/impact/cooldown
        // even if Vision keeps a blurry partial hand around.
        if singleHandMode, phase == .flight || phase == .impact || phase == .cooldown {
            let pinchingStillHeld = bothValid && tipDistance <= gatherExitUse
            if pinchingStillHeld {
                postReleasePinchLostSince = nil
            } else {
                if postReleasePinchLostSince == nil { postReleasePinchLostSince = now }
                if let lostSince = postReleasePinchLostSince, now - lostSince >= 0.10 {
                    awaitingHandReset = true
                    reopenNeedsOpenHand = true
                    pushReleaseSince = nil
                    cancelGather(at: now)
                    particles.removeAll(keepingCapacity: true)
                    flash = 0
                    shake = 0
                }
            }
        } else {
            postReleasePinchLostSince = nil
        }

        switch phase {
        case .idle:
            gatherElapsed = 0
            chargeElapsed = 0
            blueGrowth = 0
            redGrowth = 0
        case .gather:
            if let left {
                blueGrowth = min(1, max(blueGrowth, Float((now - blueStartedAt) / HollowPurpleConfig.gatherDuration)))
                if let right {
                    if redEnteredAt == nil {
                        redEnteredAt = now
                        gatherElapsed = 0
                        redGrowth = 0
                        fusionHoldSince = nil
                    }
                    gatherElapsed += dt
                    redGrowth = Float(min(1, gatherElapsed / HollowPurpleConfig.gatherDuration))
                    let span = max(0.001, convergeStartUse - gatherDistanceUse)
                    convergenceProgress = max(0, min(1, (convergeStartUse - tipDistance) / span))
                    let blueBase = HollowPurpleConfig.gatherRadiusStartPx +
                        (HollowPurpleConfig.gatherRadiusReadyPx - HollowPurpleConfig.gatherRadiusStartPx) * blueGrowth
                    let redBase = HollowPurpleConfig.gatherRadiusStartPx +
                        (HollowPurpleConfig.gatherRadiusReadyPx - HollowPurpleConfig.gatherRadiusStartPx) * redGrowth
                    let blueRadiusPx = blueBase + (HollowPurpleConfig.gatherRadiusFusedPx - blueBase) * convergenceProgress
                    let redRadiusPx = redBase + (HollowPurpleConfig.gatherRadiusFusedPx - redBase) * convergenceProgress
                    // Stay locked to each index fingertip for most of the
                    // approach; only the final close range pulls the centres
                    // together (ease-in), so the red orb never feels sucked
                    // toward the screen centre while the hands are apart.
                    let centerBlend = convergenceProgress * convergenceProgress
                    let blueCenter = left.tip + (mid - left.tip) * centerBlend
                    let redCenter = right.tip + (mid - right.tip) * centerBlend
                    gatherAccumulator += Float(dt) * 40
                    while gatherAccumulator >= 1 {
                        gatherAccumulator -= 1
                        spawnGatherParticle(center: blueCenter, radius: blueRadiusPx, color: HollowPurpleConfig.gatherBlue)
                        spawnGatherParticle(center: redCenter, radius: redRadiusPx, color: HollowPurpleConfig.gatherRed)
                    }
                    if tipDistance <= gatherDistanceUse {
                        if fusionHoldSince == nil { fusionHoldSince = now }
                    } else if tipDistance > gatherExitUse {
                        fusionHoldSince = nil
                    }
                    if let fusionHoldSince, now - fusionHoldSince >= HollowPurpleConfig.gatherConfirm {
                        phase = .charge
                        phaseStartedAt = now
                        chargeElapsed = 0
                        lastCharge = 0
                        chargeStartTipDistance = tipDistance
                        convergenceProgress = 1
                        blueGrowth = 1
                        redGrowth = 1
                        self.fusionHoldSince = nil
                        pushReleaseSince = nil
                        gatherAccumulator = 0
                    }
                } else {
                    redEnteredAt = nil
                    redGrowth = 0
                    gatherElapsed = 0
                    fusionHoldSince = nil
                    convergenceProgress = 0
                    let blueRadiusPx = HollowPurpleConfig.gatherRadiusStartPx +
                        (HollowPurpleConfig.gatherRadiusReadyPx - HollowPurpleConfig.gatherRadiusStartPx) * blueGrowth
                    gatherAccumulator += Float(dt) * 40
                    while gatherAccumulator >= 1 {
                        gatherAccumulator -= 1
                        spawnGatherParticle(center: left.tip, radius: blueRadiusPx, color: HollowPurpleConfig.gatherBlue)
                    }
                }
            } else if now - lastFirstSeenAt > lostCancelDuration {
                cancelGather(at: now)
            }
        case .charge:
            if singleHandMode {
                if left != nil {
                    // Keep charging while the real hand is visible even if the
                    // thumb landmark flickers out. Only an intentional push
                    // while pinched can release; opening the fingers must not.
                    blueGrowth = 1
                    redGrowth = 1
                    chargeElapsed += dt
                    let charge = Float(min(1, chargeElapsed / HollowPurpleConfig.chargeDuration))
                    lastCharge = charge
                    chargeAccumulator += Float(dt) * 120
                    while chargeAccumulator >= 1 {
                        chargeAccumulator -= 1
                        spawnChargeParticle(center: mid, charge: charge)
                    }
                    if bothValid {
                        let pinched = tipDistance <= gatherExitUse
                        let pushing = pinched && (
                            growth > HollowPurpleConfig.singlePushGrowth ||
                            (speed > HollowPurpleConfig.singlePushSpeed && chargeElapsed > 0.12)
                        )
                        if pushing {
                            if pushReleaseSince == nil { pushReleaseSince = now }
                            if now - (pushReleaseSince ?? now) >= HollowPurpleConfig.singlePushSustain {
                                pushReleaseSince = nil
                                fire(at: now, directionSpeed: speed, mid: mid)
                            }
                        } else {
                            pushReleaseSince = nil
                        }
                    } else {
                        pushReleaseSince = nil
                    }
                } else if now - lastFirstSeenAt > lostCancelDuration {
                    pushReleaseSince = nil
                    cancelGather(at: now)
                }
            } else if bothValid {
                blueGrowth = 1
                redGrowth = 1
                chargeElapsed += dt
                let charge = Float(min(1, chargeElapsed / HollowPurpleConfig.chargeDuration))
                lastCharge = charge
                chargeAccumulator += Float(dt) * 120
                while chargeAccumulator >= 1 {
                    chargeAccumulator -= 1
                    spawnChargeParticle(center: mid, charge: charge)
                }
                if shouldRelease { fire(at: now, directionSpeed: speed, mid: mid) }
            } else if now - lastBothHandsAt > HollowPurpleConfig.lostCancel {
                cancelGather(at: now)
            }
            if !singleHandMode, phase == .charge, chargeElapsed > 20 { enterIdle(at: now) }
        case .release:
            if now - releaseStartedAt >= HollowPurpleConfig.releaseDuration {
                phase = .flight
                phaseStartedAt = now
            }
        case .flight:
            if now - releaseStartedAt - HollowPurpleConfig.releaseDuration >= HollowPurpleConfig.flightDuration {
                beginImpact(at: now, center: flightCenter(at: now))
            }
        case .impact:
            if now - impactStartedAt >= HollowPurpleConfig.impactDuration {
                phase = .cooldown
                phaseStartedAt = now
            }
        case .cooldown:
            if now - phaseStartedAt >= HollowPurpleConfig.cooldownDuration {
                // Do not chain into a new gather while the same hand is still
                // detected. Otherwise a false-positive / lingering hand keeps
                // replaying IMPACT forever and looks like a persistent effect.
                awaitingHandReset = true
                reopenNeedsOpenHand = true
                enterIdle(at: now)
            }
        }

        // Decay flash and shake only; particle positions are advanced below.
        flash = max(0, flash - Float(dt) * 3.4)
        shake = max(0, shake - Float(dt) * 80)
        updateParticles(dt: dt)
        recordFiltered(left: left, right: right, time: now)

        return snapshot(now: now, dt: dt)
    }

    private func filter(_ hand: HollowHand, filter: inout (x: OneEuroFilter, y: OneEuroFilter, sx: OneEuroFilter, sy: OneEuroFilter, size: OneEuroFilter), time: Double) -> HollowHand {
        let palmX = Float(filter.x.filter(Double(hand.palm.x), time: time))
        let palmY = Float(filter.y.filter(Double(hand.palm.y), time: time))
        let tipX = Float(filter.sx.filter(Double(hand.tip.x), time: time))
        let tipY = Float(filter.sy.filter(Double(hand.tip.y), time: time))
        let size = Float(filter.size.filter(Double(hand.size), time: time))
        return HollowHand(palm: SIMD2(resolvedClamp(palmX), resolvedClamp(palmY)), tip: SIMD2(resolvedClamp(tipX), resolvedClamp(tipY)), size: max(0.01, size), confidence: hand.confidence)
    }

    private func resolvedClamp(_ v: Float) -> Float { min(1.5, max(-0.5, v)) }

    private func recordFiltered(left: HollowHand?, right: HollowHand?, time: Double) {
        if let left, let previous = previousFilteredLeft, let previousTime = previousHandTime {
            let dt = max(1.0 / 240, time - previousTime)
            let vx = (left.palm.x - previous.palm.x) / Float(dt)
            let vy = (left.palm.y - previous.palm.y) / Float(dt) / resolvedAspect
            leftSpeed = sqrt(vx * vx + vy * vy)
        } else if left == nil { leftSpeed = 0 }
        if let right, let previous = previousFilteredRight, let previousTime = previousHandTime {
            let dt = max(1.0 / 240, time - previousTime)
            let vx = (right.palm.x - previous.palm.x) / Float(dt)
            let vy = (right.palm.y - previous.palm.y) / Float(dt) / resolvedAspect
            rightSpeed = sqrt(vx * vx + vy * vy)
        } else if right == nil { rightSpeed = 0 }
        previousFilteredLeft = left
        previousFilteredRight = right
        previousHandTime = time
    }

    private func makeHands(from hands: [HandObservation]) -> [HollowKeyedHand] {
        if singleHandMode {
            // Single-hand mode: exactly one physical hand drives everything.
            // The index fingertip drives blue; the thumb tip is exposed as a
            // virtual second "hand" so the existing gather/merge state machine
            // can keep working with two energy points on one hand.
            let candidates = hands.sorted { a, b in
                let ak = a.handedness == "unknown" ? "unknown" : a.handedness
                let bk = b.handedness == "unknown" ? "unknown" : b.handedness
                if (ak == firstHandKey) != (bk == firstHandKey) { return ak == firstHandKey }
                return a.confidence > b.confidence
            }
            for hand in candidates {
                guard hand.points.count >= 21, let primary = makeHand(hand) else { continue }
                let key = hand.handedness == "unknown" ? "unknown" : hand.handedness
                var result = [HollowKeyedHand(key: key, hand: primary)]
                let tip4 = hand.points[4]
                let tip3 = hand.points[3]
                let thumb: TrackedPoint?
                if tip4.confidence > 0.05 {
                    thumb = tip4
                } else if tip3.confidence > 0.15 {
                    thumb = tip3
                } else {
                    thumb = nil
                }
                if let thumb {
                    let thumbHand = HollowHand(
                        palm: SIMD2(Float(thumb.x), Float(thumb.y)),
                        tip: SIMD2(Float(thumb.x), Float(thumb.y)),
                        size: primary.size,
                        confidence: min(Float(hand.confidence), Float(thumb.confidence))
                    )
                    result.append(HollowKeyedHand(key: key + "_thumb", hand: thumbHand))
                }
                return result
            }
            return []
        }
        var measured: [HollowKeyedHand] = []
        var usedKeys = Set<String>()
        for hand in hands {
            guard let sample = makeHand(hand) else { continue }
            var key = hand.handedness == "unknown" ? "unknown" : hand.handedness
            if usedKeys.contains(key) { key += "_\(measured.count)" }
            usedKeys.insert(key)
            measured.append(HollowKeyedHand(key: key, hand: sample))
        }
        // Prefer the leftmost hand when two appear in the same first frame.
        return measured.sorted { $0.hand.palm.x < $1.hand.palm.x }
    }

    private func makeHand(_ hand: HandObservation) -> HollowHand? {
        guard hand.points.count >= 21 else { return nil }
        let indices = [0, 5, 9, 13, 17]
        var sum = SIMD2<Float>(0, 0)
        for index in indices {
            let p = hand.points[index]
            guard p.confidence > 0.15 else { return nil }
            sum += SIMD2(Float(p.x), Float(p.y))
        }
        let palm = sum / Float(indices.count)
        let tip = hand.points[8]
        guard tip.confidence > 0.2 else { return nil }
        let wrist = hand.points[0]
        let mcp = hand.points[9]
        let sx = Float(wrist.x - mcp.x)
        let sy = Float(wrist.y - mcp.y) / resolvedAspect
        let size = max(0.02, hpLength(sx, sy))
        return HollowHand(palm: palm, tip: SIMD2(Float(tip.x), Float(tip.y)), size: size, confidence: Float(hand.confidence))
    }

    private func enterIdle(at now: Double) {
        phase = .idle
        phaseStartedAt = now
        closeSince = nil
        gatherElapsed = 0
        chargeElapsed = 0
        gatherAccumulator = 0
        chargeAccumulator = 0
        lastCharge = 0
        firstHandKey = nil
        redEnteredAt = nil
        fusionHoldSince = nil
        pushReleaseSince = nil
        blueGrowth = 0
        redGrowth = 0
        convergenceProgress = 0
    }

    private func cancelGather(at now: Double) {
        if let left = leftTarget, let right = rightTarget {
            let mid = (left.tip + right.tip) * 0.5
            spawnBurst(origin: mid, count: 30, speedLow: 0.10, speedHigh: 0.36, lifeLow: 0.22, lifeHigh: 0.50, sizeLow: 0.003, sizeHigh: 0.008, palette: [HollowPurpleConfig.purple, HollowPurpleConfig.blueTint, HollowPurpleConfig.hotWhite], gravity: 0, drag: 0.94)
        }
        enterIdle(at: now)
    }

    private func fire(at now: Double, directionSpeed: Float, mid: SIMD2<Float>) {
        releaseStartedAt = now
        postReleasePinchLostSince = nil
        phase = .release
        phaseStartedAt = now
        releaseCharge = lastCharge
        flightOrigin = mid
        var dx = leftSpeed > 0.001 ? Float((leftTarget?.palm.x ?? mid.x) - (previousFilteredLeft?.palm.x ?? mid.x)) : 0
        var dy = leftSpeed > 0.001 ? Float((leftTarget?.palm.y ?? mid.y) - (previousFilteredLeft?.palm.y ?? mid.y)) / resolvedAspect : 0
        // Use average velocity of both palms, but fall back to a straight line
        // from the two-hand midpoint toward the screen centre.
        let prevMid: SIMD2<Float>? = if let l = previousFilteredLeft, let r = previousFilteredRight { (l.tip + r.tip) * 0.5 } else { nil }
        if !singleHandMode, let prevMid {
            dx = (mid.x - prevMid.x)
            dy = (mid.y - prevMid.y) / resolvedAspect
        }
        let magnitude = hpLength(dx, dy)
        if usesFrontCamera || singleHandMode {
            // A single-hand push toward the lens makes the palm and its centre
            // expand radially in the preview. Using that apparent velocity made
            // the orb fly sideways/back toward the viewer. A single-hand throw
            // always goes up-forward into the scene, matching the reference
            // gesture and working identically for front and back cameras.
            dx = 0.5 - mid.x
            dy = (0.16 - mid.y) / resolvedAspect
            let m = max(0.15, hpLength(dx, dy))
            flightDirection = SIMD2(dx / m, dy / m)
        } else if directionSpeed > 0.09, magnitude > 0.015 {
            flightDirection = SIMD2(dx / magnitude, dy / magnitude)
        } else {
            // Aim at a point slightly above screen centre. Aiming exactly at
            // the centre produced a zero vector when the charged hand was near
            // centre, leaving the orb stuck. The minimum length guarantees a
            // readable forward/up throw for every back-camera release.
            dx = 0.5 - mid.x
            dy = (0.30 - mid.y) / resolvedAspect
            var m = hpLength(dx, dy)
            if m < 0.06 { dx = 0; dy = -1; m = 1 }
            flightDirection = SIMD2(dx / m, dy / m)
        }
        // Clamp the visible throw range to the frame margins so the projectile
        // finishes its path inside the camera view instead of vanishing off it.
        var limit: Float = 0.82
        let maxX: Float = 0.94, minX: Float = 0.06, maxY: Float = 0.93, minY: Float = 0.07
        if flightDirection.x > 0.0001 {
            limit = min(limit, (maxX - mid.x) / flightDirection.x)
        } else if flightDirection.x < -0.0001 {
            limit = min(limit, (mid.x - minX) / -flightDirection.x)
        }
        let dyPerWidth = flightDirection.y * resolvedAspect
        if dyPerWidth > 0.0001 {
            limit = min(limit, (maxY - mid.y) / dyPerWidth)
        } else if dyPerWidth < -0.0001 {
            limit = min(limit, (mid.y - minY) / -dyPerWidth)
        }
        flightRangeW = max(0.16, min(0.82, limit))
        flash = 0.52
        shake = 20
        spawnBurst(origin: mid, count: 200, speedLow: 0.25, speedHigh: 1.3, lifeLow: 0.25, lifeHigh: 0.75, sizeLow: 0.003, sizeHigh: 0.012, palette: [HollowPurpleConfig.hotWhite, HollowPurpleConfig.purple, HollowPurpleConfig.blueTint], gravity: 0, drag: 0.93)
    }

    private func beginImpact(at now: Double, center rawCenter: SIMD2<Float>) {
        phase = .impact
        impactStartedAt = now
        phaseStartedAt = now
        impactStrength = 0.65 + 0.35 * releaseCharge
        flash = 0.92
        shake = 30
        let count = Int(300 + 300 * releaseCharge)
        // Collide with the visible camera/space boundary instead of detonating
        // off-screen. The shock front always originates inside the frame.
        let center = SIMD2<Float>(
            min(0.92, max(0.08, rawCenter.x)),
            min(0.92, max(0.08, rawCenter.y))
        )
        impactCenter = center
        spawnBurst(origin: center, count: count, speedLow: 0.47, speedHigh: 1.49, lifeLow: 0.55, lifeHigh: 1.25, sizeLow: 0.003, sizeHigh: 0.017, palette: [HollowPurpleConfig.hotWhite, HollowPurpleConfig.purple, HollowPurpleConfig.blueTint], gravity: 0.203, drag: 0.93)
    }

    private func flightCenter(at now: Double) -> SIMD2<Float> {
        let flightTime = max(0, now - releaseStartedAt - HollowPurpleConfig.releaseDuration)
        let k = Float(min(1, flightTime / HollowPurpleConfig.flightDuration))
        // Thrown along a curved, decelerating ballistic path: fast at launch,
        // then gravity pulls it down while a small lateral arc gives it a clear
        // readable trajectory instead of a straight line.
        let forward = flightRangeW * (1 - hpPow(1 - k, 1.35))
        let sideSign: Float = flightDirection.x >= 0 ? 1 : -1
        let side = sin(Float.pi * k) * HollowPurpleConfig.flightArcW * sideSign
        let perp = SIMD2<Float>(-flightDirection.y, flightDirection.x)
        let drop = k * k * HollowPurpleConfig.flightDropW
        let x = flightOrigin.x + flightDirection.x * forward + perp.x * side
        let y = flightOrigin.y + flightDirection.y * forward * resolvedAspect + perp.y * side * resolvedAspect + drop * resolvedAspect
        return SIMD2<Float>(min(0.96, max(0.04, x)), min(0.96, max(0.04, y)))
    }

    private func updateParticles(dt: Double) {
        guard dt > 0, !particles.isEmpty else { return }
        let step = Float(dt)
        for index in particles.indices {
            particles[index].age += step
            let damp = hpPow(particles[index].drag, step * 60)
            particles[index].vy += particles[index].gravity * step
            particles[index].x += particles[index].vx * step
            particles[index].y += particles[index].vy * resolvedAspect * step
            particles[index].vx *= damp
            particles[index].vy *= damp
        }
        particles.removeAll { $0.age >= $0.life }
        if particles.count > HollowPurpleConfig.maxParticles {
            particles.removeFirst(particles.count - HollowPurpleConfig.maxParticles)
        }
    }

    private func appendParticle(_ p: HollowParticle) {
        if particles.count >= HollowPurpleConfig.maxParticles { particles.removeFirst() }
        particles.append(p)
    }

    private func spawnGatherParticle(center: SIMD2<Float>, radius: Float, color: SIMD4<Float>) {
        let angle = Float.random(in: 0..<(2 * .pi))
        let r = radius / HollowPurpleConfig.referenceWidth
        let start = SIMD2(center.x + cos(angle) * r * 2.3, center.y + sin(angle) * r * 2.3 * resolvedAspect)
        let inward = SIMD2(center.x - start.x, (center.y - start.y) / resolvedAspect)
        let m = max(0.0001, hpLength(inward.x, inward.y))
        let tangent = SIMD2(-inward.y / m, inward.x / m)
        let speed: Float = 0.25 + Float.random(in: 0...0.45)
        let vx = inward.x / m * speed + tangent.x * speed * 0.65
        let vy = inward.y / m * speed + tangent.y * speed * 0.65
        appendParticle(HollowParticle(x: start.x, y: start.y, vx: vx, vy: vy, age: 0, life: 0.32 + Float.random(in: 0...0.30), size: (0.003 + Float.random(in: 0...0.006)) * resolvedAspect, start: SIMD4(color.x, color.y, color.z, 1), end: SIMD4(color.x, color.y, color.z, 0), gravity: 0, drag: 0.94))
    }

    private func spawnChargeParticle(center: SIMD2<Float>, charge: Float) {
        let angle = Float.random(in: 0..<(2 * .pi))
        let spread = 0.11 + 0.09 * charge
        let start = SIMD2(center.x + cos(angle) * spread, center.y + sin(angle) * spread * resolvedAspect)
        let inward = SIMD2(center.x - start.x, (center.y - start.y) / resolvedAspect)
        let m = max(0.0001, hpLength(inward.x, inward.y))
        let tangent = SIMD2(-inward.y / m, inward.x / m)
        let speed: Float = 0.45 + Float.random(in: 0...0.8)
        let palette = [HollowPurpleConfig.purple, HollowPurpleConfig.blueTint, HollowPurpleConfig.gatherBlue, HollowPurpleConfig.gatherRed]
        let color = palette[Int.random(in: 0..<palette.count)]
        appendParticle(HollowParticle(x: start.x, y: start.y, vx: inward.x / m * speed + tangent.x * speed * 1.25, vy: inward.y / m * speed + tangent.y * speed * 1.25, age: 0, life: 0.24 + Float.random(in: 0...0.28), size: (0.0025 + Float.random(in: 0...0.006)) * resolvedAspect, start: SIMD4(color.x, color.y, color.z, 1), end: SIMD4(color.x, color.y, color.z, 0), gravity: 0, drag: 0.95))
    }

    private func spawnBurst(origin: SIMD2<Float>, count: Int, speedLow: Float, speedHigh: Float, lifeLow: Float, lifeHigh: Float, sizeLow: Float, sizeHigh: Float, palette: [SIMD4<Float>], gravity: Float, drag: Float) {
        for _ in 0..<count {
            let angle = Float.random(in: 0..<(2 * .pi))
            let speed = speedLow + (speedHigh - speedLow) * Float.random(in: 0...1)
            let color = palette[Int.random(in: 0..<palette.count)]
            let vx = cos(angle) * speed
            // Internal particle velocities are normalized to screen width.
            let vy = sin(angle) * speed
            appendParticle(HollowParticle(x: origin.x, y: origin.y, vx: vx, vy: vy, age: 0, life: lifeLow + (lifeHigh - lifeLow) * Float.random(in: 0...1), size: (sizeLow + (sizeHigh - sizeLow) * Float.random(in: 0...1)) * resolvedAspect, start: SIMD4(color.x, color.y, color.z, 1), end: SIMD4(color.x, color.y, color.z, 0), gravity: gravity, drag: drag))
        }
    }

    private func snapshot(now: Double, dt: Double) -> HollowPurpleRenderState {
        let left = leftTarget ?? HollowHand(palm: .zero, tip: .zero, size: 0, confidence: 0)
        let right = rightTarget ?? HollowHand(palm: .zero, tip: .zero, size: 0, confidence: 0)
        let k = phase == .flight || phase == .impact || phase == .cooldown
            ? Float(min(1, max(0, now - releaseStartedAt - HollowPurpleConfig.releaseDuration) / HollowPurpleConfig.flightDuration))
            : 0
        let r0 = 16 + 74 * releaseCharge
        // Throwing away from the camera makes the orb recede: its apparent
        // radius shrinks monotonically along the flight instead of zooming out.
        let radiusPx = r0 * (1 - HollowPurpleConfig.flightShrink * k)
        let releaseActive = phase == .release || phase == .flight || phase == .impact || phase == .cooldown
        let releaseAge: Float = releaseActive ? Float(max(0, now - releaseStartedAt)) : -1
        // Negative age disables the impact/residual shader branch entirely.
        // Leaving it at 0 in idle made the shader draw the IMPACT branch at
        // age zero forever after the first shot whenever impactStrength was
        // still non-zero.
        let impactAge: Float = (phase == .impact || phase == .cooldown)
            ? Float(max(0, now - impactStartedAt)) : -1
        return HollowPurpleRenderState(
            phase: phase, time: Float(now), dt: Float(dt), aspect: resolvedAspect,
            leftPalm: left.palm, rightPalm: right.palm, leftTip: left.tip, rightTip: right.tip,
            palmMid: lastOrbMid, tipDistance: lastTipDistance, palmSize: lastPalmSize,
            palmSpeed: lastPalmSpeed,
            gatherProgress: convergenceProgress,
            blueOrbProgress: blueGrowth, redOrbProgress: redGrowth,
            hasSecondHand: rightTarget != nil, orbMid: lastOrbMid,
            charge: lastCharge, releaseAge: releaseAge, flightProgress: k,
            flightCenter: (phase == .impact || phase == .cooldown) ? impactCenter : flightCenter(at: now),
            flightRadius: radiusPx / HollowPurpleConfig.referenceWidth,
            flightDirection: flightDirection, impactAge: impactAge, impactStrength: impactStrength,
            shakePixels: shake, flash: flash,
            strength: min(2, max(0, strength)), glow: glow, purpleColor: purpleColor,
            particles: particles
        )
    }
}
