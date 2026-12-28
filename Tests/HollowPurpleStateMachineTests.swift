import XCTest
@testable import HandVFX

final class HollowPurpleStateMachineTests: XCTestCase {
    private let aspect: Float = 9.0 / 16.0

    private func pair(blueTip: Float, redTip: Float) -> [HandObservation] {
        [
            hand(center: max(0.08, blueTip - 0.06), tip: blueTip, side: "left", id: 0),
            hand(center: min(0.92, redTip + 0.06), tip: redTip, side: "right", id: 1),
        ]
    }

    func testFirstHandBlueSecondRedThenApproachFusesAndWholeSequenceRuns() {
        let machine = HollowPurpleStateMachine(singleHandMode: false)
        var time = 0.0
        var lastState: HollowPurpleRenderState?
        var seen: [HollowPurplePhase] = []
        func tick(_ hands: [HandObservation], delta: Double = 0.02) {
            time += delta
            lastState = machine.update(hands: hands, at: time, aspect: aspect)
            if seen.last != machine.phase { seen.append(machine.phase) }
        }
        let blueOnly = [hand(center: 0.34, tip: 0.40, side: "left", id: 0)]
        let both = pair(blueTip: 0.44, redTip: 0.56)
        let separated = pair(blueTip: 0.16, redTip: 0.84)

        for _ in 0..<15 { tick(blueOnly) }
        XCTAssertEqual(machine.phase, .gather)
        XCTAssertEqual(lastState?.hasSecondHand, false)
        XCTAssertGreaterThan(lastState?.blueOrbProgress ?? 0, 0.5)
        XCTAssertEqual(lastState?.gatherProgress ?? -1, 0, accuracy: 0.001)

        for _ in 0..<70 { tick(both) }
        XCTAssertEqual(machine.phase, .charge, "The red ball must wait for close fingers and the 0.12s hold")
        XCTAssertEqual(lastState?.gatherProgress ?? 0, 1, accuracy: 0.001)
        for _ in 0..<65 { tick(both) }
        XCTAssertEqual(machine.phase, .charge)
        XCTAssertEqual(machine.lastCharge, 1, accuracy: 0.05)

        for _ in 0..<60 {
            tick(separated)
            if machine.phase == .release { break }
        }
        XCTAssertEqual(machine.phase, .release)
        for _ in 0..<40 { tick(separated) }
        XCTAssertEqual(machine.phase, .impact)
        // Keep the hand in view: out-of-view now cancels even impact/cooldown.
        for _ in 0..<45 {
            tick(separated)
            if machine.phase == .cooldown { break }
        }
        XCTAssertEqual(machine.phase, .cooldown)
        for _ in 0..<55 {
            tick(separated)
            if machine.phase == .idle { break }
        }
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(seen, [.gather, .charge, .release, .flight, .impact, .cooldown, .idle])
    }

    func testRedAppearsButDoesNotFuseUntilIndexFingersActuallyApproach() {
        let machine = HollowPurpleStateMachine(singleHandMode: false)
        var time = 0.0
        var state: HollowPurpleRenderState?
        let blueOnly = [hand(center: 0.34, tip: 0.40, side: "left", id: 0)]
        let far = pair(blueTip: 0.30, redTip: 0.70)
        let near = pair(blueTip: 0.44, redTip: 0.56)
        for _ in 0..<15 { time += 0.02; state = machine.update(hands: blueOnly, at: time, aspect: aspect) }
        for _ in 0..<80 { time += 0.02; state = machine.update(hands: far, at: time, aspect: aspect) }
        XCTAssertEqual(machine.phase, .gather, "A timer alone must never fuse the balls")
        XCTAssertEqual(state?.hasSecondHand, true)
        XCTAssertEqual(state?.redOrbProgress ?? 0, 1, accuracy: 0.05)
        let farProgress = state?.gatherProgress ?? 0
        XCTAssertLessThan(farProgress, 0.05, "Far-apart hands keep both orbs locked on their own index fingertips")

        var fused = false
        for _ in 0..<80 {
            time += 0.02
            state = machine.update(hands: near, at: time, aspect: aspect)
            if machine.phase == .charge { fused = true; break }
        }
        XCTAssertTrue(fused)
        XCTAssertEqual(state?.gatherProgress ?? 0, 1, accuracy: 0.001)
    }

    func testHandMustLeaveAfterCooldownBeforeANewEffectCanStart() {
        let machine = HollowPurpleStateMachine(singleHandMode: false)
        var time = 0.0
        let both = pair(blueTip: 0.44, redTip: 0.56)
        let separated = pair(blueTip: 0.16, redTip: 0.84)
        func feed(_ hands: [HandObservation], _ count: Int) {
            for _ in 0..<count { time += 0.02; machine.update(hands: hands, at: time, aspect: aspect) }
        }
        while machine.phase != .charge && time < 4 { feed(both, 1) }
        feed(both, 30)
        while machine.phase != .release && time < 6 { feed(separated, 1) }
        XCTAssertEqual(machine.phase, .release)
        while machine.phase != .idle && time < 10 { feed(separated, 1) }
        XCTAssertEqual(machine.phase, .idle)
        // A lingering hand/false positive must not immediately replay the
        // effect after cooldown.
        feed(separated, 30)
        XCTAssertEqual(machine.phase, .idle)
        // Must stay absent for a sustained reset window; a one-frame dropout
        // or late false re-detection must not restart the effect.
        feed([], 30)
        feed(both, 40)
        XCTAssertNotEqual(machine.phase, .idle, "A fresh hand appearance may start a new gather")
    }

    func testCanReleaseBeforeChargeCompletes() {
        let machine = HollowPurpleStateMachine(singleHandMode: false)
        var time = 0.0
        let blueOnly = [hand(center: 0.34, tip: 0.40, side: "left", id: 0)]
        let both = pair(blueTip: 0.44, redTip: 0.56)
        let separated = pair(blueTip: 0.16, redTip: 0.84)
        for _ in 0..<15 { time += 0.02; machine.update(hands: blueOnly, at: time, aspect: aspect) }
        while machine.phase != .charge && time < 4 {
            time += 0.02
            machine.update(hands: both, at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .charge)
        for _ in 0..<15 {
            time += 0.02
            machine.update(hands: both, at: time, aspect: aspect)
        }
        XCTAssertLessThan(machine.lastCharge, 0.6)
        for _ in 0..<60 {
            time += 0.02
            machine.update(hands: separated, at: time, aspect: aspect)
            if machine.phase == .release { break }
        }
        XCTAssertEqual(machine.phase, .release)
        XCTAssertLessThan(machine.lastCharge, 0.95, "Release happened before a full CHARGE")
    }

    func testHandLossCancelsChargeAndAlsoStopsLaunchedOrImpactEffect() {
        let machine = HollowPurpleStateMachine(singleHandMode: false)
        var time = 0.0
        let both = pair(blueTip: 0.44, redTip: 0.56)
        let separated = pair(blueTip: 0.16, redTip: 0.84)
        func feed(_ hands: [HandObservation], count: Int) {
            for _ in 0..<count { time += 0.02; machine.update(hands: hands, at: time, aspect: aspect) }
        }
        while machine.phase != .charge && time < 4 { feed(both, count: 1) }
        XCTAssertEqual(machine.phase, .charge)
        feed([], count: 40)
        XCTAssertEqual(machine.phase, .idle)

        feed([hand(center: 0.34, tip: 0.40, side: "left", id: 0)], count: 10)
        XCTAssertEqual(machine.phase, .gather)
        while machine.phase != .charge && time < 6 { feed(both, count: 1) }
        for _ in 0..<60 {
            time += 0.02
            machine.update(hands: separated, at: time, aspect: aspect)
            if machine.phase == .release { break }
        }
        XCTAssertEqual(machine.phase, .release)
        // Once fired, moving the hand out of the camera must not leave the
        // projectile / impact cloud hanging on screen.
        var returnedToIdle = false
        for _ in 0..<20 {
            time += 0.02
            machine.update(hands: [], at: time, aspect: aspect)
            if machine.phase == .idle { returnedToIdle = true; break }
        }
        XCTAssertTrue(returnedToIdle)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(machine.particles.count, 0)
    }

    func testSingleHandOnlyMaintainsBlueGatherAndNeverCharges() {
        let machine = HollowPurpleStateMachine(singleHandMode: false)
        var time = 0.0
        var seen: [HollowPurplePhase] = []
        let one = [hand(center: 0.5, tip: 0.5, side: "right", id: 0)]
        for _ in 0..<200 {
            time += 0.02
            let state = machine.update(hands: one, at: time, aspect: aspect)
            if seen.last != state.phase { seen.append(state.phase) }
            XCTAssertFalse(state.hasSecondHand)
        }
        XCTAssertEqual(machine.phase, .gather)
        XCTAssertEqual(seen, [.gather])
        XCTAssertEqual(machine.lastCharge, 0)
    }

    func testGatherOrbSizesAndAlignmentConstants() {
        XCTAssertGreaterThanOrEqual(HollowPurpleConfig.gatherRadiusStartPx, 72, "Initial orbs doubled again from the previous 40px")
        XCTAssertEqual(HollowPurpleConfig.gatherRadiusFusedPx, HollowPurpleConfig.gatherRadiusReadyPx * 2)
        XCTAssertEqual(HollowPurpleConfig.gatherRadiusFusedPx, 160)
        XCTAssertLessThanOrEqual(HollowPurpleConfig.gatherConvergeStart, 0.30)
        XCTAssertGreaterThan(HollowPurpleConfig.gatherConvergeStart, HollowPurpleConfig.gatherDistance)
    }

    func testThrownOrbShrinksAlongItsFlightPath() {
        let machine = HollowPurpleStateMachine(singleHandMode: false)
        var time = 0.0
        let both = pair(blueTip: 0.44, redTip: 0.56)
        let separated = pair(blueTip: 0.16, redTip: 0.84)
        while machine.phase != .charge && time < 4 {
            time += 0.02
            machine.update(hands: both, at: time, aspect: aspect)
        }
        for _ in 0..<20 { time += 0.02; machine.update(hands: both, at: time, aspect: aspect) }
        var releaseRadius: Float = 0
        for _ in 0..<60 {
            time += 0.02
            let state = machine.update(hands: separated, at: time, aspect: aspect)
            if state.phase == .release { releaseRadius = state.flightRadius }
            if state.phase == .flight || state.phase == .impact { break }
        }
        var radii: [Float] = []
        var centers: [SIMD2<Float>] = []
        for _ in 0..<70 {
            time += 0.02
            let state = machine.update(hands: separated, at: time, aspect: aspect)
            if state.phase == .flight {
                radii.append(state.flightRadius)
                centers.append(state.flightCenter)
            }
            if state.phase == .impact { break }
        }
        XCTAssertGreaterThan(releaseRadius, 0)
        XCTAssertGreaterThan(radii.count, 4)
        XCTAssertLessThan(radii.last!, radii.first!, "The thrown orb must get smaller while receding")
        XCTAssertLessThan(radii.last!, releaseRadius * 0.5, "At the end of flight the orb should be visibly smaller")
        XCTAssertNotEqual(centers.first, centers.last)
        // A curved drop means the y midpoint is not on the straight chord.
        if centers.count > 4 {
            let a = centers.first!, b = centers.last!
            let mid = centers[centers.count / 2]
            let chordY = (a.y + b.y) * 0.5
            XCTAssertGreaterThan(abs(mid.y - chordY), 0.0005, "Flight should follow a curved ballistic path")
        }
    }

    func testSingleHandPinchChargesAndOnlyPinchedForwardPushReleases() {
        let machine = HollowPurpleStateMachine() // single-hand mode is the app default
        var time = 0.0
        var state: HollowPurpleRenderState?
        let open = singleHand(indexTip: 0.56, thumbTip: 0.38)
        let pinched = singleHand(indexTip: 0.56, thumbTip: 0.51)
        for _ in 0..<15 {
            time += 0.02
            state = machine.update(hands: open, at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .gather)
        XCTAssertEqual(state?.hasSecondHand, true, "One physical hand exposes index and thumb as two energy points")
        XCTAssertLessThan(state?.gatherProgress ?? 1, 0.08, "Open thumb/index must not converge before the pinch")
        for _ in 0..<80 {
            time += 0.02
            state = machine.update(hands: pinched, at: time, aspect: aspect)
            if machine.phase == .charge { break }
        }
        XCTAssertEqual(machine.phase, .charge, "Thumb-index pinch must drive the blue/red merge")
        for _ in 0..<15 {
            time += 0.02
            state = machine.update(hands: pinched, at: time, aspect: aspect)
        }
        XCTAssertLessThan(machine.lastCharge, 0.6)
        // Opening the fingers must NOT throw or cancel the charged effect.
        for _ in 0..<30 {
            time += 0.02
            state = machine.update(hands: open, at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .charge, "Opening the fingers alone must not release or end the effect")
        // Pinch again while pushing the hand toward the camera (palm scale grows).
        let pushed = singleHand(indexTip: 0.56, thumbTip: 0.51, size: 0.15)
        var released = false
        for _ in 0..<100 {
            time += 0.02
            state = machine.update(hands: pushed, at: time, aspect: aspect)
            if machine.phase == .release { released = true; break }
        }
        XCTAssertTrue(released, "A pinched palm-size push toward the camera must release the orb")
    }

    func testSingleHandBriefDropoutSurvivesButHandOutsideStopsCharge() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        let pinched = singleHand(indexTip: 0.56, thumbTip: 0.51)
        while machine.phase != .charge && time < 4 {
            time += 0.02
            machine.update(hands: pinched, at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .charge)
        // A very brief tracking flicker (80ms) is below the 150ms grace.
        for _ in 0..<4 { time += 0.02; machine.update(hands: [], at: time, aspect: aspect) }
        XCTAssertEqual(machine.phase, .charge, "A brief tracking flicker must not end the effect")
        // Reacquire, then take the physical hand out of the camera (>150ms).
        for _ in 0..<8 { time += 0.02; machine.update(hands: pinched, at: time, aspect: aspect) }
        XCTAssertEqual(machine.phase, .charge)
        for _ in 0..<12 { time += 0.02; machine.update(hands: [], at: time, aspect: aspect) }
        XCTAssertEqual(machine.phase, .idle, "Hand outside camera must stop the in-hand effect promptly")
        XCTAssertEqual(machine.lastCharge, 0)
        XCTAssertEqual(machine.particles.count, 0)
    }

    func testHandOutsideDuringGatherAlsoStops() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        let open = singleHand(indexTip: 0.56, thumbTip: 0.38)
        for _ in 0..<5 { time += 0.02; machine.update(hands: open, at: time, aspect: aspect) }
        XCTAssertEqual(machine.phase, .gather)
        for _ in 0..<12 { time += 0.02; machine.update(hands: [], at: time, aspect: aspect) }
        XCTAssertEqual(machine.phase, .idle)
    }

    func testSingleHandChargeContinuesWhenOnlyThumbLandmarkDrops() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        let pinched = singleHand(indexTip: 0.56, thumbTip: 0.51)
        while machine.phase != .charge && time < 4 {
            time += 0.02
            machine.update(hands: pinched, at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .charge)
        // Thumb landmark dropout while the real hand is still visible: charge continues.
        let noThumb = singleHand(indexTip: 0.56, thumbTip: 0.51, thumbValid: false)
        for _ in 0..<50 { time += 0.02; machine.update(hands: noThumb, at: time, aspect: aspect) }
        XCTAssertEqual(machine.phase, .charge)
        XCTAssertGreaterThan(machine.lastCharge, 0.65, "Charge should continue while the real hand is tracked")
    }

    func testFrontCameraReleaseAimsIntoSceneAndBackCameraDirectionIsNeverZero() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        let pinched = singleHand(indexTip: 0.56, thumbTip: 0.51)
        while machine.phase != .charge && time < 4 {
            time += 0.02
            machine.update(hands: pinched, at: time, aspect: aspect, isFrontCamera: true)
        }
        XCTAssertEqual(machine.phase, .charge)
        let pushed = singleHand(indexTip: 0.56, thumbTip: 0.51, size: 0.15)
        var state: HollowPurpleRenderState?
        var released = false
        for _ in 0..<100 {
            time += 0.02
            state = machine.update(hands: pushed, at: time, aspect: aspect, isFrontCamera: true)
            if machine.phase == .release { released = true; break }
        }
        XCTAssertTrue(released)
        let frontDirection = state?.flightDirection ?? .zero
        XCTAssertGreaterThan(sqrt(frontDirection.x * frontDirection.x + frontDirection.y * frontDirection.y), 0.9)
        XCTAssertLessThan(frontDirection.y, -0.15, "Front-camera release must point away from the lens, into the scene")

        let backMachine = HollowPurpleStateMachine()
        time = 0.0
        while backMachine.phase != .charge && time < 4 {
            time += 0.02
            backMachine.update(hands: pinched, at: time, aspect: aspect)
        }
        var backState: HollowPurpleRenderState?
        for _ in 0..<100 {
            time += 0.02
            backState = backMachine.update(hands: pushed, at: time, aspect: aspect)
            if backMachine.phase == .release { break }
        }
        XCTAssertEqual(backMachine.phase, .release)
        let backDirection = backState?.flightDirection ?? .zero
        XCTAssertGreaterThan(sqrt(backDirection.x * backDirection.x + backDirection.y * backDirection.y), 0.9, "Centered release must not produce a zero direction")
        XCTAssertLessThan(backDirection.y, -0.1)
    }

    func testSingleHandNeedsPrimaryIndexNotOnlyThumb() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        // Index tip confidence 0 makes the whole physical hand unusable for now.
        var hand = singleHand(indexTip: 0.56, thumbTip: 0.51)[0]
        var points = hand.points
        points[8] = TrackedPoint(x: 0.56, y: 0.5, z: 0, confidence: 0)
        hand = HandObservation(id: hand.id, handedness: hand.handedness, confidence: hand.confidence,
                               palm: hand.palm, scale: hand.scale, points: points, ageMs: 0)
        for _ in 0..<60 {
            time += 0.02
            machine.update(hands: [hand], at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(machine.lastPalmSpeed, 0)
    }

    /// Builds a compact 21-point hand whose palm average and index tip are known.
    private func hand(center: Float, tip: Float, side: String, id: Int) -> HandObservation {
        let y: Float = 0.48
        var points = (0..<21).map { _ in TrackedPoint(x: Double(center), y: Double(y), z: 0, confidence: 1) }
        let size: Float = 0.12
        points[0] = TrackedPoint(x: Double(center - size / 2), y: Double(y), z: 0, confidence: 1)
        points[9] = TrackedPoint(x: Double(center + size / 2), y: Double(y), z: 0, confidence: 1)
        points[8] = TrackedPoint(x: Double(tip), y: Double(y), z: 0, confidence: 1)
        return HandObservation(
            id: id, handedness: side, confidence: 1,
            palm: TrackedPoint(x: Double(center), y: Double(y), z: 0, confidence: 1),
            scale: Double(size), points: points, ageMs: 0
        )
    }

    /// One physical hand: index tip (8) = blue source, thumb tip (4) = red source.
    private func singleHand(indexTip: Float, thumbTip: Float, size: Float = 0.12, thumbValid: Bool = true) -> [HandObservation] {
        let center: Float = 0.5, y: Float = 0.48
        var points = (0..<21).map { _ in TrackedPoint(x: Double(center), y: Double(y), z: 0, confidence: 1) }
        points[0] = TrackedPoint(x: Double(center - size / 2), y: Double(y), z: 0, confidence: 1)
        points[9] = TrackedPoint(x: Double(center + size / 2), y: Double(y), z: 0, confidence: 1)
        points[8] = TrackedPoint(x: Double(indexTip), y: Double(y), z: 0, confidence: 1)
        points[4] = TrackedPoint(x: Double(thumbTip), y: Double(y + 0.015), z: 0, confidence: thumbValid ? 0.9 : 0)
        points[3] = TrackedPoint(x: Double(center), y: Double(y), z: 0, confidence: thumbValid ? 0.9 : 0)
        return [HandObservation(
            id: 0, handedness: "right", confidence: 1,
            palm: TrackedPoint(x: Double(center), y: Double(y), z: 0, confidence: 1),
            scale: Double(size), points: points, ageMs: 0
        )]
    }
}
