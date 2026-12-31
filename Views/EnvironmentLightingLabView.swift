import SwiftUI
import ARKit
import RealityKit

struct EnvironmentLightingARView: UIViewRepresentable {
    let controller: EnvironmentLightingLabController
    func makeUIView(context: Context) -> ARView { controller.arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

/// Step-1 environment-light probe: scan the room with ARKit mesh, freeze a
/// snapshot, then move a point-light orb through it and add diffuse light on
/// the scanned surfaces while respecting mesh occlusion.
struct EnvironmentLightingLabView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = EnvironmentLightingLabController()
    @State private var controlsExpanded = true

    var body: some View {
        GeometryReader { geo in
            ZStack {
                EnvironmentLightingARView(controller: controller).ignoresSafeArea()
                if controller.isLightDemoActive {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    controller.beginOrbDrag()
                                    controller.dragOrb(translation: value.translation, viewSize: geo.size)
                                }
                                .onEnded { _ in controller.endOrbDrag() }
                        )
                }
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 8)
                    if controlsExpanded {
                        ScrollView {
                            panel
                        }
                        .scrollIndicators(.hidden)
                        .frame(maxHeight: geo.size.height * 0.62)
                    } else if controller.isLightDemoActive {
                        Text("控制面板已隐藏 · 点右上角按钮显示")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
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
        .onChange(of: controller.isLightDemoActive) { _, active in
            // The orb starts at the screen centre; hide the big control panel
            // automatically so it does not cover the light ball. The top-right
            // button brings the controls back.
            withAnimation(.easeInOut(duration: 0.2)) { controlsExpanded = !active }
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
                Text("环境光 · 实景漫反射")
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.75), radius: 4, x: 0, y: 1)
                Text("ARKit mesh + LiDAR depth · point light · specular + SSR")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
                    .shadow(color: .black.opacity(0.75), radius: 3, x: 0, y: 1)
            }
            Spacer()
            if controller.isLightDemoActive {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { controlsExpanded.toggle() }
                } label: {
                    Image(systemName: controlsExpanded ? "eye.slash" : "slider.horizontal.3")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.55), in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel(controlsExpanded ? "隐藏控制面板" : "显示控制面板")
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 10) {
            if controller.isLightDemoActive {
                HStack(spacing: 0) {
                    metric(title: "FPS", value: String(format: "%.1f", controller.fps))
                    divider
                    metric(title: "整帧 GPU", value: String(format: "%.1f ms", controller.gpuMilliseconds))
                    divider
                    metric(title: "环境三角面", value: "\(controller.meshTriangles)")
                }
                Text("固定从屏幕中央出发，拖动移动光球。光照用 LiDAR 深度覆盖整个画面，粗糙度/反射来自扫描网格分类；初始距离自动避让镜头中心表面。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("光球距离 \(String(format: "%.2f", controller.orbDistance))m")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.82))
                    Slider(value: $controller.orbDistance, in: 0.35...2.5)
                        .tint(.purple)
                }
                HStack(spacing: 8) {
                    Text("G-buffer 检查")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.82))
                    Picker("G-buffer 检查", selection: $controller.gbufferDebugMode) {
                        Text("正常").tag(0)
                        Text("深度").tag(1)
                        Text("法线").tag(2)
                        Text("材质").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .tint(.purple)
                }
                Toggle("镜面反射（GGX 高光 + 屏幕空间反射）", isOn: $controller.reflectionsEnabled)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .tint(.purple)
                if controller.reflectionsEnabled {
                    HStack(spacing: 8) {
                        Text("反射强度 \(String(format: "%.2f", controller.reflectionStrength))")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                        Slider(value: $controller.reflectionStrength, in: 0...2)
                            .tint(.purple)
                    }
                    HStack(spacing: 8) {
                        Text("粗糙度 ×\(String(format: "%.1f", controller.roughnessScale))")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                        Slider(value: $controller.roughnessScale, in: 0.3...2.0)
                            .tint(.purple)
                    }
                }
                HStack(spacing: 8) {
                    Button("光球回到屏幕中央") { controller.resetOrbToCenter() }
                        .buttonStyle(.bordered)
                    Button("重新扫描环境") { controller.restartScan() }
                        .buttonStyle(.borderedProminent)
                }
                Text("深度/法线调试优先显示 LiDAR 稠密数据（深度：近=黄橙、远=紫蓝；法线：视图空间 RGB；黑=无数据）；材质调试中未扫到分类的区域按默认粗糙度显示。粗糙度/F0 来自 ARKit 网格分类的估计（非实测 PBR）；反射仍为屏幕空间网格近似。")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("先缓慢移动手机绕房间扫 3–10 秒。ARKit 会建立网格；完成后点亮一个真实世界坐标里的光球。")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    metric(title: "网格锚点", value: "\(controller.meshAnchorCount)")
                    divider
                    metric(title: "环境三角面", value: "\(controller.meshTriangles)")
                }
                Button("完成扫描并点亮光球") { controller.captureEnvironmentAndStartLightDemo() }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.meshTriangles < 20)
                Text("首版光照仅用扫描网格法线与相机颜色近似 albedo；没有真实材质、反射/阴影贴图，也不包含 MLP/高斯层或虚式·茈手势。")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.70))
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
