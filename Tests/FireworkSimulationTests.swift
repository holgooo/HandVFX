import XCTest
import simd
@testable import HandVFX

final class FireworkSimulationTests: XCTestCase {
    func testFountainEmitsSparksSmokeAndLights() {
        let simulation = FireworkSimulation()
        simulation.start(at: SIMD3<Float>(0, 0, 0))
        for _ in 0..<30 {
            simulation.update(dt: 1.0 / 30.0)
        }
        XCTAssertTrue(simulation.isRunning)
        XCTAssertGreaterThan(simulation.sparks.count, 50)
        XCTAssertGreaterThan(simulation.smoke.count, 0)
        XCTAssertEqual(simulation.lights.count, 3)
        XCTAssertGreaterThan(simulation.lights[0].intensity, 0.1)
        XCTAssertTrue(simulation.sparks.contains { $0.kind == FireworkSimulation.Kind.spark && $0.position.y > 0.8 })
    }

    func testFountainEndsCleanly() {
        let simulation = FireworkSimulation()
        simulation.start(at: SIMD3<Float>(0, 0, 0))
        for _ in 0..<400 {
            simulation.update(dt: 1.0 / 30.0)
        }
        XCTAssertFalse(simulation.isRunning)
        XCTAssertTrue(simulation.sparks.isEmpty)
        XCTAssertTrue(simulation.smoke.isEmpty)
        XCTAssertTrue(simulation.lights.isEmpty)
    }

    func testMarkerIsShownWhenIdle() {
        let simulation = FireworkSimulation()
        simulation.markerPoint = SIMD3<Float>(1, 0, 2)
        simulation.update(dt: 1.0 / 60.0)
        let markers = simulation.sparks.filter { $0.kind == FireworkSimulation.Kind.marker }
        XCTAssertEqual(markers.count, 1)
        XCTAssertGreaterThan(markers[0].position.y, 0)
    }

    func testStopClearsEverything() {
        let simulation = FireworkSimulation()
        simulation.start(at: SIMD3<Float>(0, 0, 0))
        simulation.update(dt: 0.5)
        simulation.stop()
        XCTAssertFalse(simulation.isRunning)
        XCTAssertTrue(simulation.sparks.isEmpty)
        XCTAssertTrue(simulation.smoke.isEmpty)
        XCTAssertTrue(simulation.lights.isEmpty)
    }
}
