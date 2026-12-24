import XCTest
@testable import HandVFX

final class ScriptRuntimeTests: XCTestCase {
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
