import Foundation

// MARK: - Package limits shared by the manifest and archive validators

enum EffectPackageRules {
    static let schemaVersion = 1
    static let appVersion = "1.0"
    static let maxArchiveBytes = 20 * 1024 * 1024
    static let maxExtractedBytes = 80 * 1024 * 1024
    static let maxEntries = 512
    static let maxSingleFileBytes = 32 * 1024 * 1024
    static let maxCompressionRatio = 100.0
    static let maxAssets = 128
    static let maxParams = 32

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic"]
    static let audioExtensions: Set<String> = ["m4a", "caf", "wav", "aiff"]
    static let fixedFiles: Set<String> = ["manifest.json", "effect.js", "effect.metal", "preview.mp4"]

    /// Paths inside `assets` are relative, lowercase POSIX paths without `.` or `..`.
    static func isValidRelativeAssetPath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 255 else { return false }
        let pattern = "^[a-z0-9][a-z0-9._-]*(/[a-z0-9][a-z0-9._-]*)*$"
        return path.range(of: pattern, options: .regularExpression) != nil
    }

    static func fileExtension(of path: String) -> String {
        (path as NSString).pathExtension.lowercased()
    }

    static func assetKind(for path: String) -> AssetKind? {
        let ext = fileExtension(of: path)
        if imageExtensions.contains(ext) { return .image }
        if audioExtensions.contains(ext) { return .audio }
        return nil
    }
}

enum AssetKind: String, Sendable {
    case image
    case audio
}

// MARK: - Parameter model

enum ParamKind: String, Codable, CaseIterable, Sendable {
    case float
    case bool
    case color
}

enum ParamValue: Hashable, Sendable, Codable {
    case float(Double)
    case bool(Bool)
    case color(String)

    var kind: ParamKind {
        switch self {
        case .float: return .float
        case .bool: return .bool
        case .color: return .color
        }
    }

    var number: Double? {
        if case .float(let value) = self { return value }
        return nil
    }

    var boolean: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var colorHex: String? {
        if case .color(let value) = self { return value }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .float(value)
        } else if let value = try? container.decode(String.self) {
            self = .color(value)
        } else {
            throw DecodingError.typeMismatch(
                ParamValue.self,
                .init(codingPath: decoder.codingPath, debugDescription: "参数值必须是数字、布尔或颜色字符串")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .float(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .color(let value): try container.encode(value)
        }
    }
}

struct EffectParamSpec: Codable, Hashable, Identifiable, Sendable {
    let key: String
    let type: ParamKind
    let label: String
    let defaultValue: ParamValue
    let min: Double?
    let max: Double?

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, type, label, min, max
        case defaultValue = "default"
    }

    init(key: String, type: ParamKind, label: String, defaultValue: ParamValue, min: Double? = nil, max: Double? = nil) {
        self.key = key
        self.type = type
        self.label = label
        self.defaultValue = defaultValue
        self.min = min
        self.max = max
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        type = try c.decode(ParamKind.self, forKey: .type)
        label = try c.decode(String.self, forKey: .label)
        let raw = try c.decode(ParamValue.self, forKey: .defaultValue)
        guard raw.kind == type else {
            throw DecodingError.dataCorruptedError(
                forKey: .defaultValue, in: c,
                debugDescription: "参数 \(key) 的默认值类型与 type 不一致"
            )
        }
        defaultValue = raw
        switch type {
        case .float:
            min = try c.decode(Double.self, forKey: .min)
            max = try c.decode(Double.self, forKey: .max)
        case .bool, .color:
            min = nil
            max = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(type, forKey: .type)
        try c.encode(label, forKey: .label)
        try c.encode(defaultValue, forKey: .defaultValue)
        try c.encodeIfPresent(min, forKey: .min)
        try c.encodeIfPresent(max, forKey: .max)
    }

    func clamped(_ value: ParamValue) -> ParamValue {
        switch (type, value) {
        case (.float, .float(let v)):
            return .float(Swift.min(Swift.max(v, min ?? -.greatestFiniteMagnitude), max ?? .greatestFiniteMagnitude))
        case (.bool, .bool(let v)):
            return .bool(v)
        case (.color, .color(let v)):
            return .color(v.uppercased())
        default:
            return defaultValue
        }
    }
}

// MARK: - Manifest

enum EffectPermission: String, Codable, CaseIterable, Hashable, Sendable {
    case camera
    case handPose
    case bodyPose
    case face
    case segmentation
    case depth
}

struct EffectManifest: Codable, Hashable, Sendable {
    let schema: Int
    let id: String
    var name: String
    let author: String
    let version: String
    let minAppVersion: String
    let entry: String
    let shader: String
    let assets: [String]
    let permissions: [EffectPermission]
    let params: [EffectParamSpec]
    let preview: String

    func renaming(_ newName: String) -> EffectManifest {
        var copy = self
        copy.name = newName
        return copy
    }

    func withIdentity(id newID: String, name newName: String) -> EffectManifest {
        EffectManifest(
            schema: schema, id: newID, name: newName, author: author, version: version,
            minAppVersion: minAppVersion, entry: entry, shader: shader, assets: assets,
            permissions: permissions, params: params, preview: preview
        )
    }

    var permissionSet: Set<EffectPermission> { Set(permissions) }

    var defaultParams: [String: ParamValue] {
        Dictionary(uniqueKeysWithValues: params.map { ($0.key, $0.defaultValue) })
    }

    var isBuiltInID: Bool { id.hasPrefix("com.handvfx.builtin.") }
}

// MARK: - Validation

struct ManifestValidationError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

enum ManifestValidator {
    private static let keyPattern = "^[a-z][A-Za-z0-9_]{0,31}$"
    private static let colorPattern = "^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$"
    private static let namePattern = "^[A-Za-z0-9_.-]{1,255}$"

    static func validate(_ manifest: EffectManifest) throws {
        guard manifest.schema == EffectPackageRules.schemaVersion else {
            throw ManifestValidationError(message: "仅支持 schema \(EffectPackageRules.schemaVersion)，当前为 \(manifest.schema)")
        }
        try validateIdentifier(manifest.id)
        try validateText(manifest.name, field: "name", min: 1, max: 40)
        try validateText(manifest.author, field: "author", min: 1, max: 40)
        guard isSemanticVersion(manifest.version) else {
            throw ManifestValidationError(message: "version 必须为 MAJOR.MINOR.PATCH，例如 1.0.0")
        }
        guard let required = numericVersion(manifest.minAppVersion, componentCount: 2),
              let current = numericVersion(EffectPackageRules.appVersion, componentCount: 2) else {
            throw ManifestValidationError(message: "minAppVersion 必须为 MAJOR.MINOR，例如 1.0")
        }
        guard required.lexicographicallyPrecedes(current) || required == current else {
            throw ManifestValidationError(message: "此效果需要 HandVFX \(manifest.minAppVersion) 或更高版本")
        }
        guard manifest.entry == "effect.js" else {
            throw ManifestValidationError(message: "schema 1 的 entry 必须固定为 effect.js")
        }
        guard manifest.shader == "effect.metal" else {
            throw ManifestValidationError(message: "schema 1 的 shader 必须固定为 effect.metal")
        }
        guard manifest.preview == "preview.mp4" else {
            throw ManifestValidationError(message: "schema 1 的 preview 必须固定为 preview.mp4")
        }
        guard manifest.assets.count <= EffectPackageRules.maxAssets else {
            throw ManifestValidationError(message: "assets 数量超过上限 \(EffectPackageRules.maxAssets)")
        }
        var lowercased = Set<String>()
        for asset in manifest.assets {
            guard EffectPackageRules.isValidRelativeAssetPath(asset) else {
                throw ManifestValidationError(message: "assets 路径不合法：\(asset)")
            }
            guard EffectPackageRules.assetKind(for: asset) != nil else {
                throw ManifestValidationError(message: "不支持的资源类型：\(asset)")
            }
            let full = "assets/" + asset
            guard full.split(separator: "/").count <= 8 else {
                throw ManifestValidationError(message: "资源路径层级超过 8：\(asset)")
            }
            guard lowercased.insert(full.lowercased()).inserted else {
                throw ManifestValidationError(message: "assets 中存在大小写不敏感的重名路径：\(asset)")
            }
        }
        guard manifest.permissions.contains(.camera) else {
            throw ManifestValidationError(message: "permissions 至少需要包含 camera")
        }
        guard manifest.params.count <= EffectPackageRules.maxParams else {
            throw ManifestValidationError(message: "params 数量超过上限 \(EffectPackageRules.maxParams)")
        }
        var keys = Set<String>()
        for param in manifest.params {
            guard param.key.range(of: keyPattern, options: .regularExpression) != nil else {
                throw ManifestValidationError(message: "参数 key 不合法：\(param.key)")
            }
            guard keys.insert(param.key).inserted else {
                throw ManifestValidationError(message: "参数 key 重复：\(param.key)")
            }
            try validateText(param.label, field: "params.\(param.key).label", min: 1, max: 20)
            switch (param.type, param.defaultValue) {
            case (.float, .float(let value)):
                guard let low = param.min, let high = param.max, low.isFinite, high.isFinite, value.isFinite else {
                    throw ManifestValidationError(message: "参数 \(param.key) 的 min/max/default 必须为有限数字")
                }
                guard low < high, value >= low, value <= high else {
                    throw ManifestValidationError(message: "参数 \(param.key) 必须满足 min < default ≤ max")
                }
            case (.bool, .bool):
                if param.min != nil || param.max != nil {
                    throw ManifestValidationError(message: "bool 参数 \(param.key) 不得声明 min/max")
                }
            case (.color, .color(let hex)):
                guard hex.range(of: colorPattern, options: .regularExpression) != nil else {
                    throw ManifestValidationError(message: "颜色参数 \(param.key) 必须为 #RRGGBB 或 #RRGGBBAA")
                }
                if param.min != nil || param.max != nil {
                    throw ManifestValidationError(message: "color 参数 \(param.key) 不得声明 min/max")
                }
            default:
                throw ManifestValidationError(message: "参数 \(param.key) 的默认值与类型不一致")
            }
        }
    }

    private static func validateText(_ value: String, field: String, min: Int, max: Int) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count >= min, trimmed.count <= max else {
            throw ManifestValidationError(message: "\(field) 长度必须为 \(min)–\(max) 个字符且非空")
        }
    }

    private static func validateIdentifier(_ id: String) throws {
        guard id.count <= 120 else { throw ManifestValidationError(message: "id 过长") }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else {
            throw ManifestValidationError(message: "id 必须为至少两段的小写反向域名，例如 com.example.effect")
        }
        for part in parts {
            let s = String(part)
            guard s.range(of: "^[a-z][a-z0-9-]*[a-z0-9]$|^[a-z]$", options: .regularExpression) != nil else {
                throw ManifestValidationError(message: "id 段不合法：\(s)")
            }
        }
    }

    static func isSemanticVersion(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    static func numericVersion(_ value: String, componentCount: Int) -> [Int]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == componentCount else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard let number = Int(part) else { return nil }
            numbers.append(number)
        }
        return numbers
    }
}

// MARK: - Decoder that rejects unknown fields before Codable decoding

enum ManifestCodec {
    private static let requiredRootKeys: Set<String> = [
        "schema", "id", "name", "author", "version", "minAppVersion", "entry", "shader",
        "assets", "permissions", "params", "preview",
    ]
    private static let paramBaseKeys: Set<String> = ["key", "type", "default", "label"]

    static func decode(_ data: Data) throws -> EffectManifest {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ManifestValidationError(message: "manifest.json 不是合法的 JSON：\(error.localizedDescription)")
        }
        guard let root = object as? [String: Any] else {
            throw ManifestValidationError(message: "manifest.json 顶层必须是一个对象")
        }
        let unknownRoot = Set(root.keys).subtracting(requiredRootKeys)
        if let key = unknownRoot.sorted().first {
            throw ManifestValidationError(message: "manifest 含有未知字段：\(key)")
        }
        let missingRoot = requiredRootKeys.subtracting(Set(root.keys))
        if let key = missingRoot.sorted().first {
            throw ManifestValidationError(message: "manifest 缺少必填字段：\(key)")
        }
        guard let rawParams = root["params"] as? [Any] else {
            throw ManifestValidationError(message: "params 必须为数组")
        }
        for (index, raw) in rawParams.enumerated() {
            guard let param = raw as? [String: Any] else {
                throw ManifestValidationError(message: "params[\(index)] 必须为对象")
            }
            let type = param["type"] as? String
            var allowed = paramBaseKeys
            if type == "float" { allowed.formUnion(Set(["min", "max"])) }
            let unknown = Set(param.keys).subtracting(allowed)
            if let key = unknown.sorted().first {
                throw ManifestValidationError(message: "params[\(index)] 含有未知字段：\(key)")
            }
            let missing = allowed.subtracting(Set(param.keys))
            if let key = missing.sorted().first {
                throw ManifestValidationError(message: "params[\(index)] 缺少字段：\(key)")
            }
            if type == "float" {
                guard param["min"] is NSNumber, param["max"] is NSNumber else {
                    throw ManifestValidationError(message: "params[\(index)] 的 min/max 必须为数字")
                }
            }
        }
        let manifest: EffectManifest
        do {
            manifest = try JSONDecoder().decode(EffectManifest.self, from: data)
        } catch let error as DecodingError {
            throw ManifestValidationError(message: readableDecodingError(error))
        }
        try ManifestValidator.validate(manifest)
        return manifest
    }

    static func encode(_ manifest: EffectManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(manifest)
    }

    private static func readableDecodingError(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _):
            return "缺少字段或值：\(key.stringValue)"
        case .typeMismatch(_, let context):
            return "字段类型不正确：\(path(context.codingPath))"
        case .valueNotFound(_, let context):
            return "字段值缺失：\(path(context.codingPath))"
        case .dataCorrupted(let context):
            return context.debugDescription.isEmpty ? "manifest 数据格式不正确" : context.debugDescription
        @unknown default:
            return "manifest 无法解析"
        }
    }

    private static func path(_ codingPath: [CodingKey]) -> String {
        codingPath.map(\.stringValue).joined(separator: ".")
    }
}
