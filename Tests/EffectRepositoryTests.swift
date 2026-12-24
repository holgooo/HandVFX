import XCTest
@testable import HandVFX

final class EffectRepositoryTests: XCTestCase {
    @MainActor
    func testBuiltinsExportInspectAndDuplicateRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("handvfx-repo-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try EffectRepository(root: root, inMemory: true)
        try repository.bootstrapBuiltIns()
        let effects = try repository.fetchEffects()
        XCTAssertGreaterThanOrEqual(effects.count, 3)
        let hollow = try XCTUnwrap(effects.first(where: { $0.id == "com.handvfx.builtin.hollow-purple" }))
        XCTAssertEqual(hollow.manifest?.name, "虚式·茈")
        XCTAssertTrue(hollow.isBuiltIn)

        let exported = try repository.export(hollow)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.path))
        let inspected = try repository.inspectImport(url: exported, originalFileName: exported.lastPathComponent)
        XCTAssertEqual(inspected.manifest.id, hollow.id)
        XCTAssertEqual(inspected.manifest.name, "虚式·茈")
        XCTAssertEqual(inspected.manifest.assets, ["audio/boom.m4a"])
        repository.cancelImport(inspected)

        let copy = try repository.duplicate(hollow)
        XCTAssertNotEqual(copy.id, hollow.id)
        XCTAssertFalse(copy.isBuiltIn)
        XCTAssertTrue(copy.name.hasSuffix("副本"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: repository.packageURL(for: copy).appendingPathComponent("manifest.json").path))

        try repository.saveParamValues(["strength": .float(1.6)], for: hollow)
        XCTAssertEqual(hollow.savedParamValues["strength"], .float(1.6))
        let copyID = copy.id
        try repository.delete(copy)
        XCTAssertNil(try repository.fetchEffect(id: copyID))
    }
}
