import SwiftUI
import MetalKit

struct MetalPreviewView: UIViewRepresentable {
    let renderer: Renderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.delegate = renderer
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 60
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.framebufferOnly = true
        view.autoResizeDrawable = true
        view.clearColor = MTLClearColor(red: 0.025, green: 0.03, blue: 0.05, alpha: 1)
        renderer.previewView = view
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        uiView.delegate = renderer
        renderer.previewView = uiView
    }
}
