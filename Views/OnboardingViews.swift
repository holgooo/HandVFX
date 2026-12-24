import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            VFXBackdrop()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Circle().fill(VFXTheme.lavender).frame(width: 10, height: 10)
                    Text("HANDVFX").font(.system(size: 15, weight: .bold, design: .monospaced)).tracking(1.8).foregroundStyle(VFXTheme.textPrimary)
                    Spacer()
                    Text("v1.0").font(.system(size: 12, design: .monospaced)).foregroundStyle(VFXTheme.textMuted)
                }
                .padding(.top, 18)

                Spacer(minLength: 30)
                ZStack {
                    Circle().stroke(VFXTheme.lavender.opacity(0.28), lineWidth: 1).frame(width: 188, height: 188)
                    Circle().stroke(VFXTheme.aqua.opacity(0.55), lineWidth: 2).frame(width: 138, height: 138)
                    Circle().fill(
                        RadialGradient(colors: [.white, VFXTheme.violet.opacity(0.9), VFXTheme.lavender.opacity(0.2)], center: .center, startRadius: 4, endRadius: 66)
                    )
                    .frame(width: 92, height: 92)
                    .blur(radius: 0.4)
                    Image(systemName: "viewfinder").font(.system(size: 30, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 34)

                Text("把手势\n写成光")
                    .font(.system(size: 55, weight: .heavy, design: .rounded))
                    .tracking(-1.6)
                    .foregroundStyle(VFXTheme.textPrimary)
                    .lineSpacing(-2)
                Text("iOS 可编程特效相机")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(VFXTheme.aqua)
                    .padding(.top, 16)
                Text("用代码定义实时特效，在取景框里直接看见结果；把每次拍摄录成带声音的成片，把每个特效装进可分享的 .fxpkg。")
                    .font(.system(size: 15))
                    .foregroundStyle(VFXTheme.textSecondary)
                    .lineSpacing(5)
                    .padding(.top, 14)

                VStack(alignment: .leading, spacing: 13) {
                    feature(icon: "hand.raised.fingers.spread", title: "手势驱动", detail: "双手聚拢、蓄力、推出，触发飞行特效")
                    feature(icon: "cube.transparent", title: "Metal 实时渲染", detail: "粒子、后处理与内嵌 JavaScriptCore 效果脚本")
                    feature(icon: "lock.shield", title: "本地处理", detail: "无账号、无后端、不采集或上传用户数据")
                }
                .padding(.top, 26)

                Spacer(minLength: 20)
                Button {
                    model.requestCameraAccess()
                } label: {
                    Label("允许相机并开始", systemImage: "camera.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VFXCapsuleButtonStyle(filled: true, tint: VFXTheme.lavender))
                .accessibilityHint("下次系统会询问是否允许访问相机")
                Text("相机仅用于实时取景与特效；麦克风与相册添加权限会在需要时单独申请。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(VFXTheme.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 28)
        }
    }

    private func feature(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(VFXTheme.lavender)
                .frame(width: 36, height: 36)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(VFXTheme.textPrimary)
                Text(detail).font(.system(size: 12.5)).foregroundStyle(VFXTheme.textSecondary)
            }
        }
    }
}

struct CameraDeniedView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            VFXBackdrop()
            VStack(spacing: 22) {
                ZStack {
                    Circle().fill(VFXTheme.lavender.opacity(0.14)).frame(width: 130, height: 130)
                    Image(systemName: "camera.fill")
                        .font(.system(size: 44, weight: .medium))
                        .foregroundStyle(VFXTheme.lavender)
                }
                Text("需要相机权限")
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(VFXTheme.textPrimary)
                Text(model.cameraAccess == .restricted
                     ? "此设备限制了相机访问。请检查“屏幕使用时间”或设备管理设置。"
                     : "HandVFX 需要相机来显示实时取景并运行特效。请在系统设置中允许访问相机。")
                    .font(.system(size: 15))
                    .foregroundStyle(VFXTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(5)
                    .padding(.horizontal, 10)
                VStack(spacing: 12) {
                    Button("去系统设置") { model.openSystemSettings() }
                        .buttonStyle(VFXCapsuleButtonStyle(filled: true))
                        .frame(maxWidth: .infinity)
                    Button("重新检查权限") {
                        model.refreshPermissions()
                        if model.cameraAccess == .authorized { model.startCameraIfAuthorized() }
                    }
                    .buttonStyle(VFXCapsuleButtonStyle(filled: false))
                    .frame(maxWidth: .infinity)
                }
                .padding(.top, 8)
                Text("不授权相机时不会录制，也不会上传任何内容。")
                    .font(.system(size: 12))
                    .foregroundStyle(VFXTheme.textMuted)
            }
            .padding(32)
            .frame(maxWidth: 430)
        }
    }
}
