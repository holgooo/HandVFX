import SwiftUI
import ARKit
import RealityKit

struct FireworksARView: UIViewRepresentable {
    let controller: FireworksLabController
    func makeUIView(context: Context) -> ARView { controller.arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

/// AR fireworks lab: scan the room, drag a glowing ground point, then play a
/// fountain firework that lights the real environment (diffuse, specular,
/// dense-depth shadows and screen-space reflections).
struct FireworksLabView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = FireworksLabController()
    @State private var controlsVisible = true

    var body: some View {
        GeometryReader { geo in
            ZStack {
                FireworksARView(controller: controller).ignoresSafeArea()
                if controller.isScanComplete {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    controller.moveLaunchPoint(toViewPoint: value.location)
                                }
                        )
                }
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 8)
                    if controlsVisible {
                        bottomBar
                    } else if controller.isFireworkPlaying {
                        Text("烟花播放中 · 点右上角按钮显示控制")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(.bottom, 6)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                if let errorText = controller.errorText {
                    Text(errorText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 24)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 70)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { controller.start() }
        .onDisappear { controller.stop() }
        .onChange(of: controller.isFireworkPlaying) { _, playing in
            // Hide the control panel while the firework plays so the base,
            // ground glow and smoke plume are fully visible.
            withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = !playing }
        }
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
            VStack(alignment: .leading, spacing: 2) {
                Text("AR 烟花 · 喷泉")
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.75), radius: 4, x: 0, y: 1)
                Text("LiDAR depth · dynamic light · shadows · reflections")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
                    .shadow(color: .black.opacity(0.75), radius: 3, x: 0, y: 1)
            }
            Spacer()
            if controller.isScanComplete {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { controlsVisible.toggle() }
                } label: {
                    Image(systemName: controlsVisible ? "eye.slash" : "slider.horizontal.3")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.55), in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel(controlsVisible ? "隐藏控制面板" : "显示控制面板")
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if controller.isScanComplete {
                HStack(spacing: 0) {
                    metric(title: "FPS", value: String(format: "%.1f", controller.fps))
                    divider
                    metric(title: "整帧 GPU", value: String(format: "%.1f ms", controller.gpuMilliseconds))
                    divider
                    metric(title: "网格三角面", value: "\(controller.meshTriangles)")
                }
                Text(controller.isFireworkPlaying
                     ? "烟花播放中… 火星、烟雾与动态光正在照亮真实环境。"
                     : "在画面上拖动黄色落点，选择地面位置，然后点击「烟花播放」。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    controller.playFireworks()
                } label: {
                    Label(controller.isFireworkPlaying ? "烟花播放中…" : "烟花播放", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(controller.isFireworkPlaying || !controller.hasLaunchPoint)
                Button("重新扫描环境") { controller.restartScan() }
                    .buttonStyle(.bordered)
                Text("喷泉烟花：白色/金色火星柱 + 烟云；暖橙底部光、金色中段光、浅金顶光三盏动态光源，通过 LiDAR 深度在真实表面产生漫反射、GGX 高光、阴影与屏幕空间反射。")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("先缓慢移动手机绕房间扫 3–10 秒：ARKit 会建立墙面/地面网格与 LiDAR 深度，扫描完成后即可选择烟花落点。")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 0) {
                    metric(title: "网格锚点", value: "\(controller.meshAnchorCount)")
                    divider
                    metric(title: "环境三角面", value: "\(controller.meshTriangles)")
                }
                Button("完成扫描，选择烟花落点") { controller.completeScan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.meshTriangles < 20)
                Text("烟花为纯虚拟特效；光照/阴影/反射由设备的 ARKit 网格、LiDAR 深度与 Metal 后处理近似计算，不写入相机原片。")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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
