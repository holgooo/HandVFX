import Foundation
import UIKit
import QuickLookThumbnailing

/// Offscreen first-frame thumbnail. Quick Look renders USDZ without attaching an
/// AR view; failures are non-fatal and the library shows a placeholder.
@MainActor
enum ModelThumbnailRenderer {
    static func renderPNG(for url: URL, size: CGSize = CGSize(width: 512, height: 512)) async -> Data? {
        await withCheckedContinuation { continuation in
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: size, scale: 2.0, representationTypes: .thumbnail
            )
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.uiImage.pngData())
            }
        }
    }
}
