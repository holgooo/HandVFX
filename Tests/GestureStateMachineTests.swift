import XCTest
@preconcurrency import JavaScriptCore
@testable import HandVFX

final class GestureStateMachineTests: XCTestCase {
    private var context: JSContext!
    private var frameFunction: JSValue!
    private var stateFunction: JSValue!

    override func setUpWithError() throws {
        let bundleURL = try XCTUnwrap(
            Bundle.main.url(forResource: "hollow-purple", withExtension: "fxpkg", subdirectory: "SampleEffects"),
            "The built-in sample packages must be copied as Resources/SampleEffects"
        )
        let reader = try ZipReader(data: try Data(contentsOf: bundleURL))
        let entry = try XCTUnwrap(reader.entries.first(where: { $0.name == "effect.js" }))
        let source = try XCTUnwrap(String(data: try reader.extract(entry), encoding: .utf8))
        XCTAssertNoThrow(try ScriptRuntime.validateSyntax(source: source))

        let stripped = source.replacingOccurrences(
            of: "(?m)^[ \\t]*export[ \\t]+(?=(?:async[ \\t]+)?function\\b)",
            with: "", options: .regularExpression
        )
        let harness = """
        ;globalThis.__tSetup = function (json) {
          var q = [];
          var ctx = JSON.parse(json);
          ctx.setUniform = function (k, v) { q.push({op: 'uniform', key: k, value: v}); };
          ctx.spawnParticle = function (s) { q.push({op: 'particle', spec: s}); };
          ctx.playSound = function (p) { q.push({op: 'sound', path: p}); };
          setup(ctx);
          return JSON.stringify(q);
        };
        globalThis.__tFrame = function (json) {
          var q = [];
          var ctx = JSON.parse(json);
          ctx.setUniform = function (k, v) { q.push({op: 'uniform', key: k, value: v}); };
          ctx.spawnParticle = function (s) { q.push({op: 'particle', spec: s}); };
          ctx.playSound = function (p) { q.push({op: 'sound', path: p}); };
          onFrame(ctx);
          return JSON.stringify(q);
        };
        globalThis.__tState = function () { return hpState; };
        """
        context = try XCTUnwrap(JSContext())
        context.exception = nil
        _ = context.evaluateScript(stripped + harness)
        if let exception = context.exception {
            XCTFail("Built-in script failed in JavaScriptCore: \(exception.toString() ?? "unknown")")
        }
        frameFunction = context.objectForKeyedSubscript("__tFrame")
        stateFunction = context.objectForKeyedSubscript("__tState")
    }

    private func hand(tipX: Double, tipY: Double, palmX: Double, palmY: Double) -> [String: Any] {
        var points: [[String: Any]] = (0..<21).map { _ in
            ["x": 0.5, "y": 0.5, "z": 0.0, "confidence": 0.9]
        }
        points[8] = ["x": tipX, "y": tipY, "z": 0.0, "confidence": 0.9]
        return [
            "id": 0, "handedness": "unknown", "confidence": 0.9,
            "palm": ["x": palmX, "y": palmY, "z": 0.0, "confidence": 0.9],
            "scale": 0.12, "points": points, "ageMs": 0.0,
        ]
    }

    private func gatheredHands() -> [[String: Any]] {
        [hand(tipX: 0.48, tipY: 0.50, palmX: 0.38, palmY: 0.50),
         hand(tipX: 0.52, tipY: 0.50, palmX: 0.62, palmY: 0.50)]
    }

    private func pushedHands(frame: Int) -> [[String: Any]] {
        let i = Double(frame)
        return [
            hand(tipX: 0.42 - i * 0.008, tipY: 0.45 - i * 0.010, palmX: 0.34 - i * 0.012, palmY: 0.47 - i * 0.010),
            hand(tipX: 0.58 + i * 0.008, tipY: 0.45 - i * 0.010, palmX: 0.66 + i * 0.012, palmY: 0.47 - i * 0.010),
        ]
    }

    private func json(time: Double, hands: [[String: Any]]) throws -> String {
        let object: [String: Any] = [
            "time": time, "dt": 1.0 / 60.0, "hands": hands,
            "params": ["strength": 1.0, "color": "#9B30FF", "glow": true],
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    private func setup(at time: Double = 0) throws {
        let setupFunction = try XCTUnwrap(context.objectForKeyedSubscript("__tSetup"))
        _ = setupFunction.call(withArguments: [try json(time: time, hands: [])])
        if let exception = context.exception { XCTFail(exception.toString() ?? "setup failed") }
    }

    @discardableResult
    private func frame(time: Double, hands: [[String: Any]]) throws -> (commands: [[String: Any]], state: Int) {
        context.exception = nil
        let result = try XCTUnwrap(frameFunction.call(withArguments: [try json(time: time, hands: hands)]))
        if let exception = context.exception { XCTFail(exception.toString() ?? "onFrame failed") }
        let data = try XCTUnwrap(result.toString()?.data(using: .utf8))
        let commands = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let state = Int(try XCTUnwrap(stateFunction.call(withArguments: [])).toInt32())
        return (commands, state)
    }

    private func soundCount(_ commands: [[String: Any]]) -> Int {
        commands.filter { ($0["op"] as? String) == "sound" }.count
    }

    func testGatherChargePushFiresOnceAndCooldownRequiresReset() throws {
        try setup()
        var time = 0.0
        let dt = 1.0 / 60.0
        var state = 0
        for _ in 0..<25 {
            time += dt
            state = try frame(time: time, hands: gatheredHands()).state
        }
        XCTAssertEqual(state, 2, "Holding the gather pose for 0.30s must enter CHARGING")
        var sounds = 0
        for i in 0..<8 {
            time += dt
            let result = try frame(time: time, hands: pushedHands(frame: i))
            sounds += soundCount(result.commands)
            state = result.state
        }
        XCTAssertEqual(sounds, 1, "One push must emit exactly one launch sound")
        XCTAssertEqual(state, 3, "Push during charging enters FIRING")
        for _ in 0..<100 {
            time += dt
            let result = try frame(time: time, hands: gatheredHands())
            XCTAssertEqual(soundCount(result.commands), 0)
            state = result.state
        }
        XCTAssertEqual(state, 4, "Holding hands together must stay in COOLDOWN and never auto-retrigger")
    }

    func testEarlyReleaseSingleHandAndSlowDriftNeverFire() throws {
        try setup()
        var time = 0.0
        let dt = 1.0 / 60.0
        var totalSounds = 0
        for _ in 0..<10 {
            time += dt
            totalSounds += soundCount(try frame(time: time, hands: gatheredHands()).commands)
        }
        for _ in 0..<20 {
            time += dt
            let separated = [
                hand(tipX: 0.25, tipY: 0.5, palmX: 0.2, palmY: 0.5),
                hand(tipX: 0.75, tipY: 0.5, palmX: 0.8, palmY: 0.5),
            ]
            totalSounds += soundCount(try frame(time: time, hands: separated).commands)
        }
        XCTAssertEqual(totalSounds, 0, "Releasing before 0.30s cannot fire")

        try setup()
        time = 0
        var states = Set<Int>()
        for _ in 0..<80 {
            time += dt
            let result = try frame(time: time, hands: [hand(tipX: 0.5, tipY: 0.5, palmX: 0.4, palmY: 0.5)])
            states.insert(result.state)
            totalSounds += soundCount(result.commands)
        }
        XCTAssertEqual(states, [0], "A single hand must remain IDLE")
        XCTAssertEqual(totalSounds, 0)
    }
}
