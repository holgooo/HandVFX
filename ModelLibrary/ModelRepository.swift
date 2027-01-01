import Foundation
import Combine
import SwiftData

/// Local 3D model library. The directory tree is the source of truth; SwiftData
/// mirrors metadata and is reconciled from manifest.json on launch.
@MainActor
final class ModelRepository: ObservableObject {
    let root: URL
    let modelsDirectory: URL
    let stagingDirectory: URL

    @Published private(set) var assets: [ModelAsset] = []
    @Published private(set) var isImporting = false
    @Published private(set) var importPhase: String?

    private let container: ModelContainer
    private let context: ModelContext
    private let generateThumbnails: Bool

    init(root: URL? = nil, inMemory: Bool = false, generateThumbnails: Bool = true) throws {
        let fileManager = FileManager.default
        let base: URL
        if let root {
            base = root
        } else {
            let appSupport = try fileManager.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            base = appSupport.appendingPathComponent("HandVFX", isDirectory: true)
        }
        self.root = base
        self.modelsDirectory = base.appendingPathComponent("Models", isDirectory: true)
        self.stagingDirectory = base.appendingPathComponent("ModelStaging", isDirectory: true)
        self.generateThumbnails = generateThumbnails
        for directory in [modelsDirectory, stagingDirectory] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let schema = Schema([ModelAsset.self])
        let container: ModelContainer
        if inMemory {
            container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            )
        } else {
            let storeDirectory = base.appendingPathComponent("ModelStore", isDirectory: true)
            try fileManager.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
            let storeURL = storeDirectory.appendingPathComponent("model-assets.store")
            if let opened = try? ModelContainer(for: schema, configurations: ModelConfiguration(url: storeURL)) {
                container = opened
            } else {
                // model packages/manifests on disk are the source of truth;
                // back up a corrupt SwiftData store and rebuild it.
                Self.backupStore(at: storeURL, fileManager: fileManager)
                if let recovered = try? ModelContainer(for: schema, configurations: ModelConfiguration(url: storeURL)) {
                    container = recovered
                } else {
                    container = try ModelContainer(
                        for: schema,
                        configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
                    )
                }
            }
        }
        self.container = container
        self.context = ModelContext(container)
        self.context.autosaveEnabled = true
        try refresh()
    }

    private static func backupStore(at storeURL: URL, fileManager: FileManager) {
        let directory = storeURL.deletingLastPathComponent()
        let recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
        try? fileManager.createDirectory(at: recovery, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        for suffix in ["", "-shm", "-wal"] {
            let source = directory.appendingPathComponent(storeURL.lastPathComponent + suffix)
            if fileManager.fileExists(atPath: source.path) {
                try? fileManager.moveItem(
                    at: source,
                    to: recovery.appendingPathComponent("\(stamp)-\(storeURL.lastPathComponent)\(suffix)")
                )
            }
        }
    }

    // MARK: - URLs

    func directoryURL(for asset: ModelAsset) -> URL {
        modelsDirectory.appendingPathComponent(asset.relativeDirectory, isDirectory: true)
    }

    func modelURL(for asset: ModelAsset) -> URL {
        directoryURL(for: asset).appendingPathComponent("model.usdz")
    }

    func thumbnailURL(for asset: ModelAsset) -> URL {
        directoryURL(for: asset).appendingPathComponent("thumb.png")
    }

    var defaultAsset: ModelAsset? {
        assets.first(where: \.isDefault) ?? assets.first
    }

    // MARK: - Load / reconcile

    func refresh() throws {
        let fileManager = FileManager.default
        let fetched = try context.fetch(FetchDescriptor<ModelAsset>())
        var known = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })

        // Drop records whose package disappeared.
        for record in fetched where !fileManager.fileExists(atPath: modelURL(for: record).path) {
            context.delete(record)
            known.removeValue(forKey: record.id)
        }

        // Recover metadata from on-disk manifest.json files.
        let directories = try fileManager.contentsOfDirectory(
            at: modelsDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )
        for directory in directories {
            let directoryName = directory.lastPathComponent
            guard UUID(uuidString: directoryName) != nil else { continue }
            let manifestURL = directory.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? Self.decoder.decode(ModelManifest.self, from: data),
                  manifest.id.uuidString == directoryName,
                  fileManager.fileExists(atPath: directory.appendingPathComponent("model.usdz").path) else {
                continue
            }
            if let existing = known[manifest.id] {
                if existing.name != manifest.name { existing.name = manifest.name }
                if existing.realHeightMeters != manifest.realHeightMeters {
                    existing.realHeightMeters = manifest.realHeightMeters
                }
                if manifest.isDefault == true { existing.isDefault = true }
            } else {
                let record = ModelAsset(
                    id: manifest.id, name: manifest.name, source: manifest.source,
                    relativeDirectory: directoryName,
                    realHeightMeters: manifest.realHeightMeters,
                    triangleCount: manifest.triangleCount, createdAt: manifest.createdAt,
                    isDefault: manifest.isDefault ?? false,
                    originalFormat: manifest.originalFormat,
                    fileSizeBytes: manifest.fileSizeBytes,
                    needsHeightCalibration: manifest.needsHeightCalibration
                )
                context.insert(record)
                known[manifest.id] = record
            }
        }

        var all = try context.fetch(FetchDescriptor<ModelAsset>())
        if let firstDefault = all.first(where: \.isDefault) {
            for item in all where item.isDefault && item.id != firstDefault.id { item.isDefault = false }
        } else if let first = all.first {
            first.isDefault = true
        }
        try context.save()
        all = try context.fetch(FetchDescriptor<ModelAsset>())
        assets = Self.sorted(all)
    }

    // MARK: - Import

    /// Imports a security-scoped URL, copies it into app storage, validates and
    /// converts to USDZ, writes thumbnail/manifest, then publishes metadata.
    func importModel(
        from sourceURL: URL,
        suggestedName: String? = nil,
        realHeightMeters: Double? = nil,
        source: ModelSource = .imported
    ) async throws -> ModelAsset {
        guard !isImporting else { throw ModelImportFailure.importInProgress }
        isImporting = true
        importPhase = "正在读取文件…"
        defer {
            isImporting = false
            importPhase = nil
        }
        let fileManager = FileManager.default
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }

        let id = UUID()
        let stagingDirectoryURL = stagingDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            importPhase = "正在校验并转换为 USDZ…"
            let info = try await ModelImportService.prepare(
                sourceURL: sourceURL, stagingDirectory: stagingDirectoryURL,
                suggestedName: suggestedName ?? sourceURL.deletingPathExtension().lastPathComponent
            )
            let displayName = try uniqueName(base: sanitizedDisplayName(
                suggestedName ?? sourceURL.deletingPathExtension().lastPathComponent
            ), excluding: nil)
            let height = min(20, max(0.01, realHeightMeters ?? ModelImportService.defaultRealHeightMeters))
            let asset = ModelAsset(
                id: id, name: displayName, source: source, relativeDirectory: id.uuidString,
                realHeightMeters: height, triangleCount: info.triangleCount, isDefault: assets.isEmpty,
                originalFormat: info.originalFormat, fileSizeBytes: info.originalFileSize,
                needsHeightCalibration: source == .scanned && realHeightMeters == nil
            )

            if generateThumbnails {
                importPhase = "正在生成缩略图…"
                if let data = await ModelThumbnailRenderer.renderPNG(for: info.usdzURL) {
                    try data.write(to: stagingDirectoryURL.appendingPathComponent("thumb.png"), options: .atomic)
                }
            }
            try writeManifest(asset, to: stagingDirectoryURL)

            // Do not move transient input copies into the installed package.
            let validNames: Set<String> = ["model.usdz", "thumb.png", "manifest.json"]
            for item in try fileManager.contentsOfDirectory(at: stagingDirectoryURL, includingPropertiesForKeys: nil)
            where !validNames.contains(item.lastPathComponent) {
                try? fileManager.removeItem(at: item)
            }

            let finalDirectory = modelsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
            try fileManager.moveItem(at: stagingDirectoryURL, to: finalDirectory)
            context.insert(asset)
            do {
                try context.save()
            } catch {
                try? fileManager.removeItem(at: finalDirectory)
                throw error
            }
            try refresh()
            return asset
        } catch {
            try? fileManager.removeItem(at: stagingDirectoryURL)
            throw error
        }
    }

    // MARK: - Management

    func rename(_ asset: ModelAsset, to newName: String) throws {
        let cleaned = sanitizedDisplayName(newName)
        guard !cleaned.isEmpty else { throw HandVFXError("名称无效", "请输入模型名称。") }
        asset.name = try uniqueName(base: cleaned, excluding: asset.id)
        try context.save()
        try writeManifest(asset, to: directoryURL(for: asset))
        try refresh()
    }

    func setDefault(_ asset: ModelAsset) throws {
        for item in assets { item.isDefault = (item.id == asset.id) }
        try context.save()
        for item in assets where fileManagerDirectoryExists(for: item) {
            try? writeManifest(item, to: directoryURL(for: item))
        }
        try refresh()
    }

    func duplicate(_ asset: ModelAsset) throws -> ModelAsset {
        let fileManager = FileManager.default
        let newID = UUID()
        let newName = try uniqueName(base: "\(asset.name) 副本", excluding: nil)
        let sourceDirectory = directoryURL(for: asset)
        let destinationDirectory = modelsDirectory.appendingPathComponent(newID.uuidString, isDirectory: true)
        try fileManager.copyItem(at: sourceDirectory, to: destinationDirectory)
        let copy = ModelAsset(
            id: newID, name: newName, source: asset.source, relativeDirectory: newID.uuidString,
            realHeightMeters: asset.realHeightMeters, triangleCount: asset.triangleCount,
            isDefault: false, originalFormat: asset.originalFormat,
            fileSizeBytes: asset.fileSizeBytes, needsHeightCalibration: asset.needsHeightCalibration
        )
        do {
            try writeManifest(copy, to: destinationDirectory)
            context.insert(copy)
            try context.save()
        } catch {
            context.delete(copy)
            try? fileManager.removeItem(at: destinationDirectory)
            throw error
        }
        try refresh()
        return copy
    }

    func delete(_ asset: ModelAsset) throws {
        let wasDefault = asset.isDefault
        let directory = directoryURL(for: asset)
        context.delete(asset)
        try context.save()
        if fileManagerDirectoryExists(at: directory) {
            try FileManager.default.removeItem(at: directory)
        }
        try refresh()
        if wasDefault, let replacement = assets.first, !replacement.isDefault {
            try setDefault(replacement)
        }
    }

    func updateRealHeight(_ asset: ModelAsset, centimeters: Double) throws {
        let clamped = min(20, max(0.01, centimeters / 100.0))
        asset.realHeightMeters = clamped
        asset.needsHeightCalibration = false
        try context.save()
        try writeManifest(asset, to: directoryURL(for: asset))
        try refresh()
    }

    // MARK: - Helpers

    private func fileManagerDirectoryExists(for asset: ModelAsset) -> Bool {
        fileManagerDirectoryExists(at: directoryURL(for: asset))
    }

    private func fileManagerDirectoryExists(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func sanitizedDisplayName(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "/", with: "-")
        value = value.replacingOccurrences(of: "\\", with: "-")
        value = value.replacingOccurrences(of: ":", with: "-")
        if value.isEmpty { value = "未命名模型" }
        return String(value.prefix(80))
    }

    private func uniqueName(base: String, excluding excludedID: UUID?) throws -> String {
        let existing = try context.fetch(FetchDescriptor<ModelAsset>())
            .filter { $0.id != excludedID }
            .map { $0.name.lowercased() }
        let existingSet = Set(existing)
        if !existingSet.contains(base.lowercased()) { return base }
        var index = 2
        while existingSet.contains("\(base) (\(index))".lowercased()) { index += 1 }
        return "\(base) (\(index))"
    }

    private func writeManifest(_ asset: ModelAsset, to directory: URL) throws {
        let manifest = ModelManifest(
            id: asset.id, name: asset.name, source: asset.source,
            realHeightMeters: asset.realHeightMeters, triangleCount: asset.triangleCount,
            createdAt: asset.createdAt, originalFormat: asset.originalFormat,
            fileSizeBytes: asset.fileSizeBytes, needsHeightCalibration: asset.needsHeightCalibration,
            lods: nil, isDefault: asset.isDefault
        )
        let data = try Self.encoder.encode(manifest)
        try data.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
    }

    private static func sorted(_ items: [ModelAsset]) -> [ModelAsset] {
        items.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.createdAt > rhs.createdAt
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
