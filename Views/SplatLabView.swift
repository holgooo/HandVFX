import SwiftUI
import MetalKit

struct SplatMetalView: UIViewRepresentable {
    let controller: SplatLabController

    func makeUIView(context: Context) -> MTKView {
        controller.mtkView
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}

/// On-device probe for Mobile-GS-style order-independent Gaussian rendering.
/// It is deliberately small and self-contained: no imported model, no MLP,
/// no training. The only question it answers is: how fast can this iPhone
/// accumulate and composite N isotropic splats at native drawable resolution?
struct SplatLabView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = SplatLabController()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            SplatMetalView(controller: controller).ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer()
                panel
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if let errorText = controller.errorText {
                Color.black.opacity(0.84).ignoresSafeArea()
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 30)).foregroundStyle(.orange)
                    Text("3DGS 探针无法运行").font(.headline).foregroundStyle(.white)
                    Text(errorText).font(.footnote).foregroundStyle(.white.opacity(0.82)).multilineTextAlignment(.center)
                    Button("返回") { dismiss() }.buttonStyle(.borderedProminent)
                }
                .padding(24)
            }
        }
        .preferredColorScheme(.dark)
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
            .accessibilityLabel("关闭 3DGS 验证")
            VStack(alignment: .leading, spacing: 2) {
                Text("3DGS · Metal 验证")
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("Mobile-GS inspired · sort-free OIT probe")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
            }
            Spacer()
            Text("build \(bundleVersion)")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    private var panel: some View {
        VStack(spacing: 10) {
            Picker("高斯数量", selection: $controller.selectedCount) {
                ForEach(SplatSample.supportedCounts, id: \.self) { count in
                    Text("\(count / 1000)k").tag(count)
                }
            }
            .pickerStyle(.segmented)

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

            HStack(spacing: 0) {
                metric(title: "FPS", value: String(format: "%.1f", controller.fps))
                divider
                metric(title: "GPU", value: String(format: "%.1f ms", controller.gpuMilliseconds))
                divider
                metric(title: "CPU提交", value: String(format: "%.1f ms", controller.cpuMilliseconds))
            }

            Text("渲染 \(controller.resolutionText) / 屏幕 \(controller.nativeResolutionText) · 无排序")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.82))

            Text("简化探针：深度加权顺序无关累加（颜色/alpha + 透射率两个附件），自动环绕。没有 MLP 视角增强、SH 压缩、真实 3DGS 训练资产；用于对比 5k/20k/50k/100k 的原生帧率与热稳定，不代表 Mobile-GS 全量质量。")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(.black.opacity(0.64), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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

    private var bundleVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }
}
