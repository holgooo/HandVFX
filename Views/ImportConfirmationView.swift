import SwiftUI

struct ImportConfirmationView: View {
    let inspected: InspectedPackage
    @EnvironmentObject private var model: AppModel

    private var reserved: Bool {
        model.repository?.isReserved(id: inspected.manifest.id) ?? false
    }

    var body: some View {
        ZStack {
            VFXBackdrop()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    preview
                    identity
                    capabilitySection
                    warnings
                    actions
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(true)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                SectionEyebrow(text: "Import Review")
                Text("确认导入效果包")
                    .font(.system(size: 27, weight: .heavy, design: .rounded))
                    .foregroundStyle(VFXTheme.textPrimary)
            }
            Spacer()
            Image(systemName: "shippingbox.and.arrow.backward")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(VFXTheme.lavender)
                .frame(width: 48, height: 48)
                .background(VFXTheme.lavender.opacity(0.14), in: Circle())
        }
    }

    private var preview: some View {
        EffectThumbnailView(
            url: inspected.stagingDirectory.appendingPathComponent("preview.mp4"),
            cornerRadius: 24
        )
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(inspected.manifest.name)
                    .font(.system(size: 25, weight: .heavy, design: .rounded))
                    .foregroundStyle(VFXTheme.textPrimary)
                Spacer()
                Text("v\(inspected.manifest.version)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(VFXTheme.aqua)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(VFXTheme.aqua.opacity(0.10), in: Capsule())
            }
            detailLine("作者", inspected.manifest.author)
            detailLine("效果 ID", inspected.manifest.id, mono: true)
            detailLine("包大小", ByteCountFormatter.string(fromByteCount: Int64(inspected.archiveByteCount), countStyle: .file))
            detailLine("最低 App 版本", inspected.manifest.minAppVersion)
            detailLine("原始文件", inspected.originalFileName)
        }
        .padding(16)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private func detailLine(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(VFXTheme.textMuted)
                .frame(width: 86, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 11.5, weight: .medium, design: .monospaced) : .system(size: 12.5))
                .foregroundStyle(VFXTheme.textSecondary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private var capabilitySection: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("所需数据能力")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(VFXTheme.textPrimary)
            FlowLayout(spacing: 8) {
                ForEach(inspected.manifest.permissions, id: \.rawValue) { permission in
                    Label(permissionLabel(permission), systemImage: permissionIcon(permission))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(VFXTheme.textPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.075), in: Capsule())
                        .overlay(Capsule().stroke(VFXTheme.hairline, lineWidth: 1))
                }
            }
            Text("这些是效果脚本在沙箱中可读取的相机数据。导入不等于授予系统权限；相机、麦克风与相册仍会在需要时单独申请。")
                .font(.system(size: 11.8))
                .foregroundStyle(VFXTheme.textMuted)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private func permissionLabel(_ permission: EffectPermission) -> String {
        switch permission {
        case .camera: return "相机画面"
        case .handPose: return "手部 21 点"
        case .bodyPose: return "人体姿态"
        case .face: return "人脸关键点"
        case .segmentation: return "人像分割"
        case .depth: return "深度"
        }
    }

    private func permissionIcon(_ permission: EffectPermission) -> String {
        switch permission {
        case .camera: return "camera.fill"
        case .handPose: return "hand.raised.fill"
        case .bodyPose: return "figure.stand"
        case .face: return "face.smiling"
        case .segmentation: return "person.crop.rectangle"
        case .depth: return "square.3.layers.3d"
        }
    }

    private var warnings: some View {
        VStack(spacing: 10) {
            warningRow(
                icon: "seal", color: VFXTheme.aqua,
                text: "已校验：ZIP 大小/路径、资源类型与清单、effect.js 语法、effect.metal 编译。"
            )
            warningRow(
                icon: "person.crop.circle.badge.questionmark", color: VFXTheme.amber,
                text: "来源未验证：包内没有作者签名。“校验通过”不等于确认作者身份或绝对安全，请只导入你信任来源的包。"
            )
            if reserved {
                warningRow(icon: "lock.fill", color: VFXTheme.rose, text: "此包使用了 HandVFX 保留的内置效果 ID，不能导入或覆盖内置效果。")
            } else if model.importConflict(inspected) {
                warningRow(icon: "arrow.triangle.2.circlepath", color: VFXTheme.amber, text: "库中已存在同一 ID 的效果。继续会替换现有用户效果；替换失败时保留旧有效版本。")
            }
        }
    }

    private func warningRow(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).frame(width: 20).padding(.top, 1)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(VFXTheme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(color.opacity(0.20), lineWidth: 1))
    }

    private var actions: some View {
        VStack(spacing: 11) {
            if reserved {
                Button("返回") { model.cancelPendingImport() }
                    .buttonStyle(VFXCapsuleButtonStyle(filled: true, tint: VFXTheme.aqua))
                    .frame(maxWidth: .infinity)
            } else {
                Button(model.importConflict(inspected) ? "确认替换现有用户效果" : "确认导入") {
                    model.confirmImport(inspected, replaceExisting: model.importConflict(inspected))
                }
                .buttonStyle(VFXCapsuleButtonStyle(filled: true, tint: VFXTheme.aqua))
                .frame(maxWidth: .infinity)
                Button("取消，不安装") { model.cancelPendingImport() }
                    .buttonStyle(VFXCapsuleButtonStyle(filled: false))
                    .frame(maxWidth: .infinity)
            }
            Text("确认前不会安装到特效库，也不会执行 effect.js。")
                .font(.system(size: 11.5))
                .foregroundStyle(VFXTheme.textMuted)
        }
    }
}

/// Small wrapping layout for capability chips without adding a third-party dependency.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
