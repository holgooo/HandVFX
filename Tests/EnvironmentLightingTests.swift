import XCTest
import Metal
@testable import HandVFX

final class EnvironmentLightingTests: XCTestCase {
    func testEnvironmentLightingMetalLibraryCompiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device on this runner")
        }
        let library = try device.makeLibrary(source: EnvironmentLightShaderSource.metal, options: nil)
        XCTAssertNotNil(library.makeFunction(name: "env_mesh_vertex"))
        XCTAssertNotNil(library.makeFunction(name: "env_mesh_fragment"))
        XCTAssertNotNil(library.makeFunction(name: "env_fullscreen_vertex"))
        XCTAssertNotNil(library.makeFunction(name: "env_shade_fragment"))
        XCTAssertNotNil(library.makeFunction(name: "fw_particle_vertex"))
        XCTAssertNotNil(library.makeFunction(name: "fw_particle_fragment"))
        XCTAssertNotNil(library.makeFunction(name: "fw_mirror_vertex"))
        XCTAssertNotNil(library.makeFunction(name: "fw_mirror_fragment"))
    }

    func testEnvironmentLightUniformLayoutMatchesShader() {
        // 3 float4x4 + 16 float4 fields (incl. 3 firework lights, frameParams, mirrorParams)
        XCTAssertEqual(MemoryLayout<EnvironmentLightUniforms>.stride, 448)
    }

    func testFireworkParticleLayoutMatchesShader() {
        // float3 position, float3 velocity, float4 color, 4 floats = 64 bytes
        XCTAssertEqual(MemoryLayout<FireworkParticle>.stride, 64)
    }
}
