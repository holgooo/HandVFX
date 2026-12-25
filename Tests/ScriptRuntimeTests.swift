import XCTest
@testable import HandVFX

final class ScriptRuntimeTests: XCTestCase {
    func testPreflightRunsSetupAndFrameThroughTheRealHarness() async throws {
        let source = """
        export function setup(ctx) { ctx.setUniform("strength", 1); }
        export function onFrame(ctx) { ctx.setUniform("extra0", ctx.frame.width > 0 ? 1 : 0); }
        """
        // The 50ms safety budget is intentionally strict. On slow Intel CI
        // simulators the first JSCore context can be cold enough to exceed it
        // once; allow up to three fresh attempts, but never loosen the budget.
        var lastError: ScriptError?
        for _ in 0..<3 {
            let result = await ScriptRuntime.preflight(
                source: source, setupInput: .empty, allowedAssets: []
            )
            switch result {
            case .success(let commands):
                XCTAssertEqual(commands.count, 2, "setup and first onFrame commands should both be returned")
                return
            case .failure(let error):
                lastError = error
            }
        }
        XCTFail("valid script preflight failed after 3 attempts: \(lastError?.errorDescription ?? "unknown")")
    }

    func testValidLoopFreeScriptPassesStaticValidation() throws {
        let source = """
        export function setup(ctx) {
          // for while do are only words in this comment
          const label = "for while do";
          ctx.setUniform("strength", ctx.params.strength);
        }
        export function onFrame(ctx) {
          const values = [1, 2, 3];
          values.forEach(function (value) { ctx.setUniform("extra0", value); });
        }
        """
        XCTAssertNoThrow(try ScriptRuntime.validateSyntax(source: source))
    }

    func testExplicitInfiniteLoopIsRejectedBeforeRuntime() {
        let source = """
        export function setup(ctx) {}
        export function onFrame(ctx) { while (true) {} }
        """
        XCTAssertThrowsError(try ScriptRuntime.validateSyntax(source: source)) { error in
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("while") == true)
        }
    }

    func testForLoopAndTemplateLiteralAreRejected() {
        let forSource = """
        export function setup(ctx) { for (;;) {} }
        export function onFrame(ctx) {}
        """
        XCTAssertThrowsError(try ScriptRuntime.validateSyntax(source: forSource))
        let templateSource = "export function setup(ctx) { const x = `ok`; }\nexport function onFrame(ctx) {}"
        XCTAssertThrowsError(try ScriptRuntime.validateSyntax(source: templateSource)) { error in
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("模板") == true)
        }
    }
}
