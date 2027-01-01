import Foundation
import SwiftData

/// Owns the local effect library. Package files are the source of truth; SwiftData
/// stores metadata, enabled flags, parameter memory and editor drafts.
@MainActor
final class EffectRepository {
    let root: URL
    let effectsDirectory: URL
    let stagingDirectory: URL
    let exportsDirectory: URL
    let recordingsDirectory: URL
    let packageService: EffectPackageService

    private let container: ModelContainer
    private let context: ModelContext
    private let bundle: Bundle
    private let defaults: UserDefaults
    private(set) var builtInIDs = Set<String>()
    private let hiddenBuiltInsKey = "handvfx.hiddenBuiltIns"

    init(
        root: URL? = nil, inMemory: Bool = false, bundle: Bundle = .main,
        defaults: UserDefaults = .standard, storeURL: URL? = nil
    ) throws {
        let fileManager = FileManager.default
        let base = root ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HandVFX", isDirectory: true)
        self.root = base
        self.effectsDirectory = base.appendingPathComponent("Effects", isDirectory: true)
        self.stagingDirectory = base.appendingPathComponent("Staging", isDirectory: true)
        self.exportsDirectory = base.appendingPathComponent("Exports", isDirectory: true)
        self.recordingsDirectory = base.appendingPathComponent("Recordings", isDirectory: true)
        self.bundle = bundle
        self.defaults = defaults
        for directory in [effectsDirectory, stagingDirectory, exportsDirectory, recordingsDirectory] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        self.packageService = EffectPackageService(stagingRoot: stagingDirectory)
        let container: ModelContainer
        if inMemory {
            guard let memory = try? ModelContainer(
                for: InstalledEffect.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            ) else {
                throw HandVFXError("无法打开本地特效库", "无法创建内存存储")
            }
            container = memory
        } else if let opened = Self.openStore(storeURL: storeURL) {
            container = opened
        } else {
            // SwiftData only mirrors metadata; the Effects/ packages are the
            // source of truth. A corrupt or incompatible store must never
            // block app launch: back it up, recreate it, and as a last resort
            // continue with an in-memory store (rebuilt from disk on next run).
            Self.backupStore(storeURL: storeURL, fileManager: fileManager)
            if let recovered = Self.openStore(storeURL: storeURL) {
                container = recovered
            } else if let memory = try? ModelContainer(
                for: InstalledEffect.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            ) {
                container = memory
            } else {
                throw HandVFXError("无法打开本地特效库", "SwiftData 存储不可用")
            }
        }
        self.container = container
        self.context = ModelContext(container)
        self.context.autosaveEnabled = true
    }

    private static func openStore(storeURL: URL?) -> ModelContainer? {
        let configuration: ModelConfiguration
        if let storeURL {
            configuration = ModelConfiguration(url: storeURL)
        } else {
            configuration = ModelConfiguration(isStoredInMemoryOnly: false)
        }
        return try? ModelContainer(for: InstalledEffect.self, configurations: configuration)
    }

    /// Moves the SwiftData store (and its -shm/-wal sidecars) into
    /// StoreRecovery so a damaged database can be rebuilt without touching
    /// effect packages, recordings or models.
    private static func backupStore(storeURL: URL?, fileManager: FileManager) {
        let store = storeURL ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("default.store")
        let directory = store.deletingLastPathComponent()
        let recovery = directory.appendingPathComponent("StoreRecovery", isDirectory: true)
        try? fileManager.createDirectory(at: recovery, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        for suffix in ["", "-shm", "-wal"] {
            let source = directory.appendingPathComponent(store.lastPathComponent + suffix)
            if fileManager.fileExists(atPath: source.path) {
                try? fileManager.moveItem(
                    at: source,
                    to: recovery.appendingPathComponent("\(stamp)-\(store.lastPathComponent)\(suffix)")
                )
            }
        }
    }

    /// Quarantines the default SwiftData store before an AppModel rebuild.
    static func quarantineDefaultStore() {
        backupStore(storeURL: nil, fileManager: .default)
    }

    // MARK: - Bootstrap and listing

    func bootstrapBuiltIns() throws {
        let bundled = bundle.urls(forResourcesWithExtension: "fxpkg", subdirectory: "SampleEffects")
            ?? bundle.urls(forResourcesWithExtension: "fxpkg", subdirectory: nil)
            ?? []
        var discovered = Set<String>()
        for url in bundled.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                let inspected = try packageService.inspect(url: url)
                guard inspected.manifest.id.hasPrefix("com.handvfx.builtin.") else {
                    packageService.discard(inspected)
                    continue
                }
                discovered.insert(inspected.manifest.id)
                let isHidden = hiddenBuiltIns.contains(inspected.manifest.id)
                let existing = try fetchEffect(id: inspected.manifest.id)
                if isHidden {
                    packageService.discard(inspected)
                    continue
                }
                if existing == nil {
                    try commitStagedBuiltIn(inspected)
                } else {
                    packageService.discard(inspected)
                }
            } catch {
                // A broken bundled sample must not prevent the app from launching;
                // it will be surfaced through the library's diagnostics.
                continue
            }
        }
        builtInIDs = discovered
        try reconcileWithDisk()
    }

    func fetchEffects() throws -> [InstalledEffect] {
        let all = try context.fetch(FetchDescriptor<InstalledEffect>())
        return all.sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func fetchEffect(id: String) throws -> InstalledEffect? {
        var descriptor = FetchDescriptor<InstalledEffect>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    func isReserved(id: String) -> Bool {
        builtInIDs.contains(id) || id.hasPrefix("com.handvfx.builtin.")
    }

    // MARK: - Import / install

    func inspectImport(url: URL, originalFileName: String? = nil) throws -> InspectedPackage {
        do {
            return try packageService.inspect(url: url, originalFileName: originalFileName)
        } catch {
            throw HandVFXError(
                (error as? EffectPackageError)?.title ?? "无法导入效果包",
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }
    }

    func cancelImport(_ inspected: InspectedPackage) {
        packageService.discard(inspected)
    }

    func hasConflict(_ manifest: EffectManifest) throws -> Bool {
        try fetchEffect(id: manifest.id) != nil
    }

    func commitImport(_ inspected: InspectedPackage, replacingExisting: Bool) throws -> InstalledEffect {
        let manifest = inspected.manifest
        guard !isReserved(id: manifest.id) else {
            packageService.discard(inspected)
            throw HandVFXError("无法导入", "manifest.id 使用了保留的内置效果 ID，不能覆盖内置效果。")
        }
        let existing = try fetchEffect(id: manifest.id)
        if existing != nil, !replacingExisting {
            packageService.discard(inspected)
            throw HandVFXError("效果已存在", "库中已有 ID 为 \(manifest.id) 的效果。可返回选择替换或取消。")
        }
        let target = effectsDirectory.appendingPathComponent(manifest.id, isDirectory: true)
        let backup = stagingDirectory.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)
        let hadExisting = FileManager.default.fileExists(atPath: target.path)
        do {
            if hadExisting {
                try FileManager.default.moveItem(at: target, to: backup)
            }
            try FileManager.default.moveItem(at: inspected.stagingDirectory, to: target)
            let effect: InstalledEffect
            if let existing {
                try existing.replaceManifest(manifest)
                existing.isBuiltIn = false
                existing.enabled = true
                existing.draftSource = nil
                existing.setSavedParamValues([:])
                effect = existing
            } else {
                effect = try InstalledEffect(manifest: manifest, isBuiltIn: false)
                context.insert(effect)
            }
            try context.save()
            if hadExisting { try? FileManager.default.removeItem(at: backup) }
            return effect
        } catch {
            if FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.removeItem(at: target)
            }
            if hadExisting, FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.moveItem(at: backup, to: target)
            }
            context.rollback()
            throw HandVFXError("无法安装效果", error.localizedDescription)
        }
    }

    private func commitStagedBuiltIn(_ inspected: InspectedPackage) throws {
        let manifest = inspected.manifest
        let target = effectsDirectory.appendingPathComponent(manifest.id, isDirectory: true)
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        try FileManager.default.moveItem(at: inspected.stagingDirectory, to: target)
        let effect = try InstalledEffect(manifest: manifest, isBuiltIn: true)
        context.insert(effect)
        do {
            try context.save()
        } catch {
            try? FileManager.default.removeItem(at: target)
            context.rollback()
            throw error
        }
    }

    // MARK: - Library operations

    func rename(_ effect: InstalledEffect, to rawName: String) throws {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else {
            throw HandVFXError("名称无效", "名称需要为 1–40 个字符，且不能只包含空白。")
        }
        effect.name = name
        effect.updatedAt = Date()
        try context.save()
    }

    func setEnabled(_ effect: InstalledEffect, enabled: Bool) throws {
        effect.enabled = enabled
        effect.updatedAt = Date()
        try context.save()
    }

    func saveParamValues(_ values: [String: ParamValue], for effect: InstalledEffect) throws {
        effect.setSavedParamValues(values)
        try context.save()
    }

    func duplicate(_ effect: InstalledEffect) throws -> InstalledEffect {
        guard let manifest = effect.manifest else {
            throw HandVFXError("无法复制", "原效果的 manifest 已损坏。")
        }
        let suffix = " 副本"
        let baseName = effect.name.count + suffix.count > 40
            ? String(effect.name.prefix(40 - suffix.count))
            : effect.name
        let name = baseName + suffix
        let newID = "com.handvfx.user.u\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        let duplicateManifest = manifest.withIdentity(id: newID, name: name)
        do {
            try ManifestValidator.validate(duplicateManifest)
        } catch {
            throw HandVFXError("无法复制", (error as? LocalizedError)?.errorDescription ?? "生成的新效果 ID 无效")
        }
        let source = effectsDirectory.appendingPathComponent(effect.id, isDirectory: true)
        let target = effectsDirectory.appendingPathComponent(newID, isDirectory: true)
        let staging = stagingDirectory.appendingPathComponent("duplicate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.copyItem(at: source, to: staging)
            let manifestData = try ManifestCodec.encode(duplicateManifest)
            try manifestData.write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
            try FileManager.default.moveItem(at: staging, to: target)
            let copy = try InstalledEffect(manifest: duplicateManifest, isBuiltIn: false)
            context.insert(copy)
            try context.save()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: staging)
            if FileManager.default.fileExists(atPath: target.path) {
                try? FileManager.default.removeItem(at: target)
            }
            context.rollback()
            throw HandVFXError("无法复制效果", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func delete(_ effect: InstalledEffect) throws {
        let id = effect.id
        let directory = effectsDirectory.appendingPathComponent(id, isDirectory: true)
        let wasBuiltIn = effect.isBuiltIn
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        context.delete(effect)
        try context.save()
        if wasBuiltIn {
            var hidden = hiddenBuiltIns
            hidden.insert(id)
            defaults.set(hidden.sorted(), forKey: hiddenBuiltInsKey)
        }
    }

    func restoreBuiltIns() throws {
        defaults.removeObject(forKey: hiddenBuiltInsKey)
        for id in builtInIDs {
            if let effect = try fetchEffect(id: id) {
                let directory = effectsDirectory.appendingPathComponent(id, isDirectory: true)
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
                context.delete(effect)
            }
        }
        try context.save()
        try bootstrapBuiltIns()
    }

    // MARK: - Export and files

    func export(_ effect: InstalledEffect) throws -> URL {
        guard let manifest = effect.manifest else {
            throw HandVFXError("无法导出", "效果 manifest 已损坏。")
        }
        let directory = effectsDirectory.appendingPathComponent(effect.id, isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else {
            throw HandVFXError("无法导出", "效果文件不在本地。")
        }
        var writer = ZipWriter()
        let exportedManifest = manifest.renaming(effect.name)
        do {
            let manifestData = try ManifestCodec.encode(exportedManifest)
            try writer.addFile(path: "manifest.json", data: manifestData)
            for name in ["effect.js", "effect.metal", "preview.mp4"] {
                let data = try Data(contentsOf: directory.appendingPathComponent(name), options: .mappedIfSafe)
                try writer.addFile(path: name, data: data)
            }
            for asset in exportedManifest.assets {
                let relative = "assets/" + asset
                let data = try Data(contentsOf: directory.appendingPathComponent(relative), options: .mappedIfSafe)
                try writer.addFile(path: relative, data: data)
            }
            let archive = try writer.finalize()
            let output = exportsDirectory.appendingPathComponent("\(effect.id)-\(effect.version).fxpkg")
            try archive.write(to: output, options: .atomic)
            return output
        } catch {
            throw HandVFXError("无法导出", (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func packageURL(for effect: InstalledEffect) -> URL {
        effectsDirectory.appendingPathComponent(effect.id, isDirectory: true)
    }

    func previewURL(for effect: InstalledEffect) -> URL {
        packageURL(for: effect).appendingPathComponent("preview.mp4")
    }

    func loadSource(for effect: InstalledEffect) -> String? {
        if let draft = effect.draftSource, !draft.isEmpty { return draft }
        guard let data = try? Data(contentsOf: packageURL(for: effect).appendingPathComponent("effect.js")) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func loadActiveSource(for effect: InstalledEffect) -> String? {
        guard let data = try? Data(contentsOf: packageURL(for: effect).appendingPathComponent("effect.js")) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func loadShader(for effect: InstalledEffect) throws -> String {
        let data = try Data(contentsOf: packageURL(for: effect).appendingPathComponent("effect.metal"))
        guard let source = String(data: data, encoding: .utf8) else {
            throw HandVFXError("着色器读取失败", "effect.metal 不是 UTF-8 文本")
        }
        return source
    }

    func saveDraft(_ source: String, for effect: InstalledEffect) throws {
        effect.draftSource = source
        effect.updatedAt = Date()
        try context.save()
    }

    func discardDraft(for effect: InstalledEffect) throws {
        effect.draftSource = nil
        effect.updatedAt = Date()
        try context.save()
    }

    func commitScript(_ source: String, for effect: InstalledEffect) throws {
        let url = packageURL(for: effect).appendingPathComponent("effect.js")
        do {
            try Data(source.utf8).write(to: url, options: .atomic)
            effect.draftSource = nil
            effect.updatedAt = Date()
            try context.save()
        } catch {
            throw HandVFXError("无法保存脚本", error.localizedDescription)
        }
    }

    func recordingURL() -> URL {
        recordingsDirectory.appendingPathComponent("recording-\(UUID().uuidString).mp4")
    }

    func resolvedParams(for manifest: EffectManifest) -> [String: ParamValue] {
        var result = manifest.defaultParams
        return result
    }

    // MARK: - Helpers

    private var hiddenBuiltIns: Set<String> {
        Set(defaults.stringArray(forKey: hiddenBuiltInsKey) ?? [])
    }

    private func reconcileWithDisk() throws {
        let all = try context.fetch(FetchDescriptor<InstalledEffect>())
        var changed = false
        for effect in all {
            let directory = effectsDirectory.appendingPathComponent(effect.id, isDirectory: true)
            if !FileManager.default.fileExists(atPath: directory.appendingPathComponent("manifest.json").path) {
                context.delete(effect)
                changed = true
            }
        }
        if changed { try context.save() }
    }
}
