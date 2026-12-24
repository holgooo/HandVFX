import XCTest
@testable import HandVFX

final class PackageTests: XCTestCase {
    private let manifestJSON = """
    {
      "schema": 1, "id": "com.example.archive-test", "name": "Archive Test", "author": "tester",
      "version": "1.0.0", "minAppVersion": "1.0", "entry": "effect.js", "shader": "effect.metal",
      "assets": [], "permissions": ["camera"], "params": [], "preview": "preview.mp4"
    }
    """
    private let js = "export function setup(ctx) {}\nexport function onFrame(ctx) {}\n"
    private let metal = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 position [[position]]; float2 uv; };
    vertex V fx_vertex(uint vid [[vertex_id]]) { V v; v.position = float4(0); v.uv = float2(0); return v; }
    fragment float4 fx_fragment(V in [[stage_in]]) { return float4(1); }
    """

    private func previewData() -> Data {
        Data([0, 0, 0, 0x18]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 24)
    }

    private func archive(manifest: String? = nil) throws -> Data {
        var writer = ZipWriter()
        try writer.addFile(path: "manifest.json", data: Data((manifest ?? manifestJSON).utf8))
        try writer.addFile(path: "effect.js", data: Data(js.utf8))
        try writer.addFile(path: "effect.metal", data: Data(metal.utf8))
        try writer.addFile(path: "preview.mp4", data: previewData())
        return try writer.finalize()
    }

    func testStoredZipRoundTripAndCRC() throws {
        var writer = ZipWriter()
        let expected = Data("hello 世界".utf8)
        try writer.addFile(path: "assets/audio/hello.m4a", data: expected)
        let bytes = try writer.finalize()
        let reader = try ZipReader(data: bytes)
        XCTAssertEqual(reader.entries.count, 1)
        XCTAssertEqual(reader.entries.first?.name, "assets/audio/hello.m4a")
        XCTAssertEqual(try reader.extract(reader.entries[0]), expected)
        XCTAssertEqual(CRC32.checksum(expected), 0xB22E_286E)
    }

    func testPackageInspectionAcceptsValidArchiveAndPreservesManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("handvfx-tests-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("archive.fxpkg")
        try archive().write(to: file)
        let service = EffectPackageService(stagingRoot: staging)
        let inspected = try service.inspect(url: file)
        XCTAssertEqual(inspected.manifest.id, "com.example.archive-test")
        XCTAssertTrue(FileManager.default.fileExists(atPath: inspected.stagingDirectory.appendingPathComponent("effect.js").path))
        service.discard(inspected)
    }

    func testPackageInspectionRejectsMissingDeclaredAsset() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("handvfx-tests-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let missingAssetManifest = manifestJSON.replacingOccurrences(of: "\"assets\": []", with: "\"assets\": [\"tex/missing.png\"]")
        let file = root.appendingPathComponent("bad.fxpkg")
        try archive(manifest: missingAssetManifest).write(to: file)
        let service = EffectPackageService(stagingRoot: staging)
        XCTAssertThrowsError(try service.inspect(url: file))
    }

    func testOversizedArchiveIsRejectedBeforeZIPParsing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("handvfx-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("huge.fxpkg")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(EffectPackageRules.maxArchiveBytes + 1))
        try handle.close()
        let service = EffectPackageService(stagingRoot: root.appendingPathComponent("staging"))
        XCTAssertThrowsError(try service.inspect(url: file)) { error in
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("20MB") == true)
        }
    }
}
