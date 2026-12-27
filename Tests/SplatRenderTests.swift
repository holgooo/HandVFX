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
        XCTAssertNotNil(library.makeFunction(name: "splat_overlay_composite_fragment"))
    }

    func testBurstSampleProducesDynamicGaussians() {
        for count in [20_000, 40_000] {
            let gaussians = SplatBurstSample.generate(count: count)
            XCTAssertEqual(gaussians.count, count)
            for sample in gaussians.prefix(200) {
                XCTAssertTrue(sample.positionOpacity.x.isFinite)
                XCTAssertTrue(sample.rotation.x.isFinite)
                XCTAssertGreaterThan(sample.rotation.w, 0.4)
                XCTAssertLessThan(sample.rotation.w, 2.0)
                XCTAssertGreaterThan(sample.scale.x, 0)
                XCTAssertGreaterThan(sample.scale.w, 0.5)
            }
        }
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

    func testOverlayCompositeKeepsARCameraBackgroundOutsideSplats() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device on this runner")
        }
        let core = try SplatRenderCore(device: device)
        let gaussians = SplatSample.generate(count: 8_000)
        let buffer = try XCTUnwrap(device.makeBuffer(
            bytes: gaussians, length: gaussians.count * MemoryLayout<SplatGPU>.stride,
            options: .storageModeShared
        ))
        let width = 512, height = 512
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let source = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var sourceBytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: sourceBytes.count, by: 4) {
            sourceBytes[i] = 40       // B
            sourceBytes[i + 1] = 120  // G
            sourceBytes[i + 2] = 200  // R
            sourceBytes[i + 3] = 255  // A
        }
        source.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
            withBytes: sourceBytes, bytesPerRow: width * 4
        )
        let commandBuffer = try XCTUnwrap(core.queue.makeCommandBuffer())
        var view = matrix_identity_float4x4
        view.columns.3 = SIMD4<Float>(0, 0, -4.2, 1)
        var projection = matrix_identity_float4x4
        let focal = Float(height) * 0.5 / tan(55.0 * Float.pi / 180.0 * 0.5)
        projection.columns.0.x = focal * 2 / Float(width)
        try core.encodeOverlay(
            commandBuffer: commandBuffer, gaussians: buffer, count: gaussians.count,
            time: 0, view: view, projection: projection,
            sourceColor: source, targetColor: target, renderScale: 0.75
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertNil(commandBuffer.error, "Overlay Metal pass failed: \(String(describing: commandBuffer.error))")
        var targetBytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(
            &targetBytes, bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0
        )
        var changed = 0
        for i in stride(from: 0, to: targetBytes.count, by: 4) {
            let difference = abs(Int(targetBytes[i]) - Int(sourceBytes[i]))
                + abs(Int(targetBytes[i + 1]) - Int(sourceBytes[i + 1]))
                + abs(Int(targetBytes[i + 2]) - Int(sourceBytes[i + 2]))
            if difference > 40 { changed += 1 }
        }
        XCTAssertGreaterThan(changed, 500, "Overlay should draw the splat cloud over the source")
        // Top-left corner is outside the orb: the AR camera colour must remain.
        let cornerIndex = 0
        XCTAssertLessThanOrEqual(abs(Int(targetBytes[cornerIndex]) - Int(sourceBytes[cornerIndex])), 3)
        XCTAssertLessThanOrEqual(abs(Int(targetBytes[cornerIndex + 1]) - Int(sourceBytes[cornerIndex + 1])), 3)
        XCTAssertLessThanOrEqual(abs(Int(targetBytes[cornerIndex + 2]) - Int(sourceBytes[cornerIndex + 2])), 3)
    }
}
