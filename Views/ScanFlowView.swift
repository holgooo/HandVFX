#if !targetEnvironment(simulator)
import SwiftUI
import RealityKit
import UIKit

struct ScanFlowView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var repository: ModelRepository
    let onFinish: (ModelAsset) -> Void

    @StateObject private var controller = ScanSessionController()
    @State private var pendingAsset: ModelAsset?
    @State private var heightCM: Double = 25
    @State private var imported = false
    @State private var errorText: String?
    @State private var showCancelConfirm = false

    init(repository: ModelRepository, onFinish: @escaping (ModelAsset) -> Void = { _ in }) {
        self.repository = repository
        self.onFinish = onFinish
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session = controller.session {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
            }

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 8)
                ScanGuideRings(
                    completedPasses: controller.completedPasses,
                    currentPassDone: controller.scanPassCompleted
                )
                .padding(.bottom, 8)
                if !controller.feedbackTexts.isEmpty {
                    feedbackBanner
                }
                Spacer(minLength: 8)
                bottomPanel
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if let pendingAsset {
                calibrationOverlay(for: pendingAsset)
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(true)
        .task { await controller.start() }
        .task(id: controller.outputURL) { await importScannedModelIfNeeded() }
        .onDisappear { controller.cancel() }
        .confirmationDialog("取消扫描？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
            Button("取消并删除本次采集", role: .destructive) {
                controller.cancel()
                dismiss()
            }
            Button("继续扫描", role: .cancel) {}
        } message: {
            Text("本次拍摄的照片、检查点和重建临时文件会被删除。")
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                showCancelConfirm = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel("取消扫描")

            VStack(alignment: .leading, spacing: 2) {
                Text("扫描小物件")
                    .font(.system(size: 18, weight: .heavy, design: .rounded))
                Text("Object Capture · 全程本机处理")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.72))
            }
            Spacer()
            if canChangeQuality {
                Picker("质量", selection: $controller.quality) {
                    ForEach(ScanQuality.allCases) { quality in
                        Text(quality.title).tag(quality)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 172)
            }
        }
        .padding(.top, 6)
        .padding(.horizontal, 4)
        .foregroundStyle(.white)
    }

    private var canChangeQuality: Bool {
        switch controller.stage {
        case .reconstructed:
            return false
        case .ready, .detecting, .capturing, .finishing, .reconstructing:
            return true
        case .idle, .failed:
            return true
        }
    }

    private var feedbackBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(controller.feedbackTexts, id: \.self) { text in
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.yellow)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            switch controller.stage {
            case .idle:
                ProgressView("准备扫描相机…").tint(.white).foregroundStyle(.white)
            case .ready:
                instruction("把物体放在光线均匀的桌面上，取下透明球、关闭闪烁灯串。点下一步让系统识别取景框。")
                primaryButton("开始识别物体") { _ = controller.beginDetection() }
            case .detecting:
                instruction("调整画面里的取景框，把整件摆件包进去，然后开始绕拍。")
                primaryButton("开始扫描") { controller.startCapturing() }
            case .capturing:
                instruction("手机会自动拍摄：沿低、中、高三个高度层慢慢绕 360°，约 20–60 张，保持物体不动。")
                Text("已拍摄 \(controller.shotCount) 张 · 已完成拍摄环 \(controller.completedPasses)/3")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                if controller.scanPassCompleted {
                    if controller.completedPasses < 3 {
                        primaryButton("换到下一高度层继续") { controller.beginNextPass() }
                    }
                    primaryButton("结束拍摄并开始重建", tint: .green) { controller.finish() }
                } else if controller.shotCount >= 10 {
                    secondaryButton("提前结束并重建") { controller.finish() }
                }
                Button {
                    controller.requestManualShot()
                } label: {
                    Label("手动补拍一张", systemImage: "camera.shutter.button")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(controller.canRequestManualShot ? .white : .white.opacity(0.4))
                .disabled(!controller.canRequestManualShot)
            case .finishing:
                ProgressView("正在封存采集数据…").tint(.white).foregroundStyle(.white)
            case .reconstructing:
                ProgressView(value: controller.reconstructionProgress)
                    .tint(.green)
                    .frame(maxWidth: 320)
                Text("端上重建中 \(Int(controller.reconstructionProgress * 100))%")
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                Text("正在本地生成 USDZ，不上传照片。请保持 App 在前台并避免手机过热。")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .multilineTextAlignment(.center)
            case .reconstructed:
                if pendingAsset == nil {
                    ProgressView(errorText == nil ? "正在导入模型库…" : "导入未完成")
                        .tint(.white).foregroundStyle(.white)
                    if let errorText {
                        Text(errorText)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                        secondaryButton("关闭") { dismiss() }
                    }
                } else {
                    ProgressView("正在生成缩略图…").tint(.white).foregroundStyle(.white)
                }
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                secondaryButton("返回模型库") { dismiss() }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial.opacity(0.92), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    private func instruction(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.86))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primaryButton(_ title: String, tint: Color = .blue, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(.white)
                .frame(maxWidth: 320)
                .frame(height: 48)
                .background(tint, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20).frame(height: 40)
                .background(.white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func calibrationOverlay(for asset: ModelAsset) -> some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                Label("最后一步：标定真实高度", systemImage: "ruler")
                    .font(.system(size: 21, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("扫描结果没有可信的真实尺寸。请测量摆件的实际高度，输入厘米数或拖滑杆；这只会写入模型元数据，不会改变 AR 里的展示大小。")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
                Slider(value: $heightCM, in: 10...100, step: 1).tint(.green)
                HStack(spacing: 10) {
                    Text("真实高度").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    Spacer()
                    Text(String(format: "%.0f cm", heightCM))
                        .font(.system(size: 28, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.green)
                }
                HStack(spacing: 10) {
                    secondaryButton("稍后在模型详情标定") {
                        onFinish(asset)
                        dismiss()
                    }
                    primaryButton("保存并完成") {
                        do {
                            try repository.updateRealHeight(asset, centimeters: heightCM)
                            onFinish(asset)
                            dismiss()
                        } catch {
                            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        }
                    }
                }
            }
            .padding(22)
            .background(Color(red: 0.08, green: 0.12, blue: 0.16), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 1))
            .padding(20)
        }
    }

    private func importScannedModelIfNeeded() async {
        guard !imported, let url = controller.outputURL else { return }
        imported = true
        errorText = nil
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let name = "扫描摆件 \(formatter.string(from: Date()))"
        do {
            let asset = try await repository.importModel(
                from: url, suggestedName: name, realHeightMeters: nil, source: .scanned
            )
            pendingAsset = asset
            heightCM = min(100, max(10, asset.realHeightMeters * 100))
            controller.cleanupWorkingDirectory()
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

private struct ScanGuideRings: View {
    let completedPasses: Int
    let currentPassDone: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                ring(diameter: 244, color: .white.opacity(0.22), progress: ringProgress(0))
                ring(diameter: 204, color: .blue.opacity(0.75), progress: ringProgress(1))
                ring(diameter: 164, color: .green.opacity(0.8), progress: ringProgress(2))
            }
            .frame(width: 258, height: 258)
            .allowsHitTesting(false)
            HStack(spacing: 14) {
                layerLabel("低", 0, .white)
                layerLabel("中", 1, .blue)
                layerLabel("高", 2, .green)
            }
            Text("以系统采集盘为准 · 绕物体 360°")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private func ring(diameter: CGFloat, color: Color, progress: Double) -> some View {
        ZStack {
            Circle().stroke(color.opacity(0.28), lineWidth: 4)
            Circle()
                .trim(from: 0, to: CGFloat(min(1, max(0.02, progress))))
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: diameter, height: diameter)
    }

    private func ringProgress(_ index: Int) -> Double {
        if index < completedPasses { return 1 }
        if index == completedPasses { return currentPassDone ? 1 : 0.34 }
        return 0.02
    }

    private func layerLabel(_ title: String, _ index: Int, _ color: Color) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(index == min(completedPasses, 2) ? .black : .white.opacity(0.65))
            .frame(width: 30, height: 22)
            .background(index == min(completedPasses, 2) ? color : Color.black.opacity(0.45), in: Capsule())
    }
}
#else
import SwiftUI

/// Simulator builds never enter Object Capture (the API is device-only).
struct ScanFlowView: View {
    @Environment(\.dismiss) private var dismiss
    let repository: ModelRepository
    let onFinish: (ModelAsset) -> Void

    init(repository: ModelRepository, onFinish: @escaping (ModelAsset) -> Void = { _ in }) {
        self.repository = repository
        self.onFinish = onFinish
    }

    var body: some View {
        Color.black.ignoresSafeArea()
            .overlay(
                VStack(spacing: 14) {
                    Image(systemName: "cube.transparent").font(.system(size: 44)).foregroundStyle(.cyan)
                    Text("Object Capture 需要带 LiDAR 的真机").foregroundStyle(.white)
                    Button("关闭") { dismiss() }.buttonStyle(.borderedProminent)
                }
            )
    }
}
#endif
