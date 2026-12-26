import Foundation
import simd

/// One GPU splat. float4-only layout is shared with the Metal shader.
/// This prototype uses isotropic Gaussians: scale.x is the sigma radius in meters.
struct SplatGPU {
    var positionOpacity: SIMD4<Float>
    var color: SIMD4<Float>
    var scale: SIMD4<Float>
    var rotation: SIMD4<Float>
}

/// Procedural, dependency-free benchmark cloud for the mobile splatting probe.
/// It is intentionally an isotropic Gaussian orb, not a trained anisotropic
/// 3DGS/ Mobile-GS asset.
enum SplatSample {
    static let supportedCounts = [5_000, 20_000, 50_000, 100_000]

    static func generate(count: Int) -> [SplatGPU] {
        let n = max(1, count)
        var result: [SplatGPU] = []
        result.reserveCapacity(n)
        let goldenAngle = Float.pi * (3.0 - sqrt(5.0))
        let cold = SIMD3<Float>(0.12, 0.42, 1.0)
        let magenta = SIMD3<Float>(0.88, 0.20, 0.92)
        let gold = SIMD3<Float>(1.0, 0.72, 0.28)

        for i in 0..<n {
            let f = Float(i)
            let z = 1.0 - 2.0 * ((f + 0.5) / Float(n))
            let radial = sqrt(max(0, 1.0 - z * z))
            let theta = goldenAngle * f
            let jitterRadius = 0.90 + 0.07 * sin(f * 0.37) + 0.025 * (random(i, 1) - 0.5)
            let shellPoint = SIMD3<Float>(radial * cos(theta), z, radial * sin(theta)) * jitterRadius
            // A sparse inner core adds layered overlap/translucency to the probe.
            let isCore = (i % 13 == 0)
            let position: SIMD3<Float>
            if isCore {
                let coreJitter = 0.20 + 0.36 * random(i, 2)
                position = shellPoint * coreJitter
            } else {
                position = shellPoint
            }

            let t = min(1, max(0, 0.5 + 0.5 * z))
            var base: SIMD3<Float>
            if t < 0.55 {
                base = mix(cold, magenta, t: t / 0.55)
            } else {
                base = mix(magenta, gold, t: (t - 0.55) / 0.45)
            }
            base *= 0.80 + 0.20 * random(i, 3)
            if isCore {
                base = mix(base, SIMD3<Float>(1.0, 0.93, 0.82), t: 0.34)
            }
            let sigma = 0.008 + 0.016 * sqrt(random(i, 4))
            let opacity = 0.27 + 0.30 * random(i, 5)
            result.append(SplatGPU(
                positionOpacity: SIMD4<Float>(position.x, position.y, position.z, opacity),
                color: SIMD4<Float>(base.x, base.y, base.z, 1),
                scale: SIMD4<Float>(sigma, sigma, sigma, 0),
                rotation: SIMD4<Float>(0, 0, 0, 1)
            ))
        }
        return result
    }

    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, t: Float) -> SIMD3<Float> {
        a + (b - a) * min(1, max(0, t))
    }

    /// SplitMix64-derived deterministic noise in [0, 1).
    private static func random(_ index: Int, _ salt: UInt64) -> Float {
        var z = UInt64(truncatingIfNeeded: index) &+ salt &* 0x9E3779B97F4A7C15 &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24)
    }
}
