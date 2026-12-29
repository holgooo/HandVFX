import Foundation
import Metal
import simd
@preconcurrency import ARKit

/// One frozen snapshot of the room reconstruction produced by a short ARKit
/// scan pass. Positions/normals/indices are kept for the G-buffer; each vertex
/// also carries an approximate material (roughness, F0) derived from ARKit's
/// per-face mesh classification so tables/windows reflect differently from
/// walls. Live camera colour is still the approximate albedo.
struct EnvironmentMesh {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    /// x = perceived roughness (0 mirror, 1 diffuse), y = F0 (specular reflectance).
    var materials: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    init(anchors: [ARMeshAnchor], maxTriangles: Int = 80_000) {
        var triangleBudget = maxTriangles
        for anchor in anchors where triangleBudget > 0 {
            let geometry = anchor.geometry
            let vertexCount = geometry.vertices.count
            let faceCount = geometry.faces.count
            guard vertexCount > 0, faceCount > 0, geometry.faces.bytesPerIndex == 4 else { continue }
            let base = UInt32(positions.count)
            let materialBase = materials.count
            let transform = anchor.transform
            let vertexBase = geometry.vertices.buffer.contents()
                .advanced(by: geometry.vertices.offset)
                .assumingMemoryBound(to: Float.self)
            let normalBase = geometry.normals.buffer.contents()
                .advanced(by: geometry.normals.offset)
                .assumingMemoryBound(to: Float.self)
            for index in 0..<vertexCount {
                let vo = index * geometry.vertices.stride / MemoryLayout<Float>.stride
                let no = index * geometry.normals.stride / MemoryLayout<Float>.stride
                let local = SIMD3<Float>(vertexBase[vo], vertexBase[vo + 1], vertexBase[vo + 2])
                let localNormal = SIMD3<Float>(normalBase[no], normalBase[no + 1], normalBase[no + 2])
                let world = transform * SIMD4<Float>(local.x, local.y, local.z, 1)
                let normal4 = transform * SIMD4<Float>(localNormal.x, localNormal.y, localNormal.z, 0)
                positions.append(SIMD3<Float>(world.x, world.y, world.z))
                normals.append(simd_normalize(SIMD3<Float>(normal4.x, normal4.y, normal4.z) + SIMD3(0, 0.0001, 0)))
                materials.append(Self.defaultMaterial)
            }
            let faceBase = geometry.faces.buffer.contents()
                .assumingMemoryBound(to: UInt32.self)
            let classification = geometry.classification
            let classStride = classification.bytesPerIndex
            let classCount = classification.count
            let classBase = classification.buffer.contents()
            let facesToAdd = min(faceCount, triangleBudget)
            for face in 0..<facesToAdd {
                let i = face * 3
                let la = Int(faceBase[i])
                let lb = Int(faceBase[i + 1])
                let lc = Int(faceBase[i + 2])
                guard la < vertexCount, lb < vertexCount, lc < vertexCount else { continue }
                let a = Int(base) + la
                let b = Int(base) + lb
                let c = Int(base) + lc
                indices.append(contentsOf: [UInt32(a), UInt32(b), UInt32(c)])
                if classStride > 0, face < classCount {
                    let raw = Int(classBase
                        .advanced(by: face * classStride)
                        .assumingMemoryBound(to: UInt8.self)
                        .pointee)
                    let material = Self.material(for: ARMeshClassification(rawValue: raw) ?? .none)
                    materials[materialBase + la] = material
                    materials[materialBase + lb] = material
                    materials[materialBase + lc] = material
                }
            }
            triangleBudget -= facesToAdd
        }
    }

    var triangleCount: Int { indices.count / 3 }

    private static let defaultMaterial = SIMD2<Float>(0.65, 0.04)

    /// ARKit's semantic reconstruction gives us a coarse material hint. These
    /// values are deliberately conservative: ARKit classification is noisy,
    /// and thin/transparent surfaces are not reliable, so this is a visual
    /// approximation rather than measured PBR material data.
    private static func material(for classification: ARMeshClassification) -> SIMD2<Float> {
        switch classification {
        case .table:
            return SIMD2<Float>(0.27, 0.045)
        case .cabinet:
            return SIMD2<Float>(0.34, 0.045)
        case .floor:
            return SIMD2<Float>(0.44, 0.04)
        case .seat:
            return SIMD2<Float>(0.62, 0.04)
        case .window, .screen, .tv:
            return SIMD2<Float>(0.09, 0.06)
        case .appliance:
            return SIMD2<Float>(0.22, 0.14)
        case .wall, .ceiling:
            return SIMD2<Float>(0.88, 0.035)
        case .door:
            return SIMD2<Float>(0.55, 0.04)
        case .bed:
            return SIMD2<Float>(0.85, 0.03)
        case .none:
            return defaultMaterial
        @unknown default:
            return defaultMaterial
        }
    }
}
