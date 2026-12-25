import UniformTypeIdentifiers

extension UTType {
    static let handVFXModelUSDZ = UTType(filenameExtension: "usdz") ?? .data
    static let handVFXModelOBJ = UTType(filenameExtension: "obj") ?? .data
    static let handVFXModelSTL = UTType(filenameExtension: "stl") ?? .data

    static var handVFXImportableModels: [UTType] {
        [.handVFXModelUSDZ, .handVFXModelOBJ, .handVFXModelSTL]
    }
}
