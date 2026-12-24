import Foundation
import Metal

struct ShaderCompileError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

enum MetalShaderCompiler {
    static func makeLibrary(source: String, device: MTLDevice) throws -> MTLLibrary {
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            guard library.makeFunction(name: "fx_vertex") != nil,
                  library.makeFunction(name: "fx_fragment") != nil else {
                throw ShaderCompileError(message: "effect.metal 必须定义 fx_vertex 与 fx_fragment")
            }
            return library
        } catch let error as ShaderCompileError {
            throw error
        } catch {
            throw ShaderCompileError(message: readableMetalError(error))
        }
    }

    /// Compiles and checks entry points without creating a render pipeline.
    static func validateSource(_ source: String) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw ShaderCompileError(message: "当前设备没有可用的 Metal 设备")
        }
        _ = try makeLibrary(source: source, device: device)
    }

    private static func readableMetalError(_ error: Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "Metal 编译失败" : text
    }
}
