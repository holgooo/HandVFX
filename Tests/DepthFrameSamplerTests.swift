import XCTest
import CoreVideo
@testable import HandVFX

final class DepthFrameSamplerTests: XCTestCase {
    func testDownsamplesFloat32DepthInMeters() throws {
        let width = 64
        let height = 48
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_DepthFloat32,
            nil, &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let map = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(map, [])
        defer { CVPixelBufferUnlockBaseAddress(map, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(map)).assumingMemoryBound(to: Float32.self)
        let stride = CVPixelBufferGetBytesPerRow(map) / MemoryLayout<Float32>.size
        for y in 0..<height {
            for x in 0..<width {
                base[y * stride + x] = 1.0 + Float(x) / Float(width) * 2.0
            }
        }

        let payload = try XCTUnwrap(DepthFrameSampler.payload(fromDepthBuffer: map, metric: true))
        XCTAssertEqual(payload.source, "lidar")
        XCTAssertTrue(payload.metric)
        XCTAssertEqual(payload.columns, 32)
        XCTAssertEqual(payload.rows, 24)
        XCTAssertEqual(payload.values.count, 32 * 24)
        XCTAssertGreaterThanOrEqual(payload.values.min() ?? 0, 1.0)
        XCTAssertLessThanOrEqual(payload.values.max() ?? 0, 3.0)
        XCTAssertEqual(payload.values[0], 1.0, accuracy: 0.2)

        let relative = try XCTUnwrap(DepthFrameSampler.payload(fromDepthBuffer: map, metric: false))
        XCTAssertFalse(relative.metric)
    }
}
