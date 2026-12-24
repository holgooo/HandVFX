import Foundation
import CoreVideo

/// Downsamples a float32 depth map (meters) to the fixed 32x24 grid exposed to
/// effect scripts. This file intentionally has no camera dependency so the
/// conversion can be tested with synthetic depth buffers.
enum DepthFrameSampler {
    static let columns = 32
    static let rows = 24

    static func payload(fromDepthBuffer buffer: CVPixelBuffer, metric: Bool) -> DepthPayload? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32 else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowStride = CVPixelBufferGetBytesPerRow(buffer) / MemoryLayout<Float32>.size
        let floats = base.assumingMemoryBound(to: Float32.self)
        var values: [Double] = []
        values.reserveCapacity(columns * rows)
        for row in 0..<rows {
            let sourceY = min(height - 1, Int((Double(row) + 0.5) / Double(rows) * Double(height)))
            for column in 0..<columns {
                let sourceX = min(width - 1, Int((Double(column) + 0.5) / Double(columns) * Double(width)))
                let value = floats[sourceY * rowStride + sourceX]
                values.append(value.isFinite && value > 0 ? Double(value) : 0)
            }
        }
        return DepthPayload(
            source: "lidar", metric: metric, columns: columns, rows: rows, values: values, ageMs: 0
        )
    }
}
