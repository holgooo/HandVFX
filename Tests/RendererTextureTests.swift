import XCTest
import Metal
import CoreVideo
import Darwin
@testable import HandVFX

@MainActor
final class RendererTextureTests: XCTestCase {
    /// Exercises the host particle shader with a real image asset from the
    /// built-in star package. Skipped only when the simulator exposes no Metal
    /// device (the macOS CI runner does expose one).
    func testTexturedParticleRendersWithHostShader() throws {
        guard let renderer = Renderer() else {
            throw XCTSkip("No Metal device is available in this test environment")
        }
        let packageURL = try XCTUnwrap(
            Bundle.main.url(forResource: "star-mask", withExtension: "fxpkg", subdirectory: "SampleEffects")
        )
        let reader = try ZipReader(data: try Data(contentsOf: packageURL))
        let imageEntry = try XCTUnwrap(reader.entries.first(where: { $0.name == "assets/textures/spark.png" }))
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandVFX-renderer-test-\(UUID().uuidString)")
        let textures = root.appendingPathComponent("assets/textures")
        try FileManager.default.createDirectory(at: textures, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try reader.extract(imageEntry).write(to: textures.appendingPathComponent("spark.png"))

        try renderer.loadParticleTextures(packageRoot: root, assetPaths: ["textures/spark.png"])
        renderer.spawnParticle(ParticleSpec(
            x: 0.5, y: 0.5, vx: 0, vy: 0, life: 2, size: 0.4,
            color: "#FFFFFF", endColor: "#FFFFFF", texture: "textures/spark.png"
        ))
        renderer.beginFrame(time: 0.1, dt: 0.1, aspect: 1)

        let camera = try makeBlackPixelBuffer(width: 64, height: 64)
        let output = try XCTUnwrap(renderer.renderFrame(camera: camera, width: 64, height: 64, mask: nil))
        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(output)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(output)
        var brightest: UInt8 = 0
        for y in 0..<64 {
            for x in 0..<64 {
                let offset = y * stride + x * 4
                brightest = max(brightest, max(base[offset], max(base[offset + 1], base[offset + 2])))
            }
        }
        XCTAssertGreaterThan(brightest, 8, "The textured particle should light pixels over the black camera frame")
    }

    func testNativeHollowRendererRunsHDRBloomAndComposite() throws {
        guard let renderer = Renderer() else {
            throw XCTSkip("No Metal device is available in this test environment")
        }
        try renderer.loadHollowPurpleNative()
        let machine = HollowPurpleStateMachine()
        var state = machine.update(hands: [], at: 0, aspect: 0.5)
        state.phase = .charge
        state.charge = 0.95
        state.gatherProgress = 1
        state.leftPalm = SIMD2<Float>(0.34, 0.5)
        state.rightPalm = SIMD2<Float>(0.66, 0.5)
        state.palmMid = SIMD2<Float>(0.5, 0.5)
        state.strength = 1
        state.glow = true
        state.purpleColor = HollowPurpleConfig.purple

        let width = 160, height = 320
        let camera = try makeBlackPixelBuffer(width: width, height: height)
        let output = try XCTUnwrap(
            renderer.renderHollowPurple(camera: camera, width: width, height: height, state: state)
        )
        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(output)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(output)
        var brightest: UInt8 = 0
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * stride + x * 4
                brightest = max(brightest, max(base[offset], max(base[offset + 1], base[offset + 2])))
            }
        }
        XCTAssertGreaterThan(brightest, 30, "The native charge orb should be visible over a black camera frame")
    }

    private func makeBlackPixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary, &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw NSError(domain: "RendererTextureTests", code: Int(status))
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0, CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
