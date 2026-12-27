import SwiftUI
import Foundation
import ARKit
import RealityKit

struct SplatARBackgroundView: UIViewRepresentable {
    let controller: SplatARLabController

    func makeUIView(context: Context) -> ARView {
        controller.arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

/// Combined ARKit + Vision + order-independent splat budget probe.
struct SplatARLabView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = SplatARLabController()

    var body: some View {
        ZStack {
            SplatARBackgroundView(controller: controller).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Spacer()
                panel
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let errorText = controller.errorText {
                Color.black.opacity(0.82).ignoresSafeArea()
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30)).foregroundStyle(.orange)
                    Text("联合探针无法运行").font(.headline).foregroundStyle(.white)
                    Text(errorText).font(.footnote).foregroundStyle(.white.opacity(0.84)).multilineTextAlignment(.center)
                    Button("返回") { dismiss() }.buttonStyle(.borderedProminent)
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
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.55), in: Circle())
                    .foregroundStyle(.white)
            }
            .accessibilityLabel("关闭联合探针")
            VStack(alignment: .leading, spacing: 2) {
                Text("3DGS × ARKit 联合探针")
                    .font(.system(size: 19, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("plane + Vision hand + splat postprocess")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
            }
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(controller.handVisible ? Color.green : Color.white.opacity(0.35))
                    .frame(width: 7, height: 7)
                Text("手").font(.system(size: 10, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10).frame(height: 28)
            .background(.black.opacity(0.48), in: Capsule())
        }
    }

    private var panel: some View {
        VStack(spacing: 9) {
            Picker("高斯数量", selection: $controller.selectedCount) {
                ForEach(SplatSample.supportedCounts, id: \.self) { count in
                    Text("\(count / 1000)k").tag(count)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Picker("高斯效果", selection: $controller.effectMode) {
                    ForEach(SplatAREffectMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                if controller.effectMode == .burst {
                    Button("重新释放") { controller.retriggerBurst() }
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Color.purple.opacity(0.55), in: Capsule())
                        .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Text("渲染分辨率")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
                Picker("渲染分辨率", selection: $controller.renderScale) {
                    Text("100%").tag(CGFloat(1.0))
                    Text("75%").tag(CGFloat(0.75))
                    Text("50%").tag(CGFloat(0.5))
                }
                .pickerStyle(.segmented)
            }

            HStack(spacing: 8) {
                Toggle("网格重建 + 遮挡（重配置）", isOn: $controller.heavyAREnabled)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.86))
                    .tint(.green)
                Spacer(minLength: 0)
            }
            Text("场景模式：\(controller.sceneModeText) · 切换会重置 AR 会话")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.62))

            HStack(spacing: 0) {
                metric(title: "AR帧率", value: String(format: "%.1f", controller.fps))
                divider
                metric(title: "整帧GPU", value: String(format: "%.1f ms", controller.gpuMilliseconds))
                divider
                metric(title: "手部", value: String(format: "%.2f", controller.handConfidence))
            }

            Text("overlay CPU \(String(format: "%.2f", controller.cpuMilliseconds)) ms · 渲染 \(controller.resolutionText) / 屏幕 \(controller.nativeResolutionText)")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.82))

            Text("联合探针：ARWorldTracking + 水平平面 + ARView 相机 + Vision 手部(30Hz) + 高斯叠加。重配置开启 meshWithClassification / occlusion / sceneDepth / personSegmentationWithDepth，可关闭与 build 32 对比。余烬模式为动态高斯原型（建议 20k–40k），非虚式·茈手势管线；未加 MLP/各向异性资产/现有特效。")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.13), lineWidth: 1))
    }

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 32)
    }

    private func metric(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.62))
            Text(value)
                .font(.system(size: 16, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
    }
}
