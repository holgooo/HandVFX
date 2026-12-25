import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        ZStack {
            VFXBackdrop()
            VStack(alignment: .leading, spacing: 12) {
                header
                summary
                actions
                if model.diagnostics.isEmpty {
                    Text("暂无诊断记录。切换一次效果，或开始一次预览/录制后再回来查看。")
                        .font(.system(size: 13))
                        .foregroundStyle(VFXTheme.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(model.diagnostics.reversed())) { line in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(line.date.formatted(.dateTime.hour().minute().second()))
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(VFXTheme.lavender)
                                    Text(line.message)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(VFXTheme.textPrimary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(10)
                                .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.bottom, 18)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
        }
        .preferredColorScheme(.dark)
        .onDisappear { copied = false }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                SectionEyebrow(text: "Local Diagnostics")
                Text("本地诊断日志")
                    .font(.system(size: 27, weight: .heavy, design: .rounded))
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
            .accessibilityLabel("关闭诊断日志")
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("当前：\(model.activeEffect?.name ?? "原始相机") · \(runtimeText)")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(VFXTheme.textPrimary)
            Text("仅保存在本机，不自动上传；最多保留最近 400 条。复制后可直接粘贴发给我。")
                .font(.system(size: 11.5))
                .foregroundStyle(VFXTheme.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var runtimeText: String {
        switch model.runtimeStatus {
        case .idle: return "空闲"
        case .loading: return "加载中"
        case .ready: return "就绪"
        case .failed(let message): return "失败 · \(message)"
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button {
                UIPasteboard.general.string = model.diagnosticReport
                copied = true
            } label: {
                Label(copied ? "已复制全部日志" : "复制全部日志", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13, weight: .bold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
            }
            .background(VFXTheme.lavender.opacity(0.85), in: Capsule())
            .foregroundStyle(VFXTheme.textPrimary)
            .disabled(model.diagnostics.isEmpty)

            Button {
                copied = false
                model.clearDiagnostics()
            } label: {
                Label("清空", systemImage: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(height: 40)
                    .padding(.horizontal, 15)
            }
            .background(Color.white.opacity(0.08), in: Capsule())
            .foregroundStyle(VFXTheme.textSecondary)
            .disabled(model.diagnostics.isEmpty)
        }
        .buttonStyle(.plain)
    }
}
