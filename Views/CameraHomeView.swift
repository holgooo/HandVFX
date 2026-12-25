import SwiftUI
import Foundation

struct CameraHomeView: View {
    @EnvironmentObject private var model: AppModel

    private var isLocked: Bool {
        model.isRecording || model.isPreparingRecording || model.isFinalizing || model.isSaving
    }

    var body: some View {
        ZStack {
            if let renderer = model.renderer {
                MetalPreviewView(renderer: renderer)
                    .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
                EmptyStateView(icon: "exclamationmark.triangle", title: "Metal 不可用", message: "此设备无法创建 Metal 渲染器。")
                    .padding(24)
            }

            VStack(spacing: 0) {
                LinearGradient(colors: [Color.black.opacity(0.72), Color.black.opacity(0.0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 190)
                    .overlay(alignment: .top) { topBar.padding(.top, 6) }
                Spacer(minLength: 0)
                LinearGradient(colors: [Color.black.opacity(0.0), Color.black.opacity(0.82), Color.black.opacity(0.95)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 390)
                    .overlay(alignment: .bottom) { bottomPanel }
            }
            .padding(.horizontal, 16)
            if model.hollowDebugOverlay, model.isNativeHollowActive {
                HollowPurpleDebugOverlay().environmentObject(model)
            }
        }
        .background(Color.black)
        .sheet(isPresented: $model.isLibraryPresented) {
            EffectLibraryView().environmentObject(model)
        }
        .sheet(isPresented: $model.isSettingsPresented) {
            SettingsView().environmentObject(model)
        }
        .sheet(isPresented: $model.isParamSheetPresented) {
            ParamPanelView().environmentObject(model)
        }
        .confirmationDialog("麦克风未授权", isPresented: $model.showMicrophonePrompt, titleVisibility: .visible) {
            Button("去系统设置") {
                model.showMicrophonePrompt = false
                model.openSystemSettings()
            }
            Button("静音录制") { model.recordSilently() }
            Button("取消", role: .cancel) { model.showMicrophonePrompt = false }
        } message: {
            Text("没有麦克风权限时，成片将不包含现场声音。可以到设置允许麦克风，或选择静音录制。")
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("HANDVFX")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(1.8)
                    .foregroundStyle(VFXTheme.textPrimary.opacity(0.88))
                HStack(spacing: 6) {
                    Circle().fill(model.activeEffect == nil ? Color.white.opacity(0.55) : VFXTheme.aqua).frame(width: 5, height: 5)
                    Text(model.activeEffect?.name ?? "原始相机")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(VFXTheme.textPrimary)
                        .lineLimit(1)
                }
            }
            Spacer()
            topButton(icon: "tree.fill", label: "AR 圣诞树") {
                guard let repository = model.modelRepository, let asset = repository.defaultAsset,
                      FileManager.default.fileExists(atPath: repository.modelURL(for: asset).path) else {
                    model.showToast("请先在 设置 → 3D 模型 导入并设置默认模型")
                    return
                }
                if model.suspendCameraForExclusiveFeature() {
                    model.isChristmasARPresented = true
                }
            }
            topButton(icon: "rectangle.grid.2x2.fill", label: "特效库") { model.isLibraryPresented = true }
            topButton(icon: "arrow.triangle.2.circlepath.camera.fill", label: "切换前后置") { model.switchCamera() }
            topButton(icon: "slider.horizontal.3", label: "设置") { model.isSettingsPresented = true }
        }
    }

    private func topButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(VFXTheme.textPrimary)
                .frame(width: 42, height: 42)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(VFXTheme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .opacity(isLocked ? 0.38 : 1)
        .accessibilityLabel(label)
    }

    private var bottomPanel: some View {
        VStack(spacing: 11) {
            if let message = model.cameraMessage {
                compactNotice(icon: "exclamationmark.triangle.fill", text: message, color: VFXTheme.rose) {
                    Button("重试") { model.retryCamera() }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(VFXTheme.rose)
                }
            }
            if model.runtimeStatus == .loading {
                compactNotice(icon: "sparkles", text: "正在加载特效…", color: VFXTheme.lavender, trailing: { ProgressView().tint(VFXTheme.lavender).scaleEffect(0.75) })
            } else if case .failed(let message) = model.runtimeStatus {
                compactNotice(icon: "exclamationmark.triangle.fill", text: message, color: VFXTheme.rose, trailing: { EmptyView() })
            } else if let notice = model.runtimeNotice {
                compactNotice(icon: "info.circle.fill", text: notice, color: VFXTheme.amber, trailing: { EmptyView() })
            }

            if model.isRecording || model.isFinalizing {
                recordingStatus
            }

            effectStrip

            HStack(spacing: 12) {
                if model.activeManifest?.params.isEmpty == false {
                    Button {
                        model.isParamSheetPresented = true
                    } label: {
                        Label("调参", systemImage: "slider.horizontal.3")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VFXTheme.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 38)
                            .background(Color.white.opacity(0.09), in: Capsule())
                            .overlay(Capsule().stroke(VFXTheme.hairline, lineWidth: 1))
                    }
                    .disabled(isLocked)
                    .opacity(isLocked ? 0.35 : 1)
                    .accessibilityLabel("打开参数面板")
                }
                Spacer()
                Text(model.orientation.localizedTitle)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(VFXTheme.textMuted)
                formatMenu
            }

            recordRow
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 8)
    }

    private func compactNotice<Trailing: View>(icon: String, text: String, color: Color, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
            Text(text).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
            Spacer(minLength: 4)
            trailing()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.34), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(color.opacity(0.25), lineWidth: 1))
    }

    private var recordingStatus: some View {
        HStack(spacing: 9) {
            Circle()
                .fill(VFXTheme.rose)
                .frame(width: 9, height: 9)
                .shadow(color: VFXTheme.rose.opacity(0.8), radius: 6)
            Text(model.isFinalizing ? "正在封装成片…" : formattedTime(model.recordingElapsed))
                .font(.system(size: 17, weight: .bold, design: .monospaced))
                .foregroundStyle(VFXTheme.textPrimary)
            Text(model.recordingIsSilent ? "静音录制" : "带麦克风声音")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(model.recordingIsSilent ? VFXTheme.amber : VFXTheme.textSecondary)
            Spacer()
            Text("\(model.format.shortTitle) · \(model.facing.title)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(VFXTheme.textMuted)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VFXTheme.rose.opacity(0.25), lineWidth: 1))
    }

    private func formattedTime(_ seconds: TimeInterval) -> String {
        let total = max(0, seconds)
        let minutes = Int(total) / 60
        let secs = Int(total) % 60
        let tenths = Int((total - floor(total)) * 10)
        return String(format: "%02d:%02d.%d", minutes, secs, tenths)
    }

    private var effectStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 11) {
                RawCameraChip(isSelected: model.selectedEffectID == nil) {
                    guard !isLocked else { return }
                    model.selectEffect(nil)
                }
                ForEach(model.visibleEffects, id: \.id) { effect in
                    EffectChip(
                        effect: effect,
                        previewURL: model.repository?.previewURL(for: effect),
                        isSelected: effect.id == model.selectedEffectID,
                        isDisabled: isLocked
                    ) {
                        guard !isLocked else { return }
                        model.selectEffect(effect.id)
                    }
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 2)
        }
        .frame(height: 112)
    }

    private var formatMenu: some View {
        Menu {
            ForEach(model.availableFormats) { option in
                Button {
                    model.setFormat(option)
                } label: {
                    if option == model.format {
                        Label(option.shortTitle, systemImage: "checkmark")
                    } else {
                        Text(option.shortTitle)
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "4k.tv.fill")
                Text(model.format.shortTitle)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(VFXTheme.textPrimary)
            .padding(.horizontal, 13)
            .frame(height: 38)
            .background(Color.white.opacity(0.09), in: Capsule())
            .overlay(Capsule().stroke(VFXTheme.hairline, lineWidth: 1))
        }
        .disabled(isLocked)
        .opacity(isLocked ? 0.45 : 1)
        .accessibilityLabel("录制分辨率与帧率，当前 \(model.format.shortTitle)")
    }

    private var recordRow: some View {
        ZStack {
            HStack {
                if model.pendingRecordingURL != nil && !model.isSaving {
                    Button {
                        model.retryPendingRecording()
                    } label: {
                        Label("待保存", systemImage: "arrow.up.to.line.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(VFXTheme.amber)
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .background(VFXTheme.amber.opacity(0.12), in: Capsule())
                    }
                    .accessibilityLabel("有视频尚未保存到相册，点击重试")
                }
                Spacer()
                Image(systemName: model.microphoneAccess == .authorized ? "mic.fill" : "mic.slash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.microphoneAccess == .authorized ? VFXTheme.aqua : VFXTheme.textMuted)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.07), in: Circle())
                    .accessibilityLabel(model.microphoneAccess == .authorized ? "麦克风已授权" : "麦克风未授权")
            }
            Button {
                model.handleRecordButton()
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.92), lineWidth: 4)
                        .frame(width: 82, height: 82)
                    if model.isPreparingRecording || model.isFinalizing || model.isSaving {
                        Circle().fill(Color.white.opacity(0.14)).frame(width: 66, height: 66)
                        ProgressView().tint(.white)
                    } else if model.isRecording {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: [VFXTheme.rose, Color(hex: "#FF3D68")], startPoint: .top, endPoint: .bottom))
                            .frame(width: 30, height: 30)
                    } else {
                        Circle()
                            .fill(LinearGradient(colors: [Color(hex: "#FF8FA6"), Color(hex: "#FF3D68")], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 66, height: 66)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(model.isPreparingRecording || model.isFinalizing || model.isSaving)
            .accessibilityLabel(model.isRecording ? "停止录制" : "开始录制")
            .accessibilityHint(model.isRecording ? "停止后会封装并写入系统相册" : "使用当前预览特效录制视频")
        }
        .frame(height: 88)
    }
}

private struct RawCameraChip: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    LinearGradient(colors: [Color(hex: "#1A223A"), Color(hex: "#0C1020")], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "camera.aperture").font(.system(size: 24, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                }
                .frame(width: 128, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(isSelected ? VFXTheme.aqua : VFXTheme.hairline, lineWidth: isSelected ? 2 : 1))
                Text("原始相机").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(isSelected ? VFXTheme.textPrimary : VFXTheme.textSecondary)
            }
            .frame(width: 128, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("原始相机，不叠加特效")
    }
}

private struct EffectChip: View {
    let effect: InstalledEffect
    let previewURL: URL?
    let isSelected: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topLeading) {
                    EffectThumbnailView(url: previewURL, cornerRadius: 15)
                        .frame(width: 128, height: 72)
                    Text(effect.isBuiltIn ? "内置" : "用户")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.46), in: Capsule())
                        .padding(7)
                }
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(isSelected ? VFXTheme.aqua : VFXTheme.hairline, lineWidth: isSelected ? 2 : 1))
                Text(effect.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isSelected ? VFXTheme.textPrimary : VFXTheme.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: 128, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1)
        .accessibilityLabel("\(effect.name)，\(isSelected ? "当前已选" : "点击使用")")
    }
}
