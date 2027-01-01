import XCTest
import Foundation
@testable import HandVFX

@MainActor
final class ModelRepositoryTests: XCTestCase {
    private func makeTemporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandVFX-model-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func writeOBJ(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let obj = """
        o Tri
        v 0 0 0
        v 1 0 0
        v 0 1 0
        vt 0 0
        vt 1 0
        vt 0 1
        f 1/1 2/2 3/3
        """
        try obj.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testImportOBJConvertsToUSDZAndWritesManifest() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let inputs = root.appendingPathComponent("inputs", isDirectory: true)
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        let objURL = try writeOBJ("little-tree.obj", in: inputs)
        let repository = try ModelRepository(
            root: root.appendingPathComponent("library", isDirectory: true),
            inMemory: true, generateThumbnails: false
        )

        let asset = try await repository.importModel(
            from: objURL, suggestedName: "小圣诞树", realHeightMeters: 0.8
        )
        XCTAssertEqual(repository.assets.count, 1)
        XCTAssertEqual(asset.name, "小圣诞树")
        XCTAssertEqual(asset.source, .imported)
        XCTAssertEqual(asset.realHeightMeters, 0.8, accuracy: 0.0001)
        XCTAssertEqual(asset.triangleCount, 1)
        XCTAssertTrue(asset.isDefault)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: repository.modelURL(for: asset).path
        ))
        let manifestURL = repository.directoryURL(for: asset).appendingPathComponent("manifest.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(ModelManifest.self, from: Data(contentsOf: manifestURL))
        XCTAssertEqual(manifest.id, asset.id)
        XCTAssertEqual(manifest.name, "小圣诞树")
        XCTAssertEqual(manifest.realHeightMeters, 0.8, accuracy: 0.0001)
        XCTAssertNil(manifest.lods)
    }

    func testNameDeduplicationDuplicateRenameDefaultAndDelete() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let objURL = try writeOBJ("tree.obj", in: root)
        let repository = try ModelRepository(
            root: root.appendingPathComponent("library", isDirectory: true),
            inMemory: true, generateThumbnails: false
        )

        let first = try await repository.importModel(from: objURL, suggestedName: "圣诞树")
        let second = try await repository.importModel(from: objURL, suggestedName: "圣诞树")
        XCTAssertEqual(first.name, "圣诞树")
        XCTAssertEqual(second.name, "圣诞树 (2)")
        XCTAssertEqual(repository.assets.count, 2)

        let copy = try repository.duplicate(first)
        XCTAssertEqual(copy.name, "圣诞树 副本")
        XCTAssertEqual(repository.assets.count, 3)

        try repository.setDefault(second)
        XCTAssertEqual(repository.assets.filter(\.isDefault).map(\.id), [second.id])

        try repository.rename(copy, to: "我的新树")
        XCTAssertEqual(copy.name, "我的新树")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(
            ModelManifest.self,
            from: Data(contentsOf: repository.directoryURL(for: copy).appendingPathComponent("manifest.json"))
        )
        XCTAssertEqual(manifest.name, "我的新树")

        try repository.delete(second)
        XCTAssertEqual(repository.assets.count, 2)
        XCTAssertEqual(repository.assets.filter(\.isDefault).count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.directoryURL(for: second).path))

        try repository.updateRealHeight(first, centimeters: 35)
        XCTAssertEqual(first.realHeightMeters, 0.35, accuracy: 0.0001)
        XCTAssertFalse(first.needsHeightCalibration)
    }

    func testUnsupportedAndEmptyFilesAreRejectedAndStagingIsCleaned() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try ModelRepository(
            root: root.appendingPathComponent("library", isDirectory: true),
            inMemory: true, generateThumbnails: false
        )
        let txt = root.appendingPathComponent("notes.txt")
        try "hello".write(to: txt, atomically: true, encoding: .utf8)
        do {
            _ = try await repository.importModel(from: txt)
            XCTFail("Expected unsupported format")
        } catch {
            XCTAssertTrue(error is ModelImportFailure)
        }
        let empty = root.appendingPathComponent("empty.obj")
        FileManager.default.createFile(atPath: empty.path, contents: Data())
        do {
            _ = try await repository.importModel(from: empty)
            XCTFail("Expected empty file rejection")
        } catch {
            XCTAssertTrue(error is ModelImportFailure)
        }
        XCTAssertTrue(repository.assets.isEmpty)
        let stagingContents = (try? FileManager.default.contentsOfDirectory(
            at: repository.stagingDirectory, includingPropertiesForKeys: nil
        )) ?? []
        XCTAssertTrue(stagingContents.isEmpty)
    }

    func testReconcileRecoversMetadataFromManifests() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let objURL = try writeOBJ("tree.obj", in: root)
        let libraryRoot = root.appendingPathComponent("library", isDirectory: true)
        let repository = try ModelRepository(root: libraryRoot, inMemory: true, generateThumbnails: false)
        let asset = try await repository.importModel(from: objURL, suggestedName: "恢复测试", realHeightMeters: 0.5)

        // New in-memory metadata store backed by the same on-disk packages.
        let reopened = try ModelRepository(root: libraryRoot, inMemory: true, generateThumbnails: false)
        XCTAssertEqual(reopened.assets.count, 1)
        XCTAssertEqual(reopened.assets.first?.id, asset.id)
        XCTAssertEqual(reopened.assets.first?.name, "恢复测试")
        XCTAssertEqual(reopened.assets.first?.realHeightMeters ?? 0, 0.5, accuracy: 0.0001)
    }

    func testCorruptSwiftDataStoreIsBackedUpAndRebuilt() throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storeDirectory = root.appendingPathComponent("ModelStore", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let storeURL = storeDirectory.appendingPathComponent("model-assets.store")
        try Data("not a sqlite database".utf8).write(to: storeURL)

        let repository = try ModelRepository(root: root, inMemory: false, generateThumbnails: false)
        XCTAssertTrue(repository.assets.isEmpty)

        let recovery = storeDirectory.appendingPathComponent("Recovery", isDirectory: true)
        let recovered = try FileManager.default.contentsOfDirectory(atPath: recovery.path)
        XCTAssertTrue(recovered.contains { $0.contains("model-assets.store") })
    }
}
