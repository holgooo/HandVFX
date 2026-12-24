import Foundation
import SwiftData

@Model
final class InstalledEffect {
    @Attribute(.unique) var id: String
    var name: String
    var author: String
    var version: String
    var isBuiltIn: Bool
    var enabled: Bool
    var manifestData: Data
    var paramValuesData: Data?
    var draftSource: String?
    var installedAt: Date
    var updatedAt: Date

    init(manifest: EffectManifest, isBuiltIn: Bool) throws {
        self.id = manifest.id
        self.name = manifest.name
        self.author = manifest.author
        self.version = manifest.version
        self.isBuiltIn = isBuiltIn
        self.enabled = true
        self.manifestData = try ManifestCodec.encode(manifest)
        self.paramValuesData = nil
        self.draftSource = nil
        self.installedAt = Date()
        self.updatedAt = Date()
    }

    var manifest: EffectManifest? {
        try? ManifestCodec.decode(manifestData)
    }

    var savedParamValues: [String: ParamValue] {
        guard let data = paramValuesData else { return [:] }
        return (try? JSONDecoder().decode([String: ParamValue].self, from: data)) ?? [:]
    }

    func setSavedParamValues(_ values: [String: ParamValue]) {
        paramValuesData = try? JSONEncoder().encode(values)
        updatedAt = Date()
    }

    func replaceManifest(_ newManifest: EffectManifest) throws {
        manifestData = try ManifestCodec.encode(newManifest)
        name = newManifest.name
        author = newManifest.author
        version = newManifest.version
        updatedAt = Date()
    }
}
