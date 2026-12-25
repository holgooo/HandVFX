import Foundation
@preconcurrency import JavaScriptCore

struct ScriptError: LocalizedError, Sendable, Equatable {
    enum Kind: String, Sendable {
        case syntax, runtime, setup, timeout, quota, unsupported
    }

    let kind: Kind
    let message: String
    var line: Int?
    var column: Int?

    var errorDescription: String? {
        if let line {
            if let column { return "第 \(line) 行第 \(column) 列：\(message)" }
            return "第 \(line) 行：\(message)"
        }
        return message
    }

    static func timeout(_ message: String) -> ScriptError {
        ScriptError(kind: .timeout, message: message)
    }
}

struct ScriptLoadResult: Sendable {
    let generation: UUID
    let commands: [ScriptCommand]
}

/// Runs effect.js inside an isolated JavaScriptCore context on a dedicated,
/// serial execution queue. Rendering never waits for script execution.
///
/// The 4 ms/50 ms budgets are enforced by a watchdog plus an after-return
/// elapsed check. JavaScriptCore has no public API for safe external
/// preemption of hostile infinite loops; a timed-out context is abandoned and
/// the app must replace the runtime. This is the known R-01 release gate.
final class ScriptRuntime: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.handvfx.script", qos: .userInteractive)
    private let lock = NSLock()
    private var activeContext: JSContext?
    private var activeGeneration: UUID?
    private var activeAssets: Set<String> = []

    private var inFlightToken: UUID?
    private var executingToken: UUID?
    private var faultedGenerations = Set<UUID>()
    private var activeLoadToken: UUID?
    private var timedOutLoadTokens = Set<UUID>()
    private var lastFrameTime: Double?

    var onCommands: (@Sendable ([ScriptCommand]) -> Void)?
    var onFault: (@Sendable (ScriptError) -> Void)?
    var onLoaded: (@Sendable (UUID, Result<ScriptLoadResult, ScriptError>) -> Void)?
    var onLoadTimeout: (@Sendable (UUID, ScriptError) -> Void)?

    static let frameBudgetSeconds = 0.004
    static let setupBudgetSeconds = 0.050
    static let maxUniformCommands = 32
    static let maxParticleCommands = 256
    static let maxSoundCommands = 4

    private static let allowedUniformKeys: Set<String> = [
        "strength", "color", "color2",
        "focusX", "focusY", "focusRadius", "focusIntensity",
        "focus2X", "focus2Y", "focus2Radius", "focus2Intensity",
        "dirX", "dirY", "progress", "active",
        "faceX", "faceY", "faceSize", "faceAngle",
        "post.bloom", "post.chromatic", "post.distortion", "post.jitter",
        "extra0", "extra1", "extra2", "extra3",
    ]

    // MARK: - Public API

    func load(generation: UUID, source: String, setupInput: ScriptFrameInput, allowedAssets: Set<String>) {
        let token = UUID()
        lock.lock()
        activeLoadToken = token
        timedOutLoadTokens.removeAll()
        lock.unlock()
        let delay = Self.setupBudgetSeconds
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            var fire = false
            self.lock.lock()
            if self.activeLoadToken == token, !self.timedOutLoadTokens.contains(token) {
                self.timedOutLoadTokens.insert(token)
                fire = true
            }
            self.lock.unlock()
            if fire {
                self.onLoadTimeout?(generation, ScriptError(kind: .timeout, message: "初始化超过 50ms 安全预算，候选脚本未启用"))
            }
        }
        queue.async { [weak self] in
            guard let self else { return }
            var liveContext: JSContext?
            let result: Result<[ScriptCommand], ScriptError>
            do {
                let prepared = try Self.makeContext(source: source)
                let setupCommands = try prepared.runSetup(
                    initialInput: setupInput, allowedAssets: allowedAssets
                )
                let firstFrameCommands = try prepared.callFunction(
                    "__hf_frame", json: setupInput, allowedAssets: allowedAssets
                )
                liveContext = prepared.context
                result = .success(setupCommands + firstFrameCommands)
            } catch {
                result = .failure((error as? ScriptError) ?? ScriptError(kind: .runtime, message: error.localizedDescription))
            }
            self.lock.lock()
            let timedOut = self.timedOutLoadTokens.contains(token)
            let stillCurrent = self.activeLoadToken == token
            if stillCurrent && !timedOut {
                self.activeLoadToken = nil
            }
            self.lock.unlock()
            guard stillCurrent, !timedOut else { return }
            switch result {
            case .success(let commands):
                self.lock.lock()
                self.activeContext = liveContext
                self.activeGeneration = generation
                self.activeAssets = allowedAssets
                self.faultedGenerations.remove(generation)
                self.lastFrameTime = nil
                self.lock.unlock()
                self.onLoaded?(generation, .success(ScriptLoadResult(generation: generation, commands: commands)))
            case .failure(let error):
                self.onLoaded?(generation, .failure(error))
            }
        }
    }

    func unload() {
        lock.lock()
        activeGeneration = nil
        activeContext = nil
        activeAssets = []
        inFlightToken = nil
        executingToken = nil
        activeLoadToken = nil
        lastFrameTime = nil
        lock.unlock()
    }

    func submit(frame: ScriptFrameInput, generation: UUID) {
        let token = UUID()
        lock.lock()
        guard activeGeneration == generation, !faultedGenerations.contains(generation), inFlightToken == nil else {
            lock.unlock()
            return
        }
        inFlightToken = token
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let context = self.activeContext
            let assets = self.activeAssets
            let stillActive = self.activeGeneration == generation
            self.lock.unlock()
            guard stillActive else {
                self.lock.lock()
                if self.inFlightToken == token { self.inFlightToken = nil }
                self.lock.unlock()
                return
            }
            let result = Self.runFrame(
                context: context, frame: frame, generation: generation,
                allowedAssets: assets,
                beforeExecution: { [weak self] in
                    self?.beginFrameExecution(generation: generation, token: token)
                },
                afterExecution: { [weak self] in
                    self?.endFrameExecution(token: token)
                }
            )
            self.lock.lock()
            if self.inFlightToken == token {
                self.inFlightToken = nil
            }
            let alreadyFaulted = self.faultedGenerations.contains(generation)
            let active = self.activeGeneration == generation
            if case .success = result, !alreadyFaulted, active {
                self.lock.unlock()
            } else if case .failure(let error) = result, !alreadyFaulted {
                self.faultedGenerations.insert(generation)
                self.lock.unlock()
                if active { self.onFault?(error) }
            } else {
                self.lock.unlock()
            }
            if case .success(let commands) = result, !alreadyFaulted, active {
                self.onCommands?(commands)
            }
        }
    }

    /// Synchronous syntax-only validation used during package inspection.
    static func validateSyntax(source: String) throws {
        guard let context = JSContext() else {
            throw ScriptError(kind: .unsupported, message: "无法创建 JavaScriptCore 上下文")
        }
        try evaluateLockdown(in: context)
        let user = try transformUserSource(source)
        _ = context.evaluateScript(user)
        if let exception = context.exception {
            throw scriptError(from: exception, kind: .syntax)
        }
        _ = context.evaluateScript(harness)
        if let exception = context.exception {
            throw scriptError(from: exception, kind: .syntax)
        }
        let check = context.objectForKeyedSubscript("__hf_check")?.call(withArguments: [])
        if check?.toBool() != true {
            throw ScriptError(kind: .syntax, message: "effect.js 必须导出同步函数 setup(ctx) 与 onFrame(ctx)")
        }
    }

    /// Runs a fresh candidate through syntax checks, setup and one empty frame
    /// before an editor save commits it to disk. The candidate is discarded.
    static func preflight(
        source: String, setupInput: ScriptFrameInput, allowedAssets: Set<String>
    ) async -> Result<[ScriptCommand], ScriptError> {
        await withCheckedContinuation { continuation in
            let gate = ScriptResumeGate(continuation)
            let runtime = ScriptRuntime()
            gate.retain(runtime)
            runtime.onLoaded = { _, result in
                switch result {
                case .success(let value): gate.finish(.success(value.commands))
                case .failure(let error): gate.finish(.failure(error))
                }
            }
            runtime.onLoadTimeout = { _, error in gate.finish(.failure(error)) }
            runtime.load(
                generation: UUID(), source: source, setupInput: setupInput, allowedAssets: allowedAssets
            )
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.30) {
                gate.finish(.failure(ScriptError(kind: .timeout, message: "候选脚本未在安全时间内完成校验")))
            }
        }
    }

    // MARK: - Worker helpers

    private func activeAssetsSnapshot() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return activeAssets
    }

    private func beginFrameExecution(generation: UUID, token: UUID) {
        lock.lock()
        let armed = executingToken == nil && inFlightToken == token &&
            activeGeneration == generation && !faultedGenerations.contains(generation)
        if armed { executingToken = token }
        lock.unlock()
        guard armed else { return }
        // Start the watchdog only when user JavaScript is actually executing,
        // not while the frame is queued or while host JSON is being processed.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + Self.frameBudgetSeconds) { [weak self] in
            self?.frameWatchdog(generation: generation, token: token)
        }
    }

    private func endFrameExecution(token: UUID) {
        lock.lock()
        if executingToken == token { executingToken = nil }
        lock.unlock()
    }

    private func frameWatchdog(generation: UUID, token: UUID) {
        lock.lock()
        let stillRunning = executingToken == token && activeGeneration == generation
        let already = faultedGenerations.contains(generation)
        if stillRunning, !already {
            faultedGenerations.insert(generation)
        }
        lock.unlock()
        if stillRunning, !already {
            onFault?(ScriptError(kind: .timeout, message: "onFrame 超过 4ms 安全预算，已丢弃结果"))
        }
    }

    private static func makeContext(source: String) throws -> PreparedContext {
        guard let context = JSContext() else {
            throw ScriptError(kind: .unsupported, message: "无法创建 JavaScriptCore 上下文")
        }
        try evaluateLockdown(in: context)
        let user = try transformUserSource(source)
        _ = context.evaluateScript(user)
        if let exception = context.exception {
            throw scriptError(from: exception, kind: .syntax)
        }
        _ = context.evaluateScript(harness)
        if let exception = context.exception {
            throw scriptError(from: exception, kind: .runtime)
        }
        return PreparedContext(context: context)
    }

    private static func runFrame(
        context: JSContext?, frame: ScriptFrameInput, generation: UUID, allowedAssets: Set<String>,
        beforeExecution: (() -> Void)? = nil, afterExecution: (() -> Void)? = nil
    ) -> Result<[ScriptCommand], ScriptError> {
        guard let context else {
            return .failure(ScriptError(kind: .runtime, message: "脚本上下文尚未加载"))
        }
        do {
            let prepared = PreparedContext(context: context)
            return .success(try prepared.callFunction(
                "__hf_frame", json: frame, allowedAssets: allowedAssets,
                beforeExecution: beforeExecution, afterExecution: afterExecution
            ))
        } catch {
            return .failure((error as? ScriptError) ?? ScriptError(kind: .runtime, message: error.localizedDescription))
        }
    }

    // MARK: - JS preparation

    private static let lockdown = """
    (function (root, functionPrototype) {
      var blocked = ['eval', 'Function', 'WebAssembly', 'fetch', 'XMLHttpRequest', 'WebSocket',
        'setTimeout', 'setInterval', 'setImmediate', 'requestAnimationFrame', 'clearTimeout',
        'clearInterval', 'Promise', 'require', 'module', 'exports', 'process', 'console'];
      for (var i = 0; i < blocked.length; i++) {
        try {
          Object.defineProperty(root, blocked[i], { value: undefined, writable: false, configurable: false });
        } catch (e) {}
      }
      try { functionPrototype.constructor = undefined; } catch (e) {}
    })(globalThis, Function.prototype);
    """

    private static let harness = """
    (function (root) {
      var queue = [];
      function makeCtx(json) {
        var ctx = JSON.parse(json);
        if (ctx.segmentation && ctx.segmentation.values) {
          ctx.segmentation.sample = function (x, y) {
            var cols = ctx.segmentation.columns | 0, rows = ctx.segmentation.rows | 0;
            if (cols <= 0 || rows <= 0) { return 0; }
            var ix = Math.max(0, Math.min(cols - 1, Math.floor(x * cols)));
            var iy = Math.max(0, Math.min(rows - 1, Math.floor(y * rows)));
            return ctx.segmentation.values[iy * cols + ix] || 0;
          };
        }
        if (ctx.depth && ctx.depth.values) {
          ctx.depth.sample = function (x, y) {
            var cols = ctx.depth.columns | 0, rows = ctx.depth.rows | 0;
            if (cols <= 0 || rows <= 0) { return null; }
            var ix = Math.max(0, Math.min(cols - 1, Math.floor(x * cols)));
            var iy = Math.max(0, Math.min(rows - 1, Math.floor(y * rows)));
            return ctx.depth.values[iy * cols + ix];
          };
        }
        ctx.setUniform = function (key, value) { queue.push({ op: 'uniform', key: key, value: value }); };
        ctx.spawnParticle = function (spec) { queue.push({ op: 'particle', spec: spec }); };
        ctx.playSound = function (path) { queue.push({ op: 'sound', path: path }); };
        return ctx;
      }
      var activeCtx = null;
      root.__hf_prepare = function (json) {
        queue.length = 0;
        activeCtx = makeCtx(json);
      };
      root.__hf_setup = function () {
        setup(activeCtx);
      };
      root.__hf_collect = function () {
        var output = JSON.stringify(queue);
        activeCtx = null;
        return output;
      };
      root.__hf_check = function () {
        return typeof setup === 'function' && typeof onFrame === 'function';
      };
      root.__hf_frame = function () {
        onFrame(activeCtx);
      };
    })(globalThis);
    """

    private static func evaluateLockdown(in context: JSContext) throws {
        _ = context.evaluateScript(lockdown)
        if let exception = context.exception {
            throw scriptError(from: exception, kind: .unsupported)
        }
    }

    private static func transformUserSource(_ source: String) throws -> String {
        let forbidden = "(?m)^[ \\t]*(?:import[ \\t]|export[ \\t]+default[ \\t]|export[ \\t]*\\{)"
        if source.range(of: forbidden, options: .regularExpression) != nil {
            throw ScriptError(kind: .syntax, message: "v1 不支持 import、export default 或 export 列表；请导出 setup 与 onFrame 函数")
        }
        let pattern = "(?m)^[ \\t]*export[ \\t]+(?=(?:async[ \\t]+)?function\\b|const\\b|let\\b|var\\b|class\\b)"
        let transformed = source.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        try rejectExplicitLoops(in: transformed)
        guard transformed.contains("function") else {
            throw ScriptError(kind: .syntax, message: "effect.js 未找到函数定义")
        }
        return transformed
    }

    /// v1 exposes a bounded, loop-free script subset. The parser below removes
    /// strings and comments before looking for while/for/do keywords, so normal
    /// text in comments or literals is not rejected. This closes the simplest
    /// hostile infinite loops at the language level; native Array callbacks and
    /// recursion are still covered by the wall-clock watchdog, not a hard kill.
    private static func rejectExplicitLoops(in source: String) throws {
        let chars = Array(source)
        var code = ""
        code.reserveCapacity(chars.count)
        var i = 0
        var state = 0 // 0 code, 1 single-quote string, 2 double-quote string, 3 line comment, 4 block comment
        while i < chars.count {
            let c = chars[i]
            if state == 0 {
                if c == "`" {
                    throw ScriptError(kind: .syntax, message: "v1 不支持模板字符串；请使用普通字符串与有界的 Array 回调")
                }
                if c == "/" , i + 1 < chars.count, chars[i + 1] == "/" {
                    state = 3; i += 2; code.append(" "); continue
                }
                if c == "/" , i + 1 < chars.count, chars[i + 1] == "*" {
                    state = 4; i += 2; code.append(" "); continue
                }
                if c == "\"" { state = 2; code.append(" "); i += 1; continue }
                if c == "'" { state = 1; code.append(" "); i += 1; continue }
                code.append(c)
                i += 1
                continue
            }
            if state == 3 {
                if c == "\n" { state = 0; code.append("\n") }
                i += 1
                continue
            }
            if state == 4 {
                if c == "*" , i + 1 < chars.count, chars[i + 1] == "/" {
                    state = 0; i += 2; code.append(" ")
                } else { i += 1 }
                continue
            }
            let quote: Character = state == 1 ? "'" : "\""
            if c == "\\" { i += 2; continue }
            if c == quote { state = 0; code.append(" ") }
            i += 1
        }
        if let range = code.range(of: "\\b(while|for|do)\\b", options: .regularExpression) {
            let keyword = String(code[range])
            throw ScriptError(
                kind: .syntax,
                message: "v1 为控制单帧预算不支持 \(keyword) 循环；请改用有界的 Array.from(...).forEach 等数组回调"
            )
        }
    }

    private static func scriptError(from exception: JSValue, kind: ScriptError.Kind) -> ScriptError {
        let message = exception.toString() ?? "JavaScript 错误"
        var line: Int?
        var column: Int?
        let rawLine = exception.objectForKeyedSubscript("line")?.toInt32() ?? 0
        let rawColumn = exception.objectForKeyedSubscript("column")?.toInt32() ?? 0
        if rawLine > 0 { line = Int(rawLine) }
        if rawColumn > 0 { column = Int(rawColumn) + 1 }
        return ScriptError(kind: kind, message: message, line: line, column: column)
    }

    // MARK: - Command validation

    private struct PreparedContext {
        let context: JSContext

        func runSetup(initialInput: ScriptFrameInput, allowedAssets: Set<String>) throws -> [ScriptCommand] {
            return try callFunction("__hf_setup", json: initialInput, allowedAssets: allowedAssets)
        }

        func callFunction(
            _ name: String, json: ScriptFrameInput, allowedAssets: Set<String>,
            beforeExecution: (() -> Void)? = nil, afterExecution: (() -> Void)? = nil
        ) throws -> [ScriptCommand] {
            guard let prepare = context.objectForKeyedSubscript("__hf_prepare"), !prepare.isUndefined,
                  let function = context.objectForKeyedSubscript(name), !function.isUndefined,
                  let collect = context.objectForKeyedSubscript("__hf_collect"), !collect.isUndefined else {
                throw ScriptError(kind: .syntax, message: "脚本入口缺失：\(name)")
            }
            let encoder = JSONEncoder()
            guard let jsonData = try? encoder.encode(json),
                  let jsonString = String(data: jsonData, encoding: .utf8) else {
                throw ScriptError(kind: .runtime, message: "无法编码帧数据")
            }
            context.exception = nil
            // JSON parsing and construction of ctx, plus collecting/validating
            // commands, are host/harness overhead outside the user onFrame
            // budget. Only the synchronous call of the user entry is measured.
            _ = prepare.call(withArguments: [jsonString])
            if let exception = context.exception {
                throw Self.map(exception)
            }
            context.exception = nil
            beforeExecution?()
            let start = DispatchTime.now().uptimeNanoseconds
            let value = function.call(withArguments: [])
            afterExecution?()
            if let exception = context.exception {
                throw Self.map(exception)
            }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
            if name == "__hf_setup", elapsed > ScriptRuntime.setupBudgetSeconds {
                throw ScriptError(kind: .timeout, message: "setup 超过 50ms 安全预算")
            }
            if name == "__hf_frame", elapsed > ScriptRuntime.frameBudgetSeconds {
                throw ScriptError(kind: .timeout, message: "onFrame 超过 4ms 安全预算，已丢弃结果")
            }
            _ = value
            guard let output = context.objectForKeyedSubscript("__hf_collect")?.call(withArguments: [])?.toString(),
                  let data = output.data(using: .utf8) else {
                throw ScriptError(kind: .runtime, message: "脚本没有返回命令队列")
            }
            do {
                let raw = try JSONDecoder().decode([RawEnvelope].self, from: data)
                return try ScriptRuntime.validateCommands(raw, allowedAssets: allowedAssets)
            } catch let error as ScriptError {
                throw error
            } catch {
                throw ScriptError(kind: .runtime, message: "脚本命令队列格式无效：\(error.localizedDescription)")
            }
        }

        private static func map(_ exception: JSValue) -> ScriptError {
            let message = exception.toString() ?? "JavaScript 运行时错误"
            let line = Int(exception.objectForKeyedSubscript("line")?.toInt32() ?? 0)
            let column = Int(exception.objectForKeyedSubscript("column")?.toInt32() ?? 0)
            return ScriptError(
                kind: .runtime, message: message,
                line: line > 0 ? line : nil, column: column >= 0 ? column + 1 : nil
            )
        }
    }

    private struct RawEnvelope: Decodable {
        let op: String
        let key: String?
        let value: RawScalar?
        let spec: RawParticle?
        let path: String?
    }

    private enum RawScalar: Decodable {
        case number(Double)
        case boolean(Bool)
        case string(String)
        case numbers([Double])

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let value = try? c.decode(Bool.self) { self = .boolean(value) }
            else if let value = try? c.decode(Double.self) { self = .number(value) }
            else if let value = try? c.decode(String.self) { self = .string(value) }
            else if let value = try? c.decode([Double].self) { self = .numbers(value) }
            else {
                throw DecodingError.typeMismatch(
                    RawScalar.self,
                    .init(codingPath: decoder.codingPath, debugDescription: "不支持的数值类型")
                )
            }
        }
    }

    private struct RawParticle: Decodable {
        let x: Double
        let y: Double
        let vx: Double
        let vy: Double
        let life: Double
        let size: Double
        let color: String
        let endColor: String?
        let texture: String?
    }

    private static func validateCommands(_ raw: [RawEnvelope], allowedAssets: Set<String>) throws -> [ScriptCommand] {
        var commands: [ScriptCommand] = []
        var uniformCount = 0
        var particleCount = 0
        var soundCount = 0

        for item in raw {
            switch item.op {
            case "uniform":
                uniformCount += 1
                guard uniformCount <= maxUniformCommands else {
                    throw ScriptError(kind: .quota, message: "setUniform 超过每帧 32 次上限")
                }
                guard let key = item.key, !key.isEmpty, key.utf8.count <= 64, allowedUniformKeys.contains(key) else {
                    throw ScriptError(kind: .unsupported, message: "不支持的 uniform 键：\(item.key ?? "nil")")
                }
                guard let rawValue = item.value else {
                    throw ScriptError(kind: .runtime, message: "uniform \(key) 缺少值")
                }
                let scalar: ScriptScalar
                switch rawValue {
                case .number(let number):
                    guard number.isFinite else { throw ScriptError(kind: .runtime, message: "uniform \(key) 不是有限数字") }
                    scalar = .number(number)
                case .boolean(let flag):
                    scalar = .boolean(flag)
                case .string(let hex):
                    guard key == "color" || key == "color2",
                          hex.range(of: "^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$", options: .regularExpression) != nil else {
                        throw ScriptError(kind: .runtime, message: "uniform \(key) 不是合法颜色")
                    }
                    scalar = .color(hex)
                case .numbers(let values):
                    guard key == "color" || key == "color2", (3...4).contains(values.count),
                          values.allSatisfy(\.isFinite) else {
                        throw ScriptError(kind: .runtime, message: "uniform \(key) 的数组值不合法")
                    }
                    scalar = .numbers(values)
                }
                commands.append(.setUniform(key: key, value: scalar))
            case "particle":
                particleCount += 1
                guard particleCount <= maxParticleCommands else {
                    throw ScriptError(kind: .quota, message: "spawnParticle 超过每帧 256 次上限")
                }
                guard let spec = item.spec else {
                    throw ScriptError(kind: .runtime, message: "spawnParticle 缺少参数")
                }
                guard spec.x.isFinite, spec.y.isFinite, spec.vx.isFinite, spec.vy.isFinite,
                      spec.life.isFinite, spec.size.isFinite, spec.life > 0, spec.life <= 10,
                      spec.size > 0, spec.size <= 0.5, abs(spec.x) <= 4, abs(spec.y) <= 4,
                      abs(spec.vx) <= 10, abs(spec.vy) <= 10 else {
                    throw ScriptError(kind: .runtime, message: "粒子参数越界或不是有限数字")
                }
                guard isValidColor(spec.color) else {
                    throw ScriptError(kind: .runtime, message: "粒子颜色不合法")
                }
                if let endColor = spec.endColor, !isValidColor(endColor) {
                    throw ScriptError(kind: .runtime, message: "粒子 endColor 不合法")
                }
                if let texture = spec.texture {
                    guard allowedAssets.contains(texture), EffectPackageRules.assetKind(for: texture) == .image else {
                        throw ScriptError(kind: .unsupported, message: "粒子纹理不在已声明图片资源中：\(texture)")
                    }
                }
                commands.append(.spawnParticle(ParticleSpec(
                    x: spec.x, y: spec.y, vx: spec.vx, vy: spec.vy, life: spec.life,
                    size: spec.size, color: spec.color.uppercased(),
                    endColor: spec.endColor?.uppercased(), texture: spec.texture
                )))
            case "sound":
                soundCount += 1
                guard soundCount <= maxSoundCommands else {
                    throw ScriptError(kind: .quota, message: "playSound 超过每帧 4 次上限")
                }
                guard let path = item.path, allowedAssets.contains(path),
                      EffectPackageRules.assetKind(for: path) == .audio else {
                    throw ScriptError(kind: .unsupported, message: "playSound 只能引用已声明的音频资源")
                }
                commands.append(.playSound(path: path))
            default:
                throw ScriptError(kind: .unsupported, message: "脚本提交了未知命令：\(item.op)")
            }
        }
        return commands
    }

    private static func isValidColor(_ value: String) -> Bool {
        value.range(of: "^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$", options: .regularExpression) != nil
    }
}

private final class ScriptResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result<[ScriptCommand], ScriptError>, Never>?
    private var retained: AnyObject?

    init(_ continuation: CheckedContinuation<Result<[ScriptCommand], ScriptError>, Never>) {
        self.continuation = continuation
    }

    func retain(_ object: AnyObject) {
        lock.lock()
        retained = object
        lock.unlock()
    }

    func finish(_ result: Result<[ScriptCommand], ScriptError>) {
        lock.lock()
        guard let continuation else {
            lock.unlock()
            return
        }
        self.continuation = nil
        retained = nil
        lock.unlock()
        continuation.resume(returning: result)
    }
}
