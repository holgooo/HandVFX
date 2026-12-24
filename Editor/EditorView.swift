import SwiftUI
import Foundation

struct EditorView: View {
    let session: EditorSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var source = ""
    @State private var originalSource = ""
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var isSaving = false
    @State private var showCloseChoice = false
    @State private var loaded = false

    private let quickSymbols = ["{", "}", "[", "]", "(", ")", ";", ":", "=", "=>", "\"", "'", ",", "."]

    private var isDirty: Bool { loaded && source != originalSource }
    private var lineCount: Int {
        max(1, source.components(separatedBy: "\n").count)
    }
    private var isLocked: Bool {
        model.isRecording || model.isFinalizing || model.isPreparingRecording
    }

    var body: some View {
        ZStack {
            VFXBackdrop()
            VStack(spacing: 12) {
                header
                    .padding(.horizontal, 18)
                    .padding(.top, 8)

                if let errorMessage {
                    messageBanner(text: errorMessage, color: VFXTheme.rose, icon: "exclamationmark.triangle.fill")
                        .padding(.horizontal, 18)
                } else if let successMessage {
                    messageBanner(text: successMessage, color: VFXTheme.aqua, icon: "checkmark.circle.fill")
                        .padding(.horizontal, 18)
                }

                quickBar
                    .padding(.horizontal, 18)

                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(hex: "#0B101D"))
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(isDirty ? VFXTheme.lavender.opacity(0.55) : VFXTheme.hairline, lineWidth: 1)
                    TextEditor(text: $source)
                        .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color(hex: "#E6ECF9"))
                        .tint(VFXTheme.aqua)
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 9)
                        .disabled(!loaded || isLocked)
                        .accessibilityLabel("effect.js 源代码编辑器")
                }
                .padding(.horizontal, 18)

                HStack(spacing: 14) {
                    Label("\(lineCount) 行", systemImage: "text.alignleft")
                    Label("effect.js", systemImage: "curlybraces")
                    Spacer()
                    Text("保存并重载前会先校验脚本")
                }
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(VFXTheme.textMuted)
                .padding(.horizontal, 22)
                .padding(.bottom, 8)
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(true)
        .presentationDragIndicator(.hidden)
        .onAppear(perform: loadSource)
        .task(id: source) {
            guard loaded, isDirty, !isSaving else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, isDirty, !isSaving else { return }
            model.saveEditorDraft(source, effectID: session.effectID)
        }
        .confirmationDialog("还有修改没有保存并重载", isPresented: $showCloseChoice, titleVisibility: .visible) {
            Button("保留草稿并退出") {
                model.saveEditorDraft(source, effectID: session.effectID)
                dismiss()
            }
            Button("放弃草稿并恢复有效版本", role: .destructive) {
                model.discardEditorDraft(effectID: session.effectID)
                dismiss()
            }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("保留草稿不会改变当前预览；草稿可在下次编辑时继续修改。")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                errorMessage = nil
                if isDirty { showCloseChoice = true } else { dismiss() }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(VFXTheme.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .overlay(Circle().stroke(VFXTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭编辑器")

            VStack(alignment: .leading, spacing: 3) {
                SectionEyebrow(text: "effect.js")
                Text(session.effectName)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(VFXTheme.textPrimary)
                    .lineLimit(1)
            }
            Spacer()

            Menu {
                Button("保存草稿") {
                    model.saveEditorDraft(source, effectID: session.effectID)
                    successMessage = "草稿已保存；当前预览仍使用上一有效版本。"
                    errorMessage = nil
                }
                Button("放弃草稿并恢复有效版本", role: .destructive) {
                    model.discardEditorDraft(effectID: session.effectID)
                    let restored = model.editorSource(for: session)
                    source = restored
                    originalSource = restored
                    errorMessage = nil
                    successMessage = "已恢复上一有效版本。"
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(VFXTheme.textSecondary)
                    .frame(width: 38, height: 38)
            }
            .accessibilityLabel("更多编辑操作")

            Button {
                saveAndReload()
            } label: {
                HStack(spacing: 6) {
                    if isSaving {
                        ProgressView().tint(Color(hex: "#0B0E1E")).scaleEffect(0.75)
                    } else {
                        Image(systemName: "bolt.fill")
                    }
                    Text(isSaving ? "重载中" : "保存并重载")
                }
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(Color(hex: "#0B0E1E"))
                .padding(.horizontal, 13)
                .frame(height: 38)
                .background(VFXTheme.lavender, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isSaving || isLocked || !loaded)
            .opacity(isSaving || isLocked || !loaded ? 0.5 : 1)
        }
    }

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                Image(systemName: "keyboard")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(VFXTheme.textMuted)
                    .padding(.trailing, 3)
                ForEach(quickSymbols, id: \.self) { symbol in
                    Button(symbol) {
                        source.append(symbol)
                        errorMessage = nil
                        successMessage = nil
                    }
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(VFXTheme.textPrimary)
                    .frame(minWidth: 34, minHeight: 34)
                    .background(Color.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
                    .disabled(!loaded)
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 40)
    }

    private func messageBanner(text: String, color: Color, icon: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).padding(.top, 1)
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(color)
        .padding(12)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(color.opacity(0.28), lineWidth: 1))
    }

    private func loadSource() {
        let initial = model.editorSource(for: session)
        source = initial
        originalSource = initial
        loaded = true
    }

    private func saveAndReload() {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        successMessage = nil
        let candidate = source
        Task {
            let outcome = await model.saveAndReload(effectID: session.effectID, source: candidate)
            isSaving = false
            if outcome.success {
                originalSource = candidate
                successMessage = outcome.message
            } else {
                errorMessage = outcome.message
            }
        }
    }
}
