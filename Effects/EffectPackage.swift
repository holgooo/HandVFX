import Foundation

struct InspectedPackage: Identifiable, Sendable {
    let id = UUID()
    let manifest: EffectManifest
    let stagingDirectory: URL
    let originalFileName: String
    let archiveByteCount: Int
}

struct EffectPackageError: LocalizedError, Sendable {
    let title: String
    let message: String
    init(_ message: String, title: String = "无法导入效果包") {
        self.title = title
        self.message = message
    }
    var errorDescription: String? { message }
}

/// Validates and unpacks an untrusted .fxpkg into an isolated staging directory.
/// It never writes to the final Effects directory and never executes a package before validation.
final class EffectPackageService: @unchecked Sendable {
    let stagingRoot: URL
    private let fileManager = FileManager.default

    init(stagingRoot: URL) {
        self.stagingRoot = stagingRoot
    }

    func inspect(url: URL, originalFileName: String? = nil) throws -> InspectedPackage {
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        } catch {
            throw EffectPackageError("无法读取效果包：\(error.localizedDescription)")
        }
        if values.isSymbolicLink == true || values.isRegularFile == false {
            throw EffectPackageError("只能导入普通 .fxpkg 文件，不接受文件夹或符号链接")
        }
        guard let fileSize = values.fileSize, fileSize > 0 else {
            throw EffectPackageError("效果包为空或无法读取")
        }
        guard fileSize <= EffectPackageRules.maxArchiveBytes else {
            throw EffectPackageError("效果包为 \(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))，超过 20MB 上限")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw EffectPackageError("无法读取效果包：\(error.localizedDescription)")
        }
        guard data.count > 0, data.count <= EffectPackageRules.maxArchiveBytes else {
            throw EffectPackageError("效果包超过 20MB 上限")
        }
        let reader: ZipReader
        do {
            reader = try ZipReader(data: data)
        } catch {
            throw EffectPackageError((error as? LocalizedError)?.errorDescription ?? "ZIP 结构无效")
        }

        let fileEntries = try validateEntryNames(reader.entries)
        let byName = Dictionary(uniqueKeysWithValues: fileEntries.map { ($0.name, $0) })
        for required in EffectPackageRules.fixedFiles where byName[required] == nil {
            throw EffectPackageError("效果包缺少必需文件：\(required)")
        }

        let manifestData = try extract(reader, byName["manifest.json"]!)
        let manifest: EffectManifest
        do {
            manifest = try ManifestCodec.decode(manifestData)
        } catch {
            throw EffectPackageError((error as? LocalizedError)?.errorDescription ?? "manifest.json 校验失败")
        }

        let archiveAssets = Set(fileEntries.compactMap { entry -> String? in
            guard entry.name.hasPrefix("assets/") else { return nil }
            return String(entry.name.dropFirst("assets/".count))
        })
        guard archiveAssets == Set(manifest.assets) else {
            let missing = Set(manifest.assets).subtracting(archiveAssets).sorted()
            let unreferenced = archiveAssets.subtracting(manifest.assets).sorted()
            var detail = ""
            if let name = missing.first { detail = "缺少声明的资源：assets/\(name)" }
            else if let name = unreferenced.first { detail = "包含未声明的资源：assets/\(name)" }
            throw EffectPackageError(detail.isEmpty ? "资源清单与实际归档不一致" : detail)
        }

        let jsData = try extract(reader, byName["effect.js"]!)
        let metalData = try extract(reader, byName["effect.metal"]!)
        let previewData = try extract(reader, byName["preview.mp4"]!)
        guard let jsSource = String(data: jsData, encoding: .utf8), !jsSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EffectPackageError("effect.js 必须为非空 UTF-8 脚本")
        }
        guard let metalSource = String(data: metalData, encoding: .utf8), !metalSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EffectPackageError("effect.metal 必须为非空 UTF-8 着色器源码")
        }
        guard EffectPackageService.hasMP4Signature(previewData) else {
            throw EffectPackageError("preview.mp4 不是可识别的 MP4 视频容器")
        }

        // Validate scripts/shader before creating a staging package. This is the
        // earliest point where dynamic code can be rejected without executing setup().
        do {
            try ScriptRuntime.validateSyntax(source: jsSource)
        } catch {
            throw EffectPackageError("effect.js 语法校验失败：\((error as? LocalizedError)?.errorDescription ?? "未知错误")")
        }
        do {
            try MetalShaderCompiler.validateSource(metalSource)
        } catch {
            throw EffectPackageError("effect.metal 编译校验失败：\((error as? LocalizedError)?.errorDescription ?? "未知错误")")
        }

        let stage = stagingRoot.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: stage, withIntermediateDirectories: true)
            try manifestData.write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
            try jsData.write(to: stage.appendingPathComponent("effect.js"), options: .atomic)
            try metalData.write(to: stage.appendingPathComponent("effect.metal"), options: .atomic)
            try previewData.write(to: stage.appendingPathComponent("preview.mp4"), options: .atomic)
            if !manifest.assets.isEmpty {
                try fileManager.createDirectory(at: stage.appendingPathComponent("assets"), withIntermediateDirectories: true)
            }
            for asset in manifest.assets {
                guard let entry = byName["assets/" + asset] else {
                    throw EffectPackageError("缺少声明的资源：assets/\(asset)")
                }
                let assetData = try extract(reader, entry)
                guard let kind = EffectPackageRules.assetKind(for: asset),
                      EffectPackageService.hasValidMagic(assetData, kind: kind, path: asset) else {
                    throw EffectPackageError("资源内容与扩展名不匹配：assets/\(asset)")
                }
                let destination = stage.appendingPathComponent("assets/\(asset)")
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try assetData.write(to: destination, options: .atomic)
            }
        } catch {
            try? fileManager.removeItem(at: stage)
            if let known = error as? EffectPackageError { throw known }
            throw EffectPackageError("无法写入暂存目录：\(error.localizedDescription)")
        }

        return InspectedPackage(
            manifest: manifest,
            stagingDirectory: stage,
            originalFileName: originalFileName ?? url.lastPathComponent,
            archiveByteCount: data.count
        )
    }

    func discard(_ inspected: InspectedPackage) {
        try? fileManager.removeItem(at: inspected.stagingDirectory)
    }

    // MARK: - Path and type checks

    private func validateEntryNames(_ entries: [ZipEntry]) throws -> [ZipEntry] {
        var files: [ZipEntry] = []
        var seen = Set<String>()
        for entry in entries {
            let name = entry.name
            guard !name.isEmpty, name.utf8.count <= 255, !name.contains("\\"), !name.hasPrefix("/") else {
                throw EffectPackageError("效果包包含不允许的路径：\(name)")
            }
            let components = name.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.contains(where: { $0 == ".." || $0 == "." }) else {
                throw EffectPackageError("效果包包含上跳或当前目录路径：\(name)")
            }
            if entry.isDirectory {
                let trimmed = String(name.dropLast())
                guard trimmed == "assets" || trimmed.hasPrefix("assets/"), isValidArchivePath(trimmed),
                      !components.contains(where: { $0.isEmpty }) else {
                    throw EffectPackageError("效果包包含不允许的目录：\(name)")
                }
                guard seen.insert(trimmed.lowercased()).inserted else {
                    throw EffectPackageError("效果包包含大小写不敏感的重复路径：\(trimmed)")
                }
                continue
            }
            guard let canonical = components.first.map(String.init) else {
                throw EffectPackageError("效果包包含空路径")
            }
            if canonical == "assets" {
                let relative = String(name.dropFirst("assets/".count))
                guard EffectPackageRules.isValidRelativeAssetPath(relative),
                      EffectPackageRules.assetKind(for: relative) != nil,
                      name.split(separator: "/").count <= 8 else {
                    throw EffectPackageError("资源路径或类型不在白名单：\(name)")
                }
            } else if !EffectPackageRules.fixedFiles.contains(name) {
                throw EffectPackageError("效果包根目录包含不允许的文件：\(name)")
            }
            guard seen.insert(name.lowercased()).inserted else {
                throw EffectPackageError("效果包包含重复或大小写冲突的路径：\(name)")
            }
            files.append(entry)
        }
        return files
    }

    private func isValidArchivePath(_ path: String) -> Bool {
        guard !path.isEmpty, EffectPackageRules.isValidRelativeAssetPath(path) else { return false }
        let first = path.split(separator: "/").first.map(String.init) ?? ""
        return first == "assets"
    }

    private func extract(_ reader: ZipReader, _ entry: ZipEntry) throws -> Data {
        do {
            return try reader.extract(entry)
        } catch {
            throw EffectPackageError("解压 \(entry.name) 失败：\((error as? LocalizedError)?.errorDescription ?? "数据损坏")")
        }
    }

    // MARK: - Magic bytes

    static func hasMP4Signature(_ data: Data) -> Bool {
        data.count >= 12 && String(data: data.subdata(in: 4..<8), encoding: .ascii) == "ftyp"
    }

    static func hasValidMagic(_ data: Data, kind: AssetKind, path: String) -> Bool {
        let ext = EffectPackageRules.fileExtension(of: path)
        switch kind {
        case .image:
            switch ext {
            case "png":
                return data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            case "jpg", "jpeg":
                return data.starts(with: [0xFF, 0xD8, 0xFF])
            case "heic":
                guard data.count >= 12, String(data: data.subdata(in: 4..<8), encoding: .ascii) == "ftyp" else { return false }
                let brand = String(data: data.subdata(in: 8..<12), encoding: .ascii) ?? ""
                return ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(brand)
            default:
                return false
            }
        case .audio:
            guard data.count >= 12 else { return false }
            switch ext {
            case "m4a":
                guard String(data: data.subdata(in: 4..<8), encoding: .ascii) == "ftyp" else { return false }
                let brand = String(data: data.subdata(in: 8..<12), encoding: .ascii) ?? ""
                return ["M4A ", "M4B ", "mp42", "isom", "iso2"].contains(brand)
            case "caf":
                return data.starts(with: Array("caff".utf8))
            case "wav":
                return String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF"
                    && String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE"
            case "aiff":
                guard String(data: data.subdata(in: 0..<4), encoding: .ascii) == "FORM" else { return false }
                let form = String(data: data.subdata(in: 8..<12), encoding: .ascii) ?? ""
                return form == "AIFF" || form == "AIFC"
            default:
                return false
            }
        }
    }
}
