import SwiftUI
import Foundation

struct ParamPanelView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            VFXBackdrop()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            SectionEyebrow(text: "Live Parameters")
                            Text(model.activeEffect?.name ?? "参数")
                                .font(.system(size: 27, weight: .heavy, design: .rounded))
                                .foregroundStyle(VFXTheme.textPrimary)
                            Text("由 effect manifest 自动生成 · 调整实时生效")
                                .font(.system(size: 12.5))
                                .foregroundStyle(VFXTheme.textSecondary)
                        }
                        Spacer()
                        Button("重置") {
                            model.resetParams()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VFXTheme.aqua)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(VFXTheme.aqua.opacity(0.10), in: Capsule())
                        .disabled(model.isRecording || model.isFinalizing)
                        .accessibilityLabel("重置为 manifest 默认值")
                    }

                    if let manifest = model.activeManifest, !manifest.params.isEmpty {
                        VStack(spacing: 12) {
                            ForEach(manifest.params) { spec in
                                parameterRow(spec)
                            }
                        }
                        Text("录制中锁定参数。离开面板后，上次成功应用的数值会按效果保存。复制或导出效果不会带走本机参数。")
                            .font(.system(size: 12))
                            .foregroundStyle(VFXTheme.textMuted)
                            .lineSpacing(3)
                            .padding(.top, 2)
                    } else {
                        EmptyStateView(
                            icon: "slider.horizontal.3",
                            title: "当前没有可调参数",
                            message: "先选择一个声明了 params 的特效，再回到这里调整。"
                        )
                    }
                }
                .padding(22)
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func parameterRow(_ spec: EffectParamSpec) -> some View {
        switch spec.type {
        case .float:
            floatRow(spec)
        case .bool:
            boolRow(spec)
        case .color:
            colorRow(spec)
        }
    }

    private func valueLabel(_ spec: EffectParamSpec, _ value: Double) -> String {
        let low = spec.min ?? 0
        let high = spec.max ?? 1
        let span = high - low
        let digits = span >= 10 ? 0 : span >= 2 ? 1 : 2
        return String(format: "%.\(digits)f", value)
    }

    private func floatRow(_ spec: EffectParamSpec) -> some View {
        let current = model.paramValues[spec.key]?.number ?? spec.defaultValue.number ?? 0
        let low = spec.min ?? 0
        let high = max(low + 0.0001, spec.max ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(spec.label).font(.system(size: 14, weight: .semibold)).foregroundStyle(VFXTheme.textPrimary)
                Spacer()
                Text(valueLabel(spec, current))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(VFXTheme.aqua)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(VFXTheme.aqua.opacity(0.10), in: Capsule())
            }
            Slider(
                value: Binding(
                    get: { model.paramValues[spec.key]?.number ?? spec.defaultValue.number ?? low },
                    set: { model.updateParam(key: spec.key, value: .float($0)) }
                ),
                in: low...high
            )
            .tint(VFXTheme.lavender)
            .disabled(model.isRecording || model.isFinalizing)
            .accessibilityLabel(spec.label)
            .accessibilityValue(valueLabel(spec, current))
        }
        .padding(16)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private func boolRow(_ spec: EffectParamSpec) -> some View {
        let current = model.paramValues[spec.key]?.boolean ?? spec.defaultValue.boolean ?? false
        return Toggle(
            isOn: Binding(
                get: { model.paramValues[spec.key]?.boolean ?? spec.defaultValue.boolean ?? false },
                set: { model.updateParam(key: spec.key, value: .bool($0)) }
            )
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(spec.label).font(.system(size: 14, weight: .semibold)).foregroundStyle(VFXTheme.textPrimary)
                Text(current ? "已开启" : "已关闭").font(.system(size: 11.5)).foregroundStyle(VFXTheme.textMuted)
            }
        }
        .tint(VFXTheme.aqua)
        .disabled(model.isRecording || model.isFinalizing)
        .padding(16)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private func colorRow(_ spec: EffectParamSpec) -> some View {
        let currentHex = model.paramValues[spec.key]?.colorHex ?? spec.defaultValue.colorHex ?? "#FFFFFF"
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(spec.label).font(.system(size: 14, weight: .semibold)).foregroundStyle(VFXTheme.textPrimary)
                Text(currentHex.uppercased())
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(VFXTheme.textMuted)
            }
            Spacer()
            ColorPicker(
                spec.label,
                selection: Binding(
                    get: { Color(hex: model.paramValues[spec.key]?.colorHex ?? spec.defaultValue.colorHex ?? "#FFFFFF") },
                    set: { model.updateParam(key: spec.key, value: .color($0.hexString)) }
                ),
                supportsOpacity: false
            )
            .labelsHidden()
            .disabled(model.isRecording || model.isFinalizing)
        }
        .padding(16)
        .background(VFXTheme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
