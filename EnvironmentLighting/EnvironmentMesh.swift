import Foundation
import Metal
import simd
@preconcurrency import ARKit

/// One frozen snapshot of the room reconstruction produced by a short ARKit
/// scan pass. Only positions/normals/indices are kept: the first lighting
/// experiment uses live camera colour as an approximate albedo.
struct EnvironmentMesh {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []

    init(anchors: [ARMeshAnchor], maxTriangles: Int = 80_000) {
        var triangleBudget = maxTriangles
        for anchor in anchors where triangleBudget > 0 {
            let geometry = anchor.geometry
            let vertexCount = geometry.vertices.count
            let faceCount = geometry.faces.count
            guard vertexCount > 0, faceCount > 0, geometry.faces.bytesPerIndex == 4 else { continue }
            let base = UInt32(positions.count)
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
            }
            let faceBase = geometry.faces.buffer.contents()
                .advanced(by: geometry.faces.offset)
                .assumingMemoryBound(to: UInt32.self)
            let facesToAdd = min(faceCount, triangleBudget)
            for face in 0..<facesToAdd {
                let i = face * 3
                let a = Int(base) + Int(faceBase[i])
                let b = Int(base) + Int(faceBase[i + 1])
                let c = Int(base) + Int(faceBase[i + 2])
                guard a < positions.count, b < positions.count, c < positions.count else { continue }
                indices.append(contentsOf: [UInt32(a), UInt32(b), UInt32(c)])
            }
            triangleBudget -= facesToAdd
        }
    }

    var triangleCount: Int { indices.count / 3 }
}
