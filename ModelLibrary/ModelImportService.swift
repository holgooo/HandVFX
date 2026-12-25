import Foundation
import ModelIO
import simd

enum ModelImportFailure: LocalizedError, Sendable {
    case unsupportedFormat(String)
    case emptyFile
    case fileTooLarge(Int)
    case invalidModel
    case tooManyTriangles(Int, Int)
    case conversionFailed(String)
    case importInProgress

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "暂不支持 .\(ext) 格式。当前可导入 USDZ、OBJ、STL。"
        case .emptyFile:
            return "模型文件为空。"
        case .fileTooLarge(let bytes):
            let mb = Double(bytes) / 1_048_576
            return String(format: "模型文件 %.1fMB，超过 200MB 限制。", mb)
        case .invalidModel:
            return "模型无法解析，或包围盒无效。"
        case .tooManyTriangles(let count, let limit):
            return "模型有 \(count) 个三角面，超过 \(limit) 个的上限。"
        case .conversionFailed(let detail):
            return "模型转换为 USDZ 失败：\(detail)"
        case .importInProgress:
            return "已有一个模型正在导入，请稍候。"
        }
    }
}

struct ImportedModelInfo: Sendable {
    let usdzURL: URL
    let triangleCount: Int
    let boundingBoxExtent: SIMD3<Float>
    let originalFormat: String
    let originalFileSize: Int
}

enum ModelImportService {
    static let supportedExtensions: Set<String> = ["usdz", "obj", "stl"]
    static let maxFileBytes = 200 * 1024 * 1024
    static let maxImportTriangles = 300_000
    static let defaultRealHeightMeters = 1.0

    /// Copies the selected file to staging, validates/converts it and returns a
    /// processed USDZ. All ModelIO work runs off the main actor.
    static func prepare(
        sourceURL: URL,
        stagingDirectory: URL,
        suggestedName: String
    ) async throws -> ImportedModelInfo {
        let inputURL = sourceURL
        let staging = stagingDirectory
        return try await Task.detached(priority: .userInitiated) {
            try prepareSynchronously(sourceURL: inputURL, stagingDirectory: staging)
        }.value
    }

    private static func prepareSynchronously(sourceURL: URL, stagingDirectory: URL) throws -> ImportedModelInfo {
        let ext = sourceURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw ModelImportFailure.unsupportedFormat(ext)
        }
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        } catch {
            throw ModelImportFailure.invalidModel
        }
        let fileSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize > 0 else { throw ModelImportFailure.emptyFile }
        guard fileSize <= maxFileBytes else { throw ModelImportFailure.fileTooLarge(fileSize) }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let inputCopy = stagingDirectory.appendingPathComponent("input").appendingPathExtension(ext)
        do {
            try fileManager.copyItem(at: sourceURL, to: inputCopy)
        } catch {
            throw ModelImportFailure.invalidModel
        }
        let outputURL = stagingDirectory.appendingPathComponent("model.usdz")

        do {
            if ext == "usdz" {
                try fileManager.copyItem(at: inputCopy, to: outputURL)
            } else {
                if #available(iOS 18.0, *) {
                    MDLUtility.convert(toUSDZ: inputCopy, writeTo: outputURL)
                } else {
                    let asset = MDLAsset(url: inputCopy)
                    asset.loadTextures()
                    guard MDLAsset.canExportFileExtension("usdz") else {
                        throw ModelImportFailure.conversionFailed("此系统版本需要 iOS 18 或更高版本才能转换为 USDZ")
                    }
                    try asset.export(to: outputURL)
                }
            }
        } catch let failure as ModelImportFailure {
            throw failure
        } catch {
            throw ModelImportFailure.conversionFailed(error.localizedDescription)
        }
        guard fileManager.fileExists(atPath: outputURL.path) else {
            throw ModelImportFailure.conversionFailed("未生成输出文件")
        }

        let outputAsset = MDLAsset(url: outputURL)
        let stats = try modelStatistics(asset: outputAsset)
        guard stats.triangles > 0 else { throw ModelImportFailure.invalidModel }
        guard stats.triangles <= maxImportTriangles else {
            throw ModelImportFailure.tooManyTriangles(stats.triangles, maxImportTriangles)
        }
        return ImportedModelInfo(
            usdzURL: outputURL,
            triangleCount: stats.triangles,
            boundingBoxExtent: stats.extent,
            originalFormat: ext,
            originalFileSize: fileSize
        )
    }

    struct ModelStatistics {
        let triangles: Int
        let extent: SIMD3<Float>
    }

    static func modelStatistics(asset: MDLAsset) throws -> ModelStatistics {
        var triangles = 0
        var lower = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var foundMesh = false

        for object in asset.childObjects(of: MDLMesh.self) {
            guard let mesh = object as? MDLMesh else { continue }
            foundMesh = true
            let bounds = mesh.boundingBox
            let mn = SIMD3<Float>(bounds.minBounds.x, bounds.minBounds.y, bounds.minBounds.z)
            let mx = SIMD3<Float>(bounds.maxBounds.x, bounds.maxBounds.y, bounds.maxBounds.z)
            if mn.x.isFinite, mn.y.isFinite, mn.z.isFinite, mx.x.isFinite, mx.y.isFinite, mx.z.isFinite {
                lower = simd_min(lower, mn)
                upper = simd_max(upper, mx)
            }
            if let submeshes = mesh.submeshes as? [MDLSubmesh], !submeshes.isEmpty {
                for submesh in submeshes where submesh.geometryType == .triangles {
                    triangles += submesh.indexCount / 3
                }
            } else {
                triangles += mesh.vertexCount / 3
            }
        }
        guard foundMesh, lower.x.isFinite, upper.x.isFinite else { throw ModelImportFailure.invalidModel }
        let extent = upper - lower
        guard extent.x.isFinite, extent.y.isFinite, extent.z.isFinite,
              max(extent.x, max(extent.y, extent.z)) > 0.000001 else {
            throw ModelImportFailure.invalidModel
        }
        return ModelStatistics(triangles: triangles, extent: extent)
    }
}
