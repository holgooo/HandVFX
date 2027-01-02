import SwiftUI
import ARKit
import RealityKit

struct FireworksARView: UIViewRepresentable {
    let controller: FireworksLabController
    func makeUIView(context: Context) -> ARView { controller.arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

/// Minimal AR fireworks screen: scan → drag the yellow ground marker → play →
/// optionally record (ReplayKit) and save to Photos. Statistics and verbose
/// explanatory panels are intentionally omitted.
struct FireworksLabView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = FireworksLabController()

    var body: some View {
        GeometryReader { _ in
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
                overlayControls
                if let errorText = controller.errorText {
                    Text(errorText)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal, 24)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 70)
                }
                if controller.isSavingRecording {
                    Text("正在保存录制…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.72), in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 70)
                }
                if let notice = controller.recordingNotice {
                    Text(notice)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.75), in: Capsule())
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 110)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { controller.start() }
        .onDisappear { controller.stop() }
    }

    @ViewBuilder
    private var overlayControls: some View {
        VStack(spacing: 0) {
            if !controller.isScreenRecording && !controller.isSavingRecording {
                topBar
            }
            Spacer(minLength: 8)
            if !controller.isScanComplete {
                scanBar
            } else if controller.isScreenRecording {
                recordingBar
            } else if !controller.isFireworkPlaying {
                idleBar
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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
            .disabled(controller.isScreenRecording || controller.isSavingRecording)
            Text("AR 烟花")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.75), radius: 4, x: 0, y: 1)
            Spacer()
            if controller.isScanComplete {
                Button { controller.restartScan() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.55), in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("重新扫描环境")
                .disabled(controller.isFireworkPlaying || controller.isSavingRecording)
                Button { controller.toggleScreenRecording() } label: {
                    Image(systemName: "record.circle")
                        .font(.system(size: 19, weight: .bold))
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.55), in: Circle())
                        .foregroundStyle(.red)
                }
                .accessibilityLabel("开始录制")
                .disabled(controller.isSavingRecording)
            }
        }
    }

    private var scanBar: some View {
        VStack(spacing: 10) {
            Text("缓慢移动手机扫描房间 3–10 秒")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            Button {
                controller.completeScan()
            } label: {
                Text("完成扫描").frame(maxWidth: 220)
            }
            .buttonStyle(.borderedProminent)
            .disabled(controller.meshTriangles < 20)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var idleBar: some View {
        VStack(spacing: 10) {
            Text("拖动画面中的黄点选择地面位置")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.80))
            Button {
                controller.playFireworks()
            } label: {
                Label("烟花播放", systemImage: "sparkles")
                    .font(.system(size: 16, weight: .bold))
                    .frame(maxWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.large)
            .disabled(!controller.hasLaunchPoint || controller.isSavingRecording)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var recordingBar: some View {
        VStack(spacing: 10) {
            if controller.isSavingRecording {
                Text("正在保存…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                if !controller.isFireworkPlaying {
                    Button {
                        controller.playFireworks()
                    } label: {
                        Label("烟花播放", systemImage: "sparkles")
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: 220)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(!controller.hasLaunchPoint)
                }
                Button {
                    controller.toggleScreenRecording()
                } label: {
                    Label("停止录制", systemImage: "stop.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: 220)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
