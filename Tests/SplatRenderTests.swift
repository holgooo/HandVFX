import XCTest
import Metal
import simd
@testable import HandVFX

final class SplatRenderTests: XCTestCase {
    func testProbeSampleCountsAndValuesAreFinite() {
        for count in SplatSample.supportedCounts {
            let gaussians = SplatSample.generate(count: count)
            XCTAssertEqual(gaussians.count, count)
            for sample in gaussians.prefix(200) {
                XCTAssertTrue(sample.positionOpacity.x.isFinite)
                XCTAssertTrue(sample.positionOpacity.y.isFinite)
                XCTAssertTrue(sample.positionOpacity.z.isFinite)
                XCTAssertGreaterThan(sample.positionOpacity.w, 0)
                XCTAssertLessThanOrEqual(sample.positionOpacity.w, 1)
                XCTAssertGreaterThan(sample.scale.x, 0)
            }
        }
    }

    func testRuntimeMetalShaderCompiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device on this runner")
        }
        let library = try device.makeLibrary(source: SplatShaderSource.metal, options: nil)
        XCTAssertNotNil(library.makeFunction(name: "splat_vertex"))
        XCTAssertNotNil(library.makeFunction(name: "splat_fragment"))
        XCTAssertNotNil(library.makeFunction(name: "splat_fullscreen_vertex"))
        XCTAssertNotNil(library.makeFunction(name: "splat_composite_fragment"))
    }

    func testOrderIndependentAccumulationRendersVisiblePixels() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device on this runner")
        }
        let core = try SplatRenderCore(device: device)
        let gaussians = SplatSample.generate(count: 8_000)
        let buffer = try XCTUnwrap(device.makeBuffer(
            bytes: gaussians, length: gaussians.count * MemoryLayout<SplatGPU>.stride,
            options: .storageModeShared
        ))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 512, height: 512, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let commandBuffer = try XCTUnwrap(core.queue.makeCommandBuffer())
        var view = matrix_identity_float4x4
        view.columns.3 = SIMD4<Float>(0, 0, -4.2, 1)
        try core.encode(
            commandBuffer: commandBuffer, gaussians: buffer, count: gaussians.count,
            time: 0, view: view, drawable: target
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertNil(commandBuffer.error, "Metal validation failed: \(String(describing: commandBuffer.error))")

        var pixels = [UInt8](repeating: 0, count: 512 * 512 * 4)
        target.getBytes(&pixels, bytesPerRow: 512 * 4, from: MTLRegionMake2D(0, 0, 512, 512), mipmapLevel: 0)
        var maxBrightness = 0
        var litPixels = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let brightness = Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])
            maxBrightness = max(maxBrightness, brightness)
            if brightness > 90 { litPixels += 1 }
        }
        XCTAssertGreaterThan(maxBrightness, 100, "Splat accumulation should produce visible color")
        XCTAssertGreaterThan(litPixels, 500, "Sphere should cover a meaningful region at 512²")
    }
}
