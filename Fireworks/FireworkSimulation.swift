import Foundation
import simd

/// One GPU-facing particle instance. Layout must match `FWParticle` in
/// `EnvironmentLightShaderSource.metal` (4 x 16-byte slots = 64 bytes).
struct FireworkParticle {
    var position: SIMD3<Float> = .zero
    var velocity: SIMD3<Float> = .zero
    /// rgb = colour, w = intensity (sparks/marker) or opacity (smoke/glow).
    var color: SIMD4<Float> = .zero
    /// World-space radius in metres.
    var size: Float = 0
    /// 0 spark, 1 smoke, 2 ember, 3 ground marker, 4 base glow, 5 flash.
    var kind: Float = 0
    var age: Float = 0
    var life: Float = 1
}

struct FireworkLight {
    var position: SIMD3<Float>
    var color: SIMD3<Float>
    var intensity: Float
}

/// Deterministic ground-fountain firework simulation modelled on the reference
/// clip: a dense white/gold spark column, falling embers, a rising smoke plume
/// and three animated light sources (warm base, golden column, pale crown).
final class FireworkSimulation {
    enum Kind {
        static let spark: Float = 0
        static let smoke: Float = 1
        static let ember: Float = 2
        static let marker: Float = 3
        static let glow: Float = 4
        static let flash: Float = 5
    }

    private(set) var sparks: [FireworkParticle] = []
    private(set) var smoke: [FireworkParticle] = []
    private(set) var lights: [FireworkLight] = []
    private(set) var isRunning = false
    private(set) var elapsed: Float = 0
    private(set) var launchPoint = SIMD3<Float>(repeating: 0)
    /// Ground point marker (drawn whenever the show is not running).
    var markerPoint: SIMD3<Float>?

    let duration: Float = 6.5

    private var sparkAccumulator: Float = 0
    private var smokeAccumulator: Float = 0
    private var rng: UInt64 = 0x9E3779B97F4A7C15
    private var uiTime: Float = 0

    func start(at point: SIMD3<Float>) {
        launchPoint = point
        sparks.removeAll(keepingCapacity: true)
        smoke.removeAll(keepingCapacity: true)
        lights = []
        elapsed = 0
        sparkAccumulator = 0
        smokeAccumulator = 0
        seedRandom(from: point)
        isRunning = true
    }

    func stop() {
        isRunning = false
        elapsed = 0
        sparks.removeAll(keepingCapacity: true)
        smoke.removeAll(keepingCapacity: true)
        lights = []
        sparkAccumulator = 0
        smokeAccumulator = 0
    }

    /// Advance the simulation. `dt` is clamped so a dropped frame cannot make
    /// particles tunnel away.
    func update(dt rawDt: Float) {
        let dt = min(max(rawDt, 0), 0.05)
        uiTime += dt
        if isRunning {
            elapsed += dt
            if elapsed < duration {
                emit(dt: dt)
            }
            advance(dt: dt)
            updateLights()
            if elapsed > duration + 3.2, smoke.isEmpty, sparks.isEmpty {
                isRunning = false
                elapsed = 0
                lights = []
            }
        }
        rebuildTransientParticles()
    }

    // MARK: - Emission

    private func envelope() -> Float {
        let fadeIn = min(max(elapsed / 0.25, 0), 1)
        let fadeOut = min(max(1.0 - (elapsed - duration) / 1.4, 0), 1)
        return min(fadeIn, fadeOut)
    }

    private func updateLights() {
        let env = envelope()
        let base = launchPoint + SIMD3<Float>(0, 0.10, 0)
        let column = launchPoint + SIMD3<Float>(0, 0.80 + 0.025 * sin(elapsed * 17.0), 0)
        let crown = launchPoint + SIMD3<Float>(0, 1.90 + 0.04 * sin(elapsed * 11.0 + 0.8), 0)
        lights = [
            FireworkLight(
                position: base,
                color: SIMD3(1.0, 0.52, 0.22),
                intensity: env * 2.0 * (0.88 + 0.12 * sin(elapsed * 37.0))
            ),
            FireworkLight(
                position: column,
                color: SIMD3(1.0, 0.86, 0.62),
                intensity: env * 1.7 * (0.90 + 0.10 * sin(elapsed * 23.0 + 1.3))
            ),
            FireworkLight(
                position: crown,
                color: SIMD3(1.0, 0.92, 0.80),
                intensity: env * 1.4 * (0.88 + 0.12 * sin(elapsed * 29.0 + 2.1))
            )
        ]
    }

    private func rebuildTransientParticles() {
        sparks.removeAll { $0.kind >= Kind.marker }
        if isRunning {
            let env = envelope()
            if env > 0.01 {
                // Warm pool of light on the ground around the fountain base.
                sparks.append(FireworkParticle(
                    position: launchPoint + SIMD3<Float>(0, 0.04, 0),
                    velocity: .zero,
                    color: SIMD4<Float>(1.0, 0.50, 0.20, 0.45 * env),
                    size: 0.18, kind: Kind.glow, age: 0, life: 100_000
                ))
                // Soft white-gold haze along the jet (cheap bloom-like glow).
                let flicker = 0.78 + 0.22 * sin(elapsed * 19.0)
                let haze: [(height: Float, radius: Float, alpha: Float)] = [
                    (0.32, 0.16, 0.10), (0.85, 0.21, 0.085),
                    (1.40, 0.24, 0.07), (1.95, 0.24, 0.055),
                    (2.45, 0.20, 0.04)
                ]
                for (index, layer) in haze.enumerated() {
                    let sway = 0.025 * sin(elapsed * (7.0 + Float(index)) + Float(index))
                    sparks.append(FireworkParticle(
                        position: launchPoint + SIMD3<Float>(sway, layer.height, 0),
                        velocity: .zero,
                        color: SIMD4<Float>(1.0, 0.88, 0.68, layer.alpha * env * flicker),
                        size: layer.radius, kind: Kind.glow, age: 0, life: 100_000
                    ))
                }
                if elapsed < 0.30 {
                    let f = pow(max(1.0 - elapsed / 0.30, 0.0), 2.0)
                    sparks.append(FireworkParticle(
                        position: launchPoint + SIMD3<Float>(0, 0.25, 0),
                        velocity: .zero,
                        color: SIMD4<Float>(1.0, 0.86, 0.60, f),
                        size: 0.18, kind: Kind.flash, age: 0, life: 100_000
                    ))
                }
            }
        } else if let marker = markerPoint {
            let pulse = 0.85 + 0.15 * sin(uiTime * 4.5)
            sparks.append(FireworkParticle(
                position: marker + SIMD3<Float>(0, 0.02, 0),
                velocity: .zero,
                color: SIMD4<Float>(1.0, 0.78, 0.28, 1.1 * pulse),
                size: 0.025, kind: Kind.marker, age: 0, life: 100_000
            ))
        }
    }

    private func emit(dt: Float) {
        // Dense white/gold jet.
        sparkAccumulator += dt * 2400.0
        var sparkCount = Int(sparkAccumulator)
        sparkAccumulator -= Float(sparkCount)
        sparkCount = min(sparkCount, max(0, 9000 - sparks.count))
        for _ in 0..<sparkCount {
            let angle = nextRandom() * (2.0 * .pi)
            let conePick = nextRandom()
            let lateral: Float
            if conePick < 0.60 {
                lateral = rand(0.01, 0.20)
            } else if conePick < 0.85 {
                lateral = rand(0.20, 0.50)
            } else {
                lateral = rand(0.50, 1.10)
            }
            let direction = simd_normalize(SIMD3<Float>(cos(angle) * lateral, 1.0, sin(angle) * lateral))
            let speed: Float
            if lateral < 0.22 {
                speed = rand(3.2, 6.8)
            } else if lateral < 0.55 {
                speed = rand(2.5, 5.0)
            } else {
                speed = rand(1.7, 3.6)
            }
            let start = launchPoint + SIMD3<Float>(rand(-0.025, 0.025), 0.03, rand(-0.025, 0.025))
            if nextRandom() < 0.055 {
                // Slow orange ember that drifts away and falls.
                sparks.append(FireworkParticle(
                    position: start, velocity: direction * speed * 0.55,
                    color: SIMD4<Float>(1.0, rand(0.35, 0.55), rand(0.12, 0.24), 3.2),
                    size: rand(0.0016, 0.0034), kind: Kind.ember,
                    age: 0, life: rand(2.2, 4.0)
                ))
            } else {
                let pick = nextRandom()
                let color: SIMD3<Float>
                if pick < 0.45 {
                    color = SIMD3(1.0, 0.96, 0.86)      // warm white
                } else if pick < 0.80 {
                    color = SIMD3(1.0, 0.82, 0.52)      // gold
                } else {
                    color = SIMD3(1.0, 0.68, 0.34)      // orange gold
                }
                let sizePick = nextRandom()
                let size: Float
                if sizePick < 0.78 {
                    size = rand(0.0009, 0.0025)          // fine sparks (1-4 px)
                } else if sizePick < 0.95 {
                    size = rand(0.0025, 0.0042)
                } else {
                    size = rand(0.0046, 0.0068)          // occasional bright glint
                }
                sparks.append(FireworkParticle(
                    position: start, velocity: direction * speed,
                    color: SIMD4<Float>(color.x, color.y, color.z, rand(4.5, 9.0)),
                    size: size, kind: Kind.spark,
                    age: 0, life: rand(0.80, 2.10)
                ))
            }
        }
        // Smoke puffs.
        smokeAccumulator += dt * 6.0
        var puffCount = Int(smokeAccumulator)
        smokeAccumulator -= Float(puffCount)
        puffCount = min(puffCount, max(0, 200 - smoke.count))
        for _ in 0..<puffCount {
            let position = launchPoint + SIMD3<Float>(rand(-0.15, 0.15), rand(0.45, 1.50), rand(-0.15, 0.15))
            smoke.append(FireworkParticle(
                position: position,
                velocity: SIMD3<Float>(rand(-0.10, 0.10), rand(0.35, 0.85), rand(-0.10, 0.10)),
                color: SIMD4<Float>(0.74, 0.75, 0.78, rand(0.14, 0.24)),
                size: rand(0.08, 0.16), kind: Kind.smoke,
                age: 0, life: rand(2.8, 4.5)
            ))
        }
    }

    // MARK: - Physics

    private func advance(dt: Float) {
        advance(&sparks, dt: dt)
        advance(&smoke, dt: dt)
    }

    private func advance(_ list: inout [FireworkParticle], dt: Float) {
        var index = list.count - 1
        while index >= 0 {
            var p = list[index]
            p.age += dt
            if p.age >= p.life {
                list.remove(at: index)
                index -= 1
                continue
            }
            if p.kind == Kind.smoke {
                p.velocity.y += 0.22 * dt
                p.velocity *= exp(-0.85 * dt)
                p.size *= (1.0 + 0.34 * dt)
            } else if p.kind == Kind.ember {
                p.velocity.y -= 2.6 * dt
                p.velocity *= exp(-1.4 * dt)
            } else if p.kind == Kind.spark {
                p.velocity.y -= 5.4 * dt
                p.velocity *= exp(-1.15 * dt)
            }
            p.position += p.velocity * dt
            if p.kind == Kind.spark || p.kind == Kind.ember {
                let floorY = launchPoint.y + 0.012
                if p.position.y < floorY {
                    if p.velocity.y < -0.6 {
                        // Bounce once or twice with heavy damping; sparks then
                        // skitter briefly on the floor before fading out.
                        p.position.y = floorY
                        p.velocity.y = -p.velocity.y * 0.30
                        p.velocity.x *= 0.55
                        p.velocity.z *= 0.55
                    } else if p.position.y < launchPoint.y - 0.25 {
                        list.remove(at: index)
                        index -= 1
                        continue
                    }
                }
            }
            list[index] = p
            index -= 1
        }
    }

    // MARK: - Deterministic RNG

    private func seedRandom(from point: SIMD3<Float>) {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        seed ^= UInt64(bitPattern: Int64(point.x * 1000.0)) &* 0xBF58476D1CE4E5B9
        seed ^= UInt64(bitPattern: Int64(point.z * 1000.0)) &* 0x94D049BB133111EB
        rng = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    private func nextRandom() -> Float {
        rng ^= rng >> 12
        rng ^= rng << 25
        rng ^= rng >> 27
        let value = rng &* 2685821657736338717
        return Float(value >> 40) / Float(1 << 24)
    }

    private func rand(_ low: Float, _ high: Float) -> Float {
        low + (high - low) * nextRandom()
    }
}
