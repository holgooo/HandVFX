import XCTest
@testable import HandVFX

@MainActor
final class EffectRepositoryRecoveryTests: XCTestCase {
    func testCorruptSwiftDataStoreIsBackedUpAndRebuilt() throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("HandVFX-effect-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let storeURL = temp.appendingPathComponent("effects.store")
        try Data("not a sqlite database".utf8).write(to: storeURL)

        let repository = try EffectRepository(
            root: temp.appendingPathComponent("root", isDirectory: true),
            inMemory: false, bundle: .main, defaults: .standard, storeURL: storeURL
        )
        XCTAssertTrue(try repository.fetchEffects().isEmpty)

        let recovery = temp.appendingPathComponent("StoreRecovery", isDirectory: true)
        let recovered = try FileManager.default.contentsOfDirectory(atPath: recovery.path)
        XCTAssertTrue(recovered.contains { $0.contains("effects.store") })
    }
}
