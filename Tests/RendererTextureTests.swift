import XCTest
import Metal
import CoreVideo
import CoreImage
import UIKit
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
        state.blueOrbProgress = 1
        state.redOrbProgress = 1
        state.hasSecondHand = true
        state.orbMid = SIMD2<Float>(0.5, 0.5)
        state.leftTip = SIMD2<Float>(0.38, 0.5)
        state.rightTip = SIMD2<Float>(0.62, 0.5)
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
        writeSnapshot(output, named: "hollow-charge.png")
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

        var gather = state
        gather.phase = .gather
        gather.charge = 0
        gather.gatherProgress = 0.72
        gather.blueOrbProgress = 1
        gather.redOrbProgress = 0.72
        gather.hasSecondHand = true
        gather.orbMid = SIMD2<Float>(0.5, 0.5)
        gather.leftTip = SIMD2<Float>(0.34, 0.5)
        gather.rightTip = SIMD2<Float>(0.66, 0.5)
        let gatherOutput = try XCTUnwrap(
            renderer.renderHollowPurple(camera: camera, width: width, height: height, state: gather)
        )
        writeSnapshot(gatherOutput, named: "hollow-gather.png")

        var flight = state
        flight.phase = .flight
        flight.charge = 1
        flight.flightProgress = 0.6
        flight.flightCenter = SIMD2<Float>(0.55, 0.43)
        flight.flightRadius = 0.20
        flight.flightDirection = SIMD2<Float>(0.55, -0.75)
        flight.releaseAge = 0.38
        flight.flash = 0.08
        flight.shakePixels = 7
        let flightOutput = try XCTUnwrap(
            renderer.renderHollowPurple(camera: camera, width: width, height: height, state: flight)
        )
        writeSnapshot(flightOutput, named: "hollow-flight.png")

        var impact = state
        impact.phase = .impact
        impact.flightCenter = SIMD2<Float>(0.55, 0.43)
        impact.impactAge = 0.16
        impact.impactStrength = 1
        impact.flash = 0.30
        impact.shakePixels = 14
        let palette = [HollowPurpleConfig.hotWhite, HollowPurpleConfig.purple, HollowPurpleConfig.blueTint]
        impact.particles = (0..<220).map { index in
            let f = Float(index)
            let angle = f * 2.399963 + 0.4
            let speed = 0.25 + 0.85 * (0.5 + 0.5 * sin(f * 1.73))
            let age: Float = 0.12
            let color = palette[index % palette.count]
            return HollowParticle(
                x: 0.55 + cos(angle) * speed * age, y: 0.43 + sin(angle) * speed * age * 0.5,
                vx: cos(angle) * speed, vy: sin(angle) * speed, age: age, life: 0.7 + 0.35 * (0.5 + sin(f)), 
                size: (0.005 + 0.006 * (0.5 + 0.5 * sin(f * 2.1))) * 0.5,
                start: color, end: SIMD4<Float>(color.x, color.y, color.z, 0), gravity: 0.203, drag: 0.93
            )
        }
        let impactOutput = try XCTUnwrap(
            renderer.renderHollowPurple(camera: camera, width: width, height: height, state: impact)
        )
        writeSnapshot(impactOutput, named: "hollow-impact.png")
    }

    func testNativeHollowIdleLeavesCameraPixelsUnfiltered() throws {
        guard let renderer = Renderer() else {
            throw XCTSkip("No Metal device is available in this test environment")
        }
        try renderer.loadHollowPurpleNative()
        let width = 80, height = 160
        let camera = try makeSolidPixelBuffer(width: width, height: height, b: 48, g: 110, r: 180)
        let state = HollowPurpleStateMachine().update(hands: [], at: 0, aspect: 0.5)
        let output = try XCTUnwrap(
            renderer.renderHollowPurple(camera: camera, width: width, height: height, state: state)
        )
        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(output)).assumingMemoryBound(to: UInt8.self)
        let offset = (height / 2) * CVPixelBufferGetBytesPerRow(output) + (width / 2) * 4
        XCTAssertEqual(Int(base[offset]), 48, accuracy: 4, "Blue channel must pass through without global grading")
        XCTAssertEqual(Int(base[offset + 1]), 110, accuracy: 4, "Green channel must pass through without global grading")
        XCTAssertEqual(Int(base[offset + 2]), 180, accuracy: 4, "Red channel must pass through without global grading")
    }

    private func writeSnapshot(_ buffer: CVPixelBuffer, named name: String) {
        guard let directory = ProcessInfo.processInfo.environment["HANDVFX_SNAPSHOT_DIR"], !directory.isEmpty else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = CIContext().createCGImage(ciImage, from: ciImage.extent),
              let data = UIImage(cgImage: cgImage).pngData() else { return }
        try? data.write(to: url.appendingPathComponent(name))
    }

    private func makeBlackPixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        try makeSolidPixelBuffer(width: width, height: height, b: 0, g: 0, r: 0)
    }

    private func makeSolidPixelBuffer(width: Int, height: Int, b: UInt8, g: UInt8, r: UInt8) throws -> CVPixelBuffer {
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
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for x in 0..<width {
                    let offset = y * stride + x * 4
                    bytes[offset] = b
                    bytes[offset + 1] = g
                    bytes[offset + 2] = r
                    bytes[offset + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
