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
    static let gatherConfirm: Double = 0.12
    static let gatherDuration: Double = 0.50
    static let chargeDuration: Double = 1.20
    static let releaseDuration: Double = 0.15
    static let flightDuration: Double = 0.55
    static let impactDuration: Double = 0.80
    static let cooldownDuration: Double = 1.00
    static let lostCancel: Double = 0.50
    static let pushSpeed: Float = 1.20
    static let palmGrowth: Float = 0.10
    static let palmGrowthWindow: Double = 0.10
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
    private(set) var phase: HollowPurplePhase = .idle
    private(set) var phaseStartedAt = 0.0
    private(set) var releaseStartedAt = 0.0
    private(set) var impactStartedAt = 0.0

    private var lastUpdate: Double?
    private var closeSince: Double?
    private var lastBothHandsAt: Double = 0
    private var gatherElapsed: Double = 0
    private var chargeElapsed: Double = 0
    private var releaseCharge: Float = 0
    private var flightOrigin = SIMD2<Float>(0.5, 0.5)
    private var flightDirection = SIMD2<Float>(0, -1)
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
        gatherElapsed = HollowPurpleConfig.gatherDuration
        releaseCharge = lastCharge
        fire(at: now, directionSpeed: 0, mid: lastPalmMid)
    }

    /// Advances by real time (not frame count). Call once per render tick.
    @discardableResult
    func update(hands: [HandObservation], at now: Double, aspect: Float) -> HollowPurpleRenderState {
        let dt = lastUpdate.map { max(0, min(now - $0, 0.1)) } ?? 0
        lastUpdate = now
        resolvedAspect = max(0.2, aspect)
        let raw = makeHands(from: hands)
        let both = raw.left != nil && raw.right != nil
        if let side = raw.left { leftTarget = filter(side, filter: &leftFilter, time: now) }
        if let side = raw.right { rightTarget = filter(side, filter: &rightFilter, time: now) }

        let left = raw.left == nil ? nil : leftTarget
        let right = raw.right == nil ? nil : rightTarget
        let filteredBoth = left != nil && right != nil
        smoothedHands = [left, right].compactMap { $0 }

        var tipDistance: Float = -1
        var palmSize: Float = -1
        var speed: Float = 0
        var growth: Float = 0
        var mid = lastPalmMid
        if let left, let right {
            let dx = left.tip.x - right.tip.x
            let dy = (left.tip.y - right.tip.y) / resolvedAspect
            tipDistance = hpLength(dx, dy)
            palmSize = (left.size + right.size) * 0.5
            mid = (left.palm + right.palm) * 0.5
            lastTipDistance = tipDistance
            lastPalmSize = palmSize
            lastPalmSpeed = (leftSpeed + rightSpeed) * 0.5
            speed = lastPalmSpeed
            lastPalmMid = mid
            sizeHistory.append((now, palmSize))
            while let first = sizeHistory.first, now - first.time > 0.35 { sizeHistory.removeFirst() }
            if let reference = sizeHistory.first(where: { now - $0.time >= HollowPurpleConfig.palmGrowthWindow }),
               now - reference.time <= 0.27, reference.size > 0.001 {
                growth = palmSize / reference.size - 1
            }
        } else {
            lastTipDistance = -1
            lastPalmSize = -1
            lastPalmSpeed = 0
            if raw.left == nil { leftFilter = Self.makeFilter(); leftTarget = nil }
            if raw.right == nil { rightFilter = Self.makeFilter(); rightTarget = nil }
            sizeHistory.removeAll(keepingCapacity: true)
        }

        let bothValid = filteredBoth
        if bothValid { lastBothHandsAt = now }
        let shouldRelease = tipDistance > HollowPurpleConfig.releaseDistance ||
            speed > HollowPurpleConfig.pushSpeed || growth > HollowPurpleConfig.palmGrowth

        switch phase {
        case .idle:
            gatherElapsed = 0
            chargeElapsed = 0
            if bothValid, tipDistance < HollowPurpleConfig.gatherDistance {
                if let closeSince, now - closeSince >= HollowPurpleConfig.gatherConfirm {
                    phase = .gather
                    phaseStartedAt = now
                    gatherElapsed = 0
                    self.closeSince = nil
                } else if closeSince == nil {
                    closeSince = now
                }
            } else {
                closeSince = nil
            }
        case .gather:
            if bothValid {
                if tipDistance > HollowPurpleConfig.gatherExitDistance {
                    enterIdle(at: now)
                    break
                }
                gatherElapsed += dt
                let progress = Float(min(1, gatherElapsed / HollowPurpleConfig.gatherDuration))
                gatherAccumulator += Float(dt) * 40
                while gatherAccumulator >= 1 {
                    gatherAccumulator -= 1
                    spawnGatherParticle(center: left!.palm, radius: 18 + 37 * progress, color: HollowPurpleConfig.gatherBlue)
                    spawnGatherParticle(center: right!.palm, radius: 18 + 37 * progress, color: HollowPurpleConfig.gatherRed)
                }
                if gatherElapsed >= HollowPurpleConfig.gatherDuration {
                    phase = .charge
                    phaseStartedAt = now
                    chargeElapsed = 0
                    gatherAccumulator = 0
                }
            } else if now - lastBothHandsAt > HollowPurpleConfig.lostCancel {
                cancelGather(at: now)
            }
        case .charge:
            if bothValid {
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
            if phase == .charge, chargeElapsed > 20 { enterIdle(at: now) }
        case .release:
            if now - releaseStartedAt >= HollowPurpleConfig.releaseDuration {
                phase = .flight
                phaseStartedAt = now
            }
        case .flight:
            if now - releaseStartedAt - HollowPurpleConfig.releaseDuration >= HollowPurpleConfig.flightDuration {
                beginImpact(at: now)
            }
        case .impact:
            if now - impactStartedAt >= HollowPurpleConfig.impactDuration {
                phase = .cooldown
                phaseStartedAt = now
            }
        case .cooldown:
            if now - phaseStartedAt >= HollowPurpleConfig.cooldownDuration {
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

    private func makeHands(from hands: [HandObservation]) -> (left: HollowHand?, right: HollowHand?) {
        var measured: [(String, HollowHand)] = []
        for hand in hands {
            guard let sample = makeHand(hand) else { continue }
            measured.append((hand.handedness, sample))
        }
        guard !measured.isEmpty else { return (nil, nil) }
        var left: HollowHand?
        var right: HollowHand?
        if measured.count >= 2 {
            if let l = measured.first(where: { $0.0 == "left" }), let r = measured.first(where: { $0.0 == "right" }) {
                left = l.1; right = r.1
            } else {
                let sorted = measured.sorted { $0.1.palm.x < $1.1.palm.x }
                left = sorted[0].1; right = sorted[1].1
            }
        } else {
            // One hand cannot enter GATHER. It remains available for diagnostics
            // only through the tracker log, not as a false two-hand pose.
            if measured[0].1.palm.x < 0.5 { left = measured[0].1 } else { right = measured[0].1 }
        }
        return (left, right)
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
    }

    private func cancelGather(at now: Double) {
        if let left = leftTarget, let right = rightTarget {
            let mid = (left.palm + right.palm) * 0.5
            spawnBurst(origin: mid, count: 30, speedLow: 0.10, speedHigh: 0.36, lifeLow: 0.22, lifeHigh: 0.50, sizeLow: 0.003, sizeHigh: 0.008, palette: [HollowPurpleConfig.purple, HollowPurpleConfig.blueTint, HollowPurpleConfig.hotWhite], gravity: 0, drag: 0.94)
        }
        enterIdle(at: now)
    }

    private func fire(at now: Double, directionSpeed: Float, mid: SIMD2<Float>) {
        releaseStartedAt = now
        phase = .release
        phaseStartedAt = now
        releaseCharge = lastCharge
        flightOrigin = mid
        var dx = leftSpeed > 0.001 ? Float((leftTarget?.palm.x ?? mid.x) - (previousFilteredLeft?.palm.x ?? mid.x)) : 0
        var dy = leftSpeed > 0.001 ? Float((leftTarget?.palm.y ?? mid.y) - (previousFilteredLeft?.palm.y ?? mid.y)) / resolvedAspect : 0
        // Use average velocity of both palms, but fall back to a straight line
        // from the two-hand midpoint toward the screen centre.
        let prevMid: SIMD2<Float>? = if let l = previousFilteredLeft, let r = previousFilteredRight { (l.palm + r.palm) * 0.5 } else { nil }
        if let prevMid {
            dx = (mid.x - prevMid.x)
            dy = (mid.y - prevMid.y) / resolvedAspect
        }
        let magnitude = hpLength(dx, dy)
        if directionSpeed > 0.15, magnitude > 0.0001 {
            flightDirection = SIMD2(dx / magnitude, dy / magnitude)
        } else {
            dx = 0.5 - mid.x
            dy = (0.5 - mid.y) / resolvedAspect
            let m = max(0.0001, hpLength(dx, dy))
            flightDirection = SIMD2(dx / m, dy / m)
        }
        flash = 0.6
        shake = 20
        spawnBurst(origin: mid, count: 200, speedLow: 0.25, speedHigh: 1.3, lifeLow: 0.25, lifeHigh: 0.75, sizeLow: 0.003, sizeHigh: 0.012, palette: [HollowPurpleConfig.hotWhite, HollowPurpleConfig.purple, HollowPurpleConfig.blueTint], gravity: 0, drag: 0.93)
    }

    private func beginImpact(at now: Double) {
        phase = .impact
        impactStartedAt = now
        phaseStartedAt = now
        impactStrength = 0.65 + 0.35 * releaseCharge
        flash = 1
        shake = 30
        let count = Int(300 + 300 * releaseCharge)
        let center = flightCenter(at: now)
        spawnBurst(origin: center, count: count, speedLow: 0.47, speedHigh: 1.49, lifeLow: 0.55, lifeHigh: 1.25, sizeLow: 0.003, sizeHigh: 0.017, palette: [HollowPurpleConfig.hotWhite, HollowPurpleConfig.purple, HollowPurpleConfig.blueTint], gravity: 0.203, drag: 0.93)
    }

    private func flightCenter(at now: Double) -> SIMD2<Float> {
        let flightTime = max(0, now - releaseStartedAt - HollowPurpleConfig.releaseDuration)
        let k = Float(min(1, flightTime / HollowPurpleConfig.flightDuration))
        let travel = 0.82 * k * k
        return SIMD2(
            flightOrigin.x + flightDirection.x * travel,
            flightOrigin.y + flightDirection.y * travel * resolvedAspect
        )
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
        let both = leftTarget != nil && rightTarget != nil
        let left = both ? leftTarget! : HollowHand(palm: .zero, tip: .zero, size: 0, confidence: 0)
        let right = both ? rightTarget! : HollowHand(palm: .zero, tip: .zero, size: 0, confidence: 0)
        let k = phase == .flight || phase == .impact || phase == .cooldown
            ? Float(min(1, max(0, now - releaseStartedAt - HollowPurpleConfig.releaseDuration) / HollowPurpleConfig.flightDuration))
            : 0
        let r0 = 16 + 74 * releaseCharge
        let radiusPx = r0 * (1 + k * k * 26)
        let releaseAge = Float(max(0, now - releaseStartedAt))
        let impactAge = phase == .impact || phase == .cooldown ? Float(max(0, now - impactStartedAt)) : 0
        return HollowPurpleRenderState(
            phase: phase, time: Float(now), dt: Float(dt), aspect: resolvedAspect,
            leftPalm: left.palm, rightPalm: right.palm, leftTip: left.tip, rightTip: right.tip,
            palmMid: lastPalmMid, tipDistance: lastTipDistance, palmSize: lastPalmSize,
            palmSpeed: lastPalmSpeed,
            gatherProgress: Float(min(1, gatherElapsed / HollowPurpleConfig.gatherDuration)),
            charge: lastCharge, releaseAge: releaseAge, flightProgress: k,
            flightCenter: flightCenter(at: now), flightRadius: radiusPx / HollowPurpleConfig.referenceWidth,
            flightDirection: flightDirection, impactAge: impactAge, impactStrength: impactStrength,
            shakePixels: shake, flash: flash,
            strength: min(2, max(0, strength)), glow: glow, purpleColor: purpleColor,
            particles: particles
        )
    }
}
