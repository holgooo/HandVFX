import XCTest
@testable import HandVFX

final class ManifestTests: XCTestCase {
    private func validJSON() -> String {
        """
        {
          "schema": 1,
          "id": "com.example.sample",
          "name": "示例",
          "author": "tester",
          "version": "1.0.0",
          "minAppVersion": "1.0",
          "entry": "effect.js",
          "shader": "effect.metal",
          "assets": [],
          "permissions": ["handPose", "camera"],
          "params": [
            {"key": "strength", "type": "float", "default": 1.0, "min": 0, "max": 2, "label": "Strength"},
            {"key": "color", "type": "color", "default": "#9B30FF", "label": "Color"},
            {"key": "glow", "type": "bool", "default": true, "label": "Glow"}
          ],
          "preview": "preview.mp4"
        }
        """
    }

    func testManifestDecodesAndNormalizesDefaultParameters() throws {
        let manifest = try ManifestCodec.decode(Data(validJSON().utf8))
        XCTAssertEqual(manifest.id, "com.example.sample")
        XCTAssertEqual(manifest.params.count, 3)
        XCTAssertEqual(manifest.permissions, [.handPose, .camera])
        XCTAssertEqual(manifest.params.first?.clamped(.float(9)) , .float(2))
        XCTAssertEqual(manifest.params.first?.clamped(.float(-1)) , .float(0))
        XCTAssertEqual(manifest.params[1].clamped(.color("#aabbcc")), .color("#AABBCC"))
        XCTAssertEqual(manifest.params[2].defaultValue, .bool(true))
    }

    func testUnknownTopLevelFieldIsRejected() {
        let json = validJSON().replacingOccurrences(
            of: "\"schema\": 1,", with: "\"schema\": 1, \"network\": true,"
        )
        XCTAssertThrowsError(try ManifestCodec.decode(Data(json.utf8))) { error in
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("network") == true)
        }
    }

    func testUnknownParameterFieldIsRejected() {
        let json = validJSON().replacingOccurrences(
            of: "\"min\": 0, \"max\": 2,", with: "\"min\": 0, \"max\": 2, \"file\": \"/tmp/x\","
        )
        XCTAssertThrowsError(try ManifestCodec.decode(Data(json.utf8)))
    }

    func testDuplicateParameterKeyIsRejected() {
        let json = validJSON().replacingOccurrences(of: "\"key\": \"color\"", with: "\"key\": \"strength\"")
        XCTAssertThrowsError(try ManifestCodec.decode(Data(json.utf8))) { error in
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("重复") == true)
        }
    }

    func testFloatDefaultOutsideRangeIsRejected() {
        let json = validJSON().replacingOccurrences(of: "\"default\": 1.0", with: "\"default\": 3.0")
        XCTAssertThrowsError(try ManifestCodec.decode(Data(json.utf8)))
    }

    func testInvalidColorsIdsAndPermissionsAreRejected() {
        XCTAssertThrowsError(try ManifestCodec.decode(Data(validJSON().replacingOccurrences(of: "#9B30FF", with: "purple").utf8)))
        XCTAssertThrowsError(try ManifestCodec.decode(Data(validJSON().replacingOccurrences(of: "com.example.sample", with: "com/example/sample").utf8)))
        XCTAssertThrowsError(try ManifestCodec.decode(Data(validJSON().replacingOccurrences(of: "[\"handPose\", \"camera\"]", with: "[\"handPose\"]").utf8)))
        XCTAssertThrowsError(try ManifestCodec.decode(Data(validJSON().replacingOccurrences(of: "\"handPose\", \"camera\"", with: "\"network\", \"camera\"").utf8)))
    }
}
