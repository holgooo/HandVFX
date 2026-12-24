import SwiftUI
import UIKit
import AVFoundation

struct EffectThumbnailView: View {
    let url: URL?
    var cornerRadius: CGFloat = 18
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(colors: [VFXTheme.lavender.opacity(0.55), VFXTheme.aqua.opacity(0.25)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            image = await ThumbnailLoader.shared.thumbnail(for: url)?.image
        }
    }
}

struct SendableImage: @unchecked Sendable {
    let image: UIImage
}

final class ThumbnailLoader: @unchecked Sendable {
    static let shared = ThumbnailLoader()
    private let cache = NSCache<NSURL, UIImage>()

    func thumbnail(for url: URL) async -> SendableImage? {
        if let cached = cache.object(forKey: url as NSURL) { return SendableImage(image: cached) }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let asset = AVURLAsset(url: url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 960, height: 640)
                do {
                    let cgImage = try generator.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil)
                    let image = UIImage(cgImage: cgImage)
                    self.cache.setObject(image, forKey: url as NSURL)
                    continuation.resume(returning: SendableImage(image: image))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(VFXTheme.textPrimary)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(VFXTheme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
    }
}

struct SectionEyebrow: View {
    let text: String
    var color: Color = VFXTheme.aqua

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .tracking(1.1)
            .foregroundStyle(color)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(VFXTheme.lavender)
            Text(title).font(.system(size: 18, weight: .bold)).foregroundStyle(VFXTheme.textPrimary)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(VFXTheme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }
}
