import SwiftUI
import AVFoundation
import Photos

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showRestoreConfirm = false
    @State private var showDiagnostics = false
    @State private var showModelLibrary = false
    @State private var showSplatLab = false
    @State private var showSplatARLab = false
    @State private var showEnvironmentLab = false
    @State private var showFireworksLab = false

    var body: some View {
        ZStack {
            VFXBackdrop()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    permissionSection
                    reviewerSection
                    librarySection
                    modelSection
                    splatSection
                    diagnosticsSection
                    aboutSection
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .preferredColorScheme(.dark)
        .confirmationDialog("恢复所有内置效果？", isPresented: $showRestoreConfirm, titleVisibility: .visible) {
            Button("恢复内置效果", role: .destructive) { model.restoreBuiltIns() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("内置包、名称与参数会还原为初始状态；你创建或导入的副本不受影响。")
        }
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsView().environmentObject(model)
        }
        .fullScreenCover(isPresented: $showModelLibrary) {
            if let repository = model.modelRepository {
                ModelLibraryView(repository: repository)
                    .environmentObject(model)
            } else {
                Color.black.ignoresSafeArea()
                    .overlay(Text("本地 3D 模型库不可用").foregroundStyle(.white))
            }
        }
        .fullScreenCover(isPresented: $showSplatLab, onDismiss: {
            model.resumeCameraAfterExclusiveFeature()
        }) {
            SplatLabView()
        }
        .fullScreenCover(isPresented: $showSplatARLab, onDismiss: {
            model.resumeCameraAfterExclusiveFeature()
        }) {
            SplatARLabView()
        }
        .fullScreenCover(isPresented: $showEnvironmentLab, onDismiss: {
            model.resumeCameraAfterExclusiveFeature()
        }) {
            EnvironmentLightingLabView()
        }
        .fullScreenCover(isPresented: $showFireworksLab, onDismiss: {
            model.resumeCameraAfterExclusiveFeature()
        }) {
            FireworksLabView()
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                SectionEyebrow(text: "Settings & Privacy")
                Text("设置与隐私")
                    .font(.system(size: 29, weight: .heavy, design: .rounded))
                    .foregroundStyle(VFXTheme.textPrimary)
            }
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(VFXTheme.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .overlay(Circle().stroke(VFXTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭设置")
        }
    }

    private var permissionSection: some View {
        settingsCard(title: "权限", eyebrow: "Permissions") {
            permissionRow(
                icon: "camera.fill", title: "相机",
                detail: "用于实时取景与特效渲染；不采集或上传画面。",
                status: cameraStatusText, granted: model.cameraAccess == .authorized
            )
            divider
            permissionRow(
                icon: "mic.fill", title: "麦克风",
                detail: "仅在带声音录制前申请；拒绝时可选择静音录制。",
                status: microphoneStatusText, granted: model.microphoneAccess == .authorized
            )
            divider
            permissionRow(
                icon: "photo.badge.plus", title: "照片（仅添加）",
                detail: "仅把完成封装的成片添加到系统相册，不读取你的相册。",
                status: photoStatusText, granted: model.photoAccess == .authorized || model.photoAccess == .limited
            )
            Button {
                model.openSystemSettings()
            } label: {
                Label("在系统设置中管理权限", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .padding(.top, 3)
        }
    }

    private var cameraStatusText: String {
        switch model.cameraAccess {
        case .authorized: return "已允许"
        case .denied: return "已拒绝"
        case .restricted: return "受设备限制"
        case .notDetermined: return "尚未请求"
        @unknown default: return "未知"
        }
    }

    private var microphoneStatusText: String {
        switch model.microphoneAccess {
        case .authorized: return "已允许"
        case .denied: return "已拒绝，可静音录制"
        case .restricted: return "受设备限制，可静音录制"
        case .notDetermined: return "首次带声录制前请求"
        @unknown default: return "未知"
        }
    }

    private var photoStatusText: String {
        switch model.photoAccess {
        case .authorized: return "已允许添加"
        case .limited: return "仅允许添加"
        case .denied: return "已拒绝"
        case .restricted: return "受设备限制"
        case .notDetermined: return "首次保存时请求"
        @unknown default: return "未知"
        }
    }

    private func permissionRow(icon: String, title: String, detail: String, status: String, granted: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(granted ? VFXTheme.aqua : VFXTheme.textSecondary)
                .frame(width: 34, height: 34)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(VFXTheme.textPrimary)
                    Spacer()
                    Text(status)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(granted ? VFXTheme.aqua : VFXTheme.amber)
                        .multilineTextAlignment(.trailing)
                }
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(VFXTheme.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reviewerSection: some View {
        settingsCard(title: "审查模式", eyebrow: "Reviewer Mode") {
            Toggle(isOn: $model.reviewMode) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("仅内置特效")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(VFXTheme.textPrimary)
                    Text("开启后停止所有用户/导入脚本，隐藏导入、编辑与用户效果选择入口；数据保留，关闭即恢复。")
                        .font(.system(size: 12))
                        .foregroundStyle(VFXTheme.textSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(VFXTheme.aqua)
            .disabled(model.isRecording || model.isFinalizing)
            .accessibilityHint("供 App Review 与排障使用；只运行随 App 分发的内置效果")
            Text("此开关完全在本地生效，不依赖网络或审核员身份；不会绕过任何系统权限。")
                .font(.system(size: 11.5))
                .foregroundStyle(VFXTheme.textMuted)
                .lineSpacing(3)
        }
    }

    private var librarySection: some View {
        settingsCard(title: "本地数据", eyebrow: "On Device Only") {
            HStack(spacing: 10) {
                statTile(value: "\(model.effects.filter(\.isBuiltIn).count)", label: "内置效果")
                statTile(value: "\(model.effects.filter { !$0.isBuiltIn }.count)", label: "用户效果")
                statTile(value: "\(model.effects.filter { $0.enabled }.count)", label: "已启用")
            }
            Button {
                showRestoreConfirm = true
            } label: {
                Label("恢复内置效果", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .disabled(model.isRecording || model.isFinalizing)
            if let url = model.pendingRecordingURL {
                divider
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "video.badge.plus").foregroundStyle(VFXTheme.amber)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("有一段成片尚未写入相册").font(.system(size: 13, weight: .semibold)).foregroundStyle(VFXTheme.textPrimary)
                        Text(url.lastPathComponent).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(VFXTheme.textMuted).lineLimit(1)
                    }
                    Spacer()
                    Button("重试") { model.retryPendingRecording() }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(VFXTheme.amber)
                }
            }
        }
    }

    private var modelSection: some View {
        settingsCard(title: "3D 模型", eyebrow: "Model Library") {
            Text("管理本机 3D 模型：从“文件”导入 USDZ / OBJ / STL，查看面数与大小，重命名、复制、设为默认，并标定真实高度。模型只保存在本机。")
                .font(.system(size: 12))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showModelLibrary = true
            } label: {
                Label("打开 3D 模型库", systemImage: "cube.transparent")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .disabled(model.modelRepository == nil)
            if model.modelRepository == nil {
                Text("模型库初始化失败，请重启 App 或查看诊断日志。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }
        }
    }

    private var splatSection: some View {
        settingsCard(title: "3DGS 实时渲染验证", eyebrow: "Mobile Gaussian Probe") {
            Text("打开一个独立 Metal 探针：无排序、深度加权的顺序无关高斯合成，可切换 5k / 20k / 50k / 100k 个等向高斯。只用于测你这台 iPhone 的原生分辨率帧率与热稳定，不是完整的 Mobile-GS 质量实现。进入时会暂停二维特效相机。")
                .font(.system(size: 12))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if model.suspendCameraForExclusiveFeature() {
                    showSplatLab = true
                }
            } label: {
                Label("打开 3DGS 性能探针", systemImage: "circle.hexagongrid.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .disabled(model.isRecording || model.isPreparingRecording || model.isFinalizing)
            Button {
                if model.suspendCameraForExclusiveFeature() {
                    showSplatARLab = true
                }
            } label: {
                Label("打开 ARKit + Vision 联合探针", systemImage: "arkit")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .disabled(model.isRecording || model.isPreparingRecording || model.isFinalizing)
            Text("联合探针会让 ARKit 相机、水平平面、Vision 手部与高斯后处理同时运行，HUD 的整帧 GPU 时间包含 ARView 相机与高斯层。")
                .font(.system(size: 11))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if model.suspendCameraForExclusiveFeature() {
                    showEnvironmentLab = true
                }
            } label: {
                Label("打开环境扫描光照探针", systemImage: "light.max")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .disabled(model.isRecording || model.isPreparingRecording || model.isFinalizing)
            Text("第1步环境光验证：先扫描房间网格，再让一个世界空间里的点光源移动，用扫描法线/深度计算真实表面的漫反射与遮挡。")
                .font(.system(size: 11))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if model.suspendCameraForExclusiveFeature() {
                    showFireworksLab = true
                }
            } label: {
                Label("AR 烟花（先扫描环境）", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .disabled(model.isRecording || model.isPreparingRecording || model.isFinalizing)
            Text("扫描房间后拖动画面中的黄色地面落点，点击「烟花播放」释放喷泉烟花；烟花的光会动态照亮真实桌面/墙面并产生阴影与反射。")
                .font(.system(size: 11))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var aboutSection: some View {
        settingsCard(title: "隐私原则", eyebrow: "About HandVFX") {
            aboutLine(icon: "wifi.slash", text: "无账号、无广告、无分析 SDK、无后端；App 核心不需要网络。")
            aboutLine(icon: "internaldrive", text: "特效包、参数、草稿与待保存成片均保存在本机受控目录。")
            aboutLine(icon: "curlybraces.square", text: "effect.js 在 JavaScriptCore 中只接收纯数据并提交白名单命令，不能访问网络、文件或原生对象。")
            aboutLine(icon: "square.and.arrow.up", text: ".fxpkg 只通过系统分享面板或“文件”流转，App 不自建上传通道。")
            divider
            HStack {
                Text("HandVFX").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(VFXTheme.textSecondary)
                Spacer()
                Text(appVersionText).font(.system(size: 11, design: .monospaced)).foregroundStyle(VFXTheme.textMuted)
            }
        }
    }

    private var diagnosticsSection: some View {
        settingsCard(title: "诊断日志", eyebrow: "Local Diagnostics") {
            Text("记录相机、效果加载、脚本耗时、手势识别数量和录制事件，仅保存在本机。")
                .font(.system(size: 12))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showDiagnostics = true
            } label: {
                Label("查看本地诊断日志（\(model.diagnostics.count)）", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            divider
            Toggle("显示虚式·茈调试叠层", isOn: $model.hollowDebugOverlay)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VFXTheme.textPrimary)
                .tint(VFXTheme.aqua)
            Text("叠层显示 21 点骨架、状态、charge、指尖距离、速度和状态机+渲染耗时；仅调试时开启。")
                .font(.system(size: 11.5))
                .foregroundStyle(VFXTheme.textMuted)
            Button {
                model.forceHollowReleaseForDebug()
            } label: {
                Label("强制释放虚式·茈（调试）", systemImage: "bolt.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            .disabled(!model.isNativeHollowActive)
        }
    }

    private var appVersionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "v\(short) (\(build))"
    }

    private func settingsCard<Content: View>(title: String, eyebrow: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 3) {
                SectionEyebrow(text: eyebrow, color: VFXTheme.lavender)
                Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(VFXTheme.textPrimary)
            }
            content()
        }
        .padding(16)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private var divider: some View {
        Rectangle().fill(VFXTheme.hairline).frame(height: 1)
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundStyle(VFXTheme.textPrimary)
            Text(label).font(.system(size: 11)).foregroundStyle(VFXTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func aboutLine(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(VFXTheme.aqua).frame(width: 20)
            Text(text)
                .font(.system(size: 12.2))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
