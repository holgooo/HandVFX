import Foundation
@preconcurrency import Photos

enum PhotoSaver {
    static func authorizationStatus() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .addOnly)
    }

    static func requestAddAuthorization() async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }

    static func saveVideo(at url: URL) async throws {
        var status = authorizationStatus()
        if status == .notDetermined {
            status = await requestAddAuthorization()
        }
        guard status == .authorized || status == .limited else {
            throw HandVFXError("无法写入相册", "相册“添加照片”权限未开启。成片已保存在 App 内，可在设置中允许后重试。")
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            } completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: HandVFXError(
                        "无法写入相册", error?.localizedDescription ?? "系统未完成相册写入，请稍后重试。"
                    ))
                }
            }
        }
    }
}
