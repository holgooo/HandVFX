import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let handVFXPackage = UTType(exportedAs: "com.handvfx.fxpkg")
}

struct EffectLibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var renameTarget: InstalledEffect?
    @State private var renameText = ""
    @State private var deleteTarget: InstalledEffect?
    @State private var showRestoreConfirm = false

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        ZStack {
            VFXBackdrop()
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, 12)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 15) {
                        if model.reviewMode { reviewBanner }
                        if model.effects.isEmpty {
                            emptyLibrary
                        } else {
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(model.effects, id: \.id) { effect in
                                    libraryCard(effect)
                                }
                            }
                        }
                        footerActions
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 28)
                }
            }
        }
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.handVFXPackage],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { model.prepareImport(url: url) }
            case .failure(let error):
                // A cancelled document picker is not an error worth alerting.
                if (error as NSError).code != NSUserCancelledError {
                    model.alert = IdentifiedMessage(title: "无法选择文件", message: error.localizedDescription)
                }
            }
        }
        .sheet(item: $model.shareFile) { file in
            ActivityShareSheet(items: [file.url])
                .presentationDetents([.medium, .large])
        }
        .alert("重命名效果", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("效果名称", text: $renameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            Button("保存") {
                if let target = renameTarget { model.renameEffect(target, to: renameText) }
                renameTarget = nil
            }
            Button("取消", role: .cancel) { renameTarget = nil }
        } message: {
            Text("输入 1–40 个字符。只修改展示名称，不改变 manifest.id。")
        }
        .alert("删除这个效果？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let target = deleteTarget { model.deleteEffect(target) }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("将删除该效果的本地包、参数记忆与草稿。不会删除相册里已经保存的视频。用户效果删除后不可恢复；内置效果可在“恢复内置效果”中找回。")
        }
        .alert("恢复所有内置效果？", isPresented: $showRestoreConfirm) {
            Button("恢复", role: .destructive) { model.restoreBuiltIns() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("内置效果的包文件与名称会还原为初始版本，已记住的用户参数会重置。你创建或导入的副本不受影响。")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                SectionEyebrow(text: "Effect Library")
                Text("特效库")
                    .font(.system(size: 29, weight: .heavy, design: .rounded))
                    .foregroundStyle(VFXTheme.textPrimary)
            }
            Spacer()
            Button {
                showFileImporter = true
            } label: {
                Label("导入", systemImage: "square.and.arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(hex: "#0B0E1E"))
                    .padding(.horizontal, 13)
                    .frame(height: 38)
                    .background(VFXTheme.aqua, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(model.reviewMode)
            .opacity(model.reviewMode ? 0.35 : 1)
            .accessibilityLabel("从文件导入 .fxpkg 效果包")
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(VFXTheme.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .overlay(Circle().stroke(VFXTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭特效库")
        }
    }

    private var reviewBanner: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "checkmark.shield.fill").padding(.top, 1)
            Text("审查模式已开启：仅内置特效会运行。导入、编辑与用户效果选择已停用；数据不会被删除，关闭开关即可恢复。")
                .font(.system(size: 12.5, weight: .medium))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(VFXTheme.aqua)
        .padding(13)
        .background(VFXTheme.aqua.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VFXTheme.aqua.opacity(0.24), lineWidth: 1))
    }

    private var emptyLibrary: some View {
        EmptyStateView(
            icon: "rectangle.stack.badge.plus",
            title: "还没有可用的特效",
            message: "可恢复随 App 分发的内置效果，或从“文件”导入一个 .fxpkg。"
        )
    }

    private func libraryCard(_ effect: InstalledEffect) -> some View {
        let isSelected = effect.id == model.selectedEffectID
        let canRun = effect.enabled && (!model.reviewMode || effect.isBuiltIn)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                model.selectFromLibrary(effect)
            } label: {
                ZStack(alignment: .topLeading) {
                    EffectThumbnailView(url: model.repository?.previewURL(for: effect), cornerRadius: 18)
                        .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    HStack(spacing: 5) {
                        Text(effect.isBuiltIn ? "内置" : "用户")
                        if isSelected { Text("· 使用中") }
                    }
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.48), in: Capsule())
                    .padding(8)
                }
                .overlay(alignment: .bottomLeading) {
                    if !canRun {
                        Text(effect.enabled ? "审查模式不运行" : "已停用")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(effect.enabled ? VFXTheme.amber : Color.white.opacity(0.78), in: Capsule())
                            .padding(8)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(isSelected ? VFXTheme.aqua : VFXTheme.hairline, lineWidth: isSelected ? 2 : 1))
                .opacity(effect.enabled ? 1 : 0.56)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(effect.name)，\(effect.enabled ? "已启用" : "已停用")")

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(effect.name)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(VFXTheme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Menu {
                        Button {
                            renameText = effect.name
                            renameTarget = effect
                        } label: { Label("重命名", systemImage: "pencil") }
                        Button {
                            model.duplicateEffect(effect)
                        } label: { Label("创建副本", systemImage: "plus.square.on.square") }
                        .disabled(model.reviewMode)
                        Button {
                            model.openEditor(for: effect)
                        } label: {
                            Label(effect.isBuiltIn ? "复制并编辑脚本" : "编辑脚本", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                        .disabled(model.reviewMode)
                        Button {
                            model.exportEffect(effect)
                        } label: { Label("导出并分享 .fxpkg", systemImage: "square.and.arrow.up") }
                        Divider()
                        Button(role: .destructive) {
                            deleteTarget = effect
                        } label: { Label("删除效果", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(VFXTheme.textSecondary)
                            .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("\(effect.name) 的更多操作")
                }
                Text("\(effect.author) · v\(effect.version)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(VFXTheme.textMuted)
                    .lineLimit(1)
                HStack {
                    Button {
                        model.toggleEffect(effect)
                    } label: {
                        Label(effect.enabled ? "已启用" : "已停用", systemImage: effect.enabled ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(effect.enabled ? VFXTheme.aqua : VFXTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(effect.name) \(effect.enabled ? "点击禁用" : "点击启用")")
                    Spacer()
                    if effect.draftSource != nil {
                        Text("有草稿")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(VFXTheme.amber)
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 4)
            .padding(.top, 9)
        }
        .padding(9)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private var footerActions: some View {
        VStack(spacing: 12) {
            HStack(spacing: 11) {
                Button {
                    showFileImporter = true
                } label: {
                    Label("导入 .fxpkg", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VFXCapsuleButtonStyle(filled: false))
                .disabled(model.reviewMode)
                .opacity(model.reviewMode ? 0.35 : 1)

                Button {
                    showRestoreConfirm = true
                } label: {
                    Label("恢复内置", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(VFXCapsuleButtonStyle(filled: false))
                .disabled(model.isRecording || model.isFinalizing)
            }
            Text("所有效果、资源与参数只保存在本机。.fxpkg 通过系统分享或“文件”流转，不使用任何账号或云端特效库。")
                .font(.system(size: 11.5))
                .foregroundStyle(VFXTheme.textMuted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 8)
        }
        .padding(.top, 6)
    }
}
