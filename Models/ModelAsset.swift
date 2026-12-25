import Foundation
import SwiftData

enum ModelSource: String, Codable, CaseIterable, Sendable {
    case scanned
    case imported

    var title: String {
        switch self {
        case .scanned: return "扫描"
        case .imported: return "导入"
        }
    }
}

/// SwiftData metadata for a local 3D model. Absolute sandbox URLs are never
/// persisted; they are derived from the stable relative directory.
@Model
final class ModelAsset {
    @Attribute(.unique) var id: UUID
    var name: String
    var sourceRaw: String
    var relativeDirectory: String
    var realHeightMeters: Double
    var triangleCount: Int
    var createdAt: Date
    var isDefault: Bool
    var originalFormat: String
    var fileSizeBytes: Int
    var needsHeightCalibration: Bool

    var source: ModelSource {
        get { ModelSource(rawValue: sourceRaw) ?? .imported }
        set { sourceRaw = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        name: String,
        source: ModelSource,
        relativeDirectory: String,
        realHeightMeters: Double = 1.0,
        triangleCount: Int,
        createdAt: Date = Date(),
        isDefault: Bool = false,
        originalFormat: String,
        fileSizeBytes: Int,
        needsHeightCalibration: Bool = false
    ) {
        self.id = id
        self.name = name
        self.sourceRaw = source.rawValue
        self.relativeDirectory = relativeDirectory
        self.realHeightMeters = realHeightMeters
        self.triangleCount = triangleCount
        self.createdAt = createdAt
        self.isDefault = isDefault
        self.originalFormat = originalFormat
        self.fileSizeBytes = fileSizeBytes
        self.needsHeightCalibration = needsHeightCalibration
    }
}

struct ModelManifest: Codable, Sendable, Equatable {
    var id: UUID
    var name: String
    var source: ModelSource
    var realHeightMeters: Double
    var triangleCount: Int
    var createdAt: Date
    var originalFormat: String
    var fileSizeBytes: Int
    var needsHeightCalibration: Bool
    var lods: [String]?
    var isDefault: Bool?
}
