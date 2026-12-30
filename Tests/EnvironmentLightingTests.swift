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
    }

    func testEnvironmentLightUniformLayoutMatchesShader() {
        // three float4x4 (viewProjection, viewMatrix, worldFromView) + eight float4 fields
        XCTAssertEqual(MemoryLayout<EnvironmentLightUniforms>.stride, 320)
    }
}
