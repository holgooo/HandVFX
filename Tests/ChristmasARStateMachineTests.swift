import XCTest
import simd
@testable import HandVFX

final class ChristmasARStateMachineTests: XCTestCase {
    private let hand = SIMD3<Float>(0, 1.2, -0.8)
    private let ground = SIMD3<Float>(0, 0, -2)

    private func input(
        _ now: TimeInterval, hand: SIMD3<Float>?, open: Bool = false,
        surface: SIMD3<Float>? = nil, distance: Float? = nil
    ) -> ChristmasARInput {
        ChristmasARInput(
            now: now, handWorld: hand, handScreen: nil, handIsOpen: open,
            handConfidence: hand == nil ? 0 : 0.95, surfacePoint: surface, surfaceDistance: distance
        )
    }

    func testHoldGrowDoneResetAndCooldown() {
        let machine = ChristmasARStateMachine()
        var t = 0.0
        XCTAssertEqual(machine.update(input(t, hand: hand)), .spawnMini(hand))
        XCTAssertEqual(machine.phase, .hold)
        for _ in 0..<20 {
            t += 0.02
            _ = machine.update(input(t, hand: hand))
        }
        XCTAssertTrue(machine.canPlace)
        XCTAssertEqual(machine.phase, .hold)

        // Open hand without a detected plane: keep holding and explain why.
        t += 0.02
        XCTAssertEqual(machine.update(input(t, hand: hand, open: true)), .updateMini(hand))
        XCTAssertEqual(machine.phase, .hold)
        XCTAssertNotNil(machine.lastHint)

        // Too close/far is rejected and stays in HOLD.
        t += 0.02
        XCTAssertEqual(machine.update(input(t, hand: hand, open: true, surface: ground, distance: 0.2)), .updateMini(hand))
        XCTAssertEqual(machine.phase, .hold)
        t += 0.02
        XCTAssertEqual(machine.update(input(t, hand: hand, open: true, surface: ground, distance: 6)), .updateMini(hand))
        XCTAssertEqual(machine.phase, .hold)

        t += 0.02
        XCTAssertEqual(machine.update(input(t, hand: hand, open: true, surface: ground, distance: 1.6)), .placeTree(ground))
        XCTAssertEqual(machine.phase, .place)
        t += 0.02
        XCTAssertEqual(machine.update(input(t, hand: nil)), .beginGrow)
        XCTAssertEqual(machine.phase, .grow)

        var finished = false
        for _ in 0..<120 {
            t += 0.02
            if machine.update(input(t, hand: nil)) == .finishGrow { finished = true; break }
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(machine.phase, .done)
        XCTAssertEqual(machine.growProgress, 1, accuracy: 0.0001)

        // Reset is locked for 3 seconds after DONE.
        XCTAssertEqual(machine.requestReset(now: t + 1), .none)
        XCTAssertEqual(machine.phase, .done)
        XCTAssertEqual(machine.requestReset(now: t + 3.05), .resetTree)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertNil(machine.placedPoint)

        // Cooldown prevents immediate re-triggering.
        XCTAssertEqual(machine.update(input(t + 3.5, hand: hand)), .none)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertEqual(machine.update(input(t + 4.2, hand: hand)), .spawnMini(hand))
        XCTAssertEqual(machine.phase, .hold)
    }

    func testHandLossCancelsBeforePlacement() {
        let machine = ChristmasARStateMachine()
        var t = 0.0
        _ = machine.update(input(t, hand: hand))
        t += 0.1
        _ = machine.update(input(t, hand: hand))
        // One or two missed Vision passes keep the mini tree pinned at its last
        // stable palm position instead of blinking off and on.
        t += 0.05
        XCTAssertEqual(machine.update(input(t, hand: nil)), .updateMini(hand))
        XCTAssertEqual(machine.phase, .hold)
        t += 0.10
        XCTAssertEqual(machine.update(input(t, hand: nil)), .updateMini(hand))
        XCTAssertEqual(machine.phase, .hold)
        // Once the palm stays out longer than the 220ms hold grace, it cancels.
        t += 0.15
        XCTAssertEqual(machine.update(input(t, hand: nil)), .cancelMini)
        XCTAssertEqual(machine.phase, .idle)
        XCTAssertNil(machine.placedPoint)
    }
}
