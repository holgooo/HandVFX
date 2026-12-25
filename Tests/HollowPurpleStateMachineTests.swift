import XCTest
@testable import HandVFX

final class HollowPurpleStateMachineTests: XCTestCase {
    private let aspect: Float = 9.0 / 16.0

    func testTwoFingerSequenceReachesEveryPhaseAndCooldown() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        var seen: [HollowPurplePhase] = []
        func tick(_ hands: [HandObservation], delta: Double = 0.02) {
            time += delta
            let state = machine.update(hands: hands, at: time, aspect: aspect)
            if seen.last != state.phase { seen.append(state.phase) }
        }
        let close = [hand(center: 0.42, tip: 0.485, side: "left", id: 0),
                     hand(center: 0.58, tip: 0.515, side: "right", id: 1)]
        for _ in 0..<40 { tick(close) } // 0.8s: confirm + 0.5s GATHER + into CHARGE
        XCTAssertTrue(seen.contains(.gather))
        XCTAssertTrue(seen.contains(.charge))
        for _ in 0..<65 { tick(close) } // full CHARGE (1.2s) and stay charged
        XCTAssertEqual(machine.phase, .charge)
        XCTAssertEqual(machine.lastCharge, 1, accuracy: 0.05)

        let separated = [hand(center: 0.30, tip: 0.22, side: "left", id: 0),
                         hand(center: 0.70, tip: 0.78, side: "right", id: 1)]
        for _ in 0..<30 {
            tick(separated)
            if machine.phase == .release { break }
        }
        XCTAssertEqual(machine.phase, .release)
        for _ in 0..<40 { tick(separated) } // RELEASE 0.15 + FLIGHT 0.55
        XCTAssertEqual(machine.phase, .impact)
        for _ in 0..<45 { tick([]) } // impact 0.8s, no hands
        XCTAssertEqual(machine.phase, .cooldown)
        for _ in 0..<55 { tick([]) }
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(Array(seen.prefix(7)), [.idle, .gather, .charge, .release, .flight, .impact, .cooldown])
    }

    func testCanReleaseBeforeChargeCompletes() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        let close = [hand(center: 0.42, tip: 0.485, side: "left", id: 0),
                     hand(center: 0.58, tip: 0.515, side: "right", id: 1)]
        while machine.phase != .charge && time < 2 {
            time += 0.02
            machine.update(hands: close, at: time, aspect: aspect)
        }
        for _ in 0..<15 {
            time += 0.02
            machine.update(hands: close, at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .charge)
        XCTAssertLessThan(machine.lastCharge, 0.5)
        let separated = [hand(center: 0.30, tip: 0.22, side: "left", id: 0),
                         hand(center: 0.70, tip: 0.78, side: "right", id: 1)]
        for _ in 0..<30 {
            time += 0.02
            machine.update(hands: separated, at: time, aspect: aspect)
            if machine.phase == .release { break }
        }
        XCTAssertEqual(machine.phase, .release)
    }

    func testLosingHandsCancelsBeforeReleaseButNotAfter() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        let close = [hand(center: 0.42, tip: 0.485, side: "left", id: 0),
                     hand(center: 0.58, tip: 0.515, side: "right", id: 1)]
        while machine.phase != .charge && time < 2 {
            time += 0.02
            machine.update(hands: close, at: time, aspect: aspect)
        }
        for _ in 0..<40 {
            time += 0.02
            machine.update(hands: [], at: time, aspect: aspect)
        }
        XCTAssertEqual(machine.phase, .idle)

        // Trigger a fresh release, then drop hands; flight and impact continue.
        for _ in 0..<40 {
            time += 0.02
            machine.update(hands: close, at: time, aspect: aspect)
        }
        let separated = [hand(center: 0.30, tip: 0.22, side: "left", id: 0),
                         hand(center: 0.70, tip: 0.78, side: "right", id: 1)]
        for _ in 0..<30 {
            time += 0.02
            machine.update(hands: separated, at: time, aspect: aspect)
            if machine.phase == .release { break }
        }
        XCTAssertEqual(machine.phase, .release)
        var reachedImpact = false
        for _ in 0..<80 {
            time += 0.02
            machine.update(hands: [], at: time, aspect: aspect)
            if machine.phase == .impact { reachedImpact = true }
        }
        XCTAssertTrue(reachedImpact)
        XCTAssertNotEqual(machine.phase, .idle)
    }

    func testSingleHandNeverTriggers() {
        let machine = HollowPurpleStateMachine()
        var time = 0.0
        let one = [hand(center: 0.5, tip: 0.5, side: "right", id: 0)]
        for _ in 0..<200 {
            time += 0.02
            machine.update(hands: one, at: time, aspect: aspect)
            XCTAssertEqual(machine.phase, .idle)
        }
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
}
