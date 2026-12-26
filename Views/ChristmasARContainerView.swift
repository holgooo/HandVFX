import SwiftUI
import Foundation
@preconcurrency import RealityKit

struct ChristmasARView: UIViewRepresentable {
    let controller: ChristmasARController

    func makeUIView(context: Context) -> ARView {
        controller.arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct ChristmasARContainerView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller: ChristmasARController
    @State private var copiedDiagnostics = false

    init(modelURL: URL, modelName: String) {
        _controller = StateObject(wrappedValue: ChristmasARController(modelURL: modelURL, modelName: modelName))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ChristmasARView(controller: controller).ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                HUD
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let errorText = controller.errorText {
                Color.black.opacity(0.78).ignoresSafeArea()
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 34)).foregroundStyle(.orange)
                    Text("AR 暂时不可用").font(.system(size: 20, weight: .heavy)).foregroundStyle(.white)
                    Text(errorText).font(.system(size: 13)).foregroundStyle(.white.opacity(0.82)).multilineTextAlignment(.center)
                    Button("返回相机") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(24)
            }
        }
        .preferredColorScheme(.dark)
        .task { controller.start() }
        .onDisappear { controller.stop() }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .accessibilityLabel("退出 AR")
            VStack(alignment: .leading, spacing: 2) {
                Text("圣诞树魔法")
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text(controller.modelName)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(controller.handVisible ? Color.green : Color.white.opacity(0.35))
                    .frame(width: 7, height: 7)
                Text("手").font(.system(size: 10, weight: .bold, design: .monospaced))
                Circle().fill(controller.planeVisible ? Color.green : Color.white.opacity(0.35))
                    .frame(width: 7, height: 7)
                Text("平面").font(.system(size: 10, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10).frame(height: 28)
            .background(.black.opacity(0.48), in: Capsule())
        }
    }

    private var HUD: some View {
        VStack(spacing: 10) {
            Text("\(phaseTitle) · \(controller.fps) fps\(controller.degradedMode ? " · 节能降级" : "")")
                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white.opacity(0.78))
                .textCase(.uppercase)
            HStack(spacing: 8) {
                Text(String(
                    format: "手部置信度 %.2f · %@",
                    controller.handConfidence,
                    controller.worldPointAvailable ? "3D 点已就绪" : "3D 点未就绪"
                ))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(controller.worldPointAvailable ? .green : .orange)
                Button {
                    controller.copyDiagnostics()
                    copiedDiagnostics = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copiedDiagnostics = false
                    }
                } label: {
                    Text(copiedDiagnostics ? "已复制" : "复制诊断")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            if controller.phase == .grow {
                ProgressView(value: min(1, max(0, controller.growDisplayProgress)))
                    .tint(.green)
                    .frame(maxWidth: 260)
            }
            Text(controller.hint)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if controller.phase == .done {
                Button {
                    controller.resetTapped()
                } label: {
                    Label(
                        controller.canReset ? "重新摆放圣诞树" : "3 秒后可重新摆放",
                        systemImage: "arrow.counterclockwise"
                    )
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 44)
                    .background(
                        (controller.canReset ? Color.green.opacity(0.75) : Color.white.opacity(0.16)),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(!controller.canReset)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.13), lineWidth: 1))
        .padding(.bottom, 4)
    }

    private var phaseTitle: String {
        switch controller.phase {
        case .idle: return "IDLE · 等待手"
        case .hold: return "HOLD · 托住小树"
        case .place: return "PLACE · 选择地面"
        case .grow: return "GROW · 正在长大"
        case .done: return "DONE · 世界已固定"
        }
    }
}
