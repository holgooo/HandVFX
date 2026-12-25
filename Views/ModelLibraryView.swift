import SwiftUI
import UIKit
import QuickLook
import UniformTypeIdentifiers

private struct ModelLibraryMessage: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

private struct ModelSelection: Identifiable {
    let id = UUID()
    let asset: ModelAsset
}

struct ModelLibraryView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var repository: ModelRepository

    @State private var showImporter = false
    @State private var showScanner = false
    @State private var message: ModelLibraryMessage?
    @State private var selection: ModelSelection?
    @State private var statusText: String?

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        ZStack {
            VFXBackdrop()
            VStack(spacing: 0) {
                header
                if repository.isImporting {
                    HStack(spacing: 10) {
                        ProgressView().tint(VFXTheme.aqua)
                        Text(repository.importPhase ?? "正在导入模型…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VFXTheme.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.06))
                }
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        intro
                        if let statusText {
                            Text(statusText)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(VFXTheme.aqua)
                        }
                        if repository.assets.isEmpty {
                            emptyState
                        } else {
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(repository.assets, id: \.id) { asset in
                                    Button {
                                        selection = ModelSelection(asset: asset)
                                    } label: {
                                        ModelCardView(
                                            asset: asset,
                                            thumbnail: loadThumbnail(asset)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 28)
                }
            }
        }
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: UTType.handVFXImportableModels,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task { await importURLs(urls) }
            case .failure(let error):
                message = ModelLibraryMessage(title: "无法选择文件", text: error.localizedDescription)
            }
        }
        .sheet(item: $selection) { selected in
            ModelDetailView(repository: repository, asset: selected.asset)
                .environmentObject(appModel)
        }
        .fullScreenCover(isPresented: $showScanner, onDismiss: {
            appModel.resumeCameraAfterExclusiveFeature()
        }) {
            ScanFlowView(repository: repository) { asset in
                statusText = "扫描完成：\(asset.name)"
            }
            .environmentObject(appModel)
        }
        .alert(item: $message) { item in
            Alert(title: Text(item.title), message: Text(item.text), dismissButton: .default(Text("知道了")))
        }
        .onAppear { statusText = nil }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                SectionEyebrow(text: "3D Model Library")
                Text("3D 模型")
                    .font(.system(size: 29, weight: .heavy, design: .rounded))
                    .foregroundStyle(VFXTheme.textPrimary)
            }
            Spacer()
            Button {
                guard ScanSupport.isSupported else {
                    message = ModelLibraryMessage(
                        title: "此设备不支持扫描",
                        message: "Object Capture 需要带 LiDAR 的 iPhone 真机，模拟器不支持。你仍然可以导入已有 USDZ / OBJ / STL 模型。"
                    )
                    return
                }
                guard appModel.suspendCameraForExclusiveFeature() else {
                    message = ModelLibraryMessage(
                        title: "现在不能扫描",
                        message: "特效相机正在录制或保存，请先结束录制再开始 Object Capture。"
                    )
                    return
                }
                showScanner = true
            } label: {
                Label("扫描", systemImage: "cube.transparent")
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Color.green.opacity(0.18), in: Capsule())
                    .overlay(Capsule().stroke(Color.green.opacity(0.45), lineWidth: 1))
            }
            .foregroundStyle(VFXTheme.textPrimary)
            .disabled(repository.isImporting)
            Button {
                showImporter = true
            } label: {
                Label("导入", systemImage: "square.and.arrow.down")
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(VFXTheme.aqua.opacity(0.2), in: Capsule())
                    .overlay(Capsule().stroke(VFXTheme.aqua.opacity(0.55), lineWidth: 1))
            }
            .foregroundStyle(VFXTheme.textPrimary)
            .disabled(repository.isImporting)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(VFXTheme.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .overlay(Circle().stroke(VFXTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭模型库")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("本地模型库")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(VFXTheme.textPrimary)
            Text("导入 USDZ、OBJ、STL 模型。文件只在本机处理并转换为 USDZ，不上传。单文件不超过 200MB，最多 300k 三角面。")
                .font(.system(size: 12.5))
                .foregroundStyle(VFXTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(VFXTheme.aqua)
                Text("OBJ 的外部贴图暂不随单文件导入；GLB/glTF 将在下一阶段接入。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(VFXTheme.textMuted)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "tree.fill")
                .font(.system(size: 48, weight: .bold))
                .foregroundStyle(VFXTheme.aqua.opacity(0.85))
            Text("还没有 3D 模型")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(VFXTheme.textPrimary)
            Text("从“文件”导入一个 USDZ / OBJ / STL 模型，它就可以在这里预览，并用于之后的 AR 圣诞树玩法。")
                .font(.system(size: 13))
                .foregroundStyle(VFXTheme.textMuted)
                .multilineTextAlignment(.center)
            Button {
                showImporter = true
            } label: {
                Label("导入 3D 模型", systemImage: "square.and.arrow.down")
                    .font(.system(size: 14, weight: .bold))
                    .padding(.horizontal, 18)
                    .frame(height: 42)
                    .background(VFXTheme.aqua.opacity(0.24), in: Capsule())
            }
            .foregroundStyle(VFXTheme.textPrimary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
        .padding(.horizontal, 20)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func loadThumbnail(_ asset: ModelAsset) -> UIImage? {
        UIImage(contentsOfFile: repository.thumbnailURL(for: asset).path)
    }

    private func importURLs(_ urls: [URL]) async {
        var imported = 0
        for url in urls {
            do {
                _ = try await repository.importModel(from: url)
                imported += 1
            } catch {
                message = ModelLibraryMessage(
                    title: "无法导入 \(url.lastPathComponent)",
                    text: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                )
                break
            }
        }
        if imported > 0 { statusText = "已导入 \(imported) 个模型" }
    }
}

private struct ModelCardView: View {
    let asset: ModelAsset
    let thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [VFXTheme.aqua.opacity(0.35), Color.purple.opacity(0.30)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                            Image(systemName: "tree.fill")
                                .font(.system(size: 38, weight: .bold))
                                .foregroundStyle(VFXTheme.textPrimary.opacity(0.86))
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 136)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                HStack(spacing: 5) {
                    if asset.isDefault {
                        Text("默认")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(VFXTheme.aqua.opacity(0.85), in: Capsule())
                            .foregroundStyle(Color.black)
                    }
                    Text(asset.source.title)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Color.black.opacity(0.64), in: Capsule())
                        .foregroundStyle(VFXTheme.textPrimary)
                }
                .padding(8)
            }
            Text(asset.name)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(VFXTheme.textPrimary)
                .lineLimit(1)
            HStack {
                Text("\(asset.triangleCount.formatted()) 面")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(asset.fileSizeBytes), countStyle: .file))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(VFXTheme.textMuted)
        }
        .padding(10)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(VFXTheme.hairline, lineWidth: 1))
    }
}

private struct ModelDetailView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var repository: ModelRepository
    let asset: ModelAsset

    @State private var renameText: String = ""
    @State private var showRename = false
    @State private var showDelete = false
    @State private var previewURL: PreviewRequest?
    @State private var alertMessage: ModelLibraryMessage?
    @State private var heightCM: Double = 20

    private var thumbnail: UIImage? {
        UIImage(contentsOfFile: repository.thumbnailURL(for: asset).path)
    }

    var body: some View {
        ZStack {
            VFXBackdrop()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(asset.name)
                            .font(.system(size: 24, weight: .heavy, design: .rounded))
                            .foregroundStyle(VFXTheme.textPrimary)
                            .lineLimit(2)
                        Spacer()
                        Button("完成") { dismiss() }
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(VFXTheme.aqua)
                    }
                    Group {
                        if let thumbnail {
                            Image(uiImage: thumbnail).resizable().scaledToFit()
                        } else {
                            Image(systemName: "tree.fill")
                                .font(.system(size: 78, weight: .bold))
                                .foregroundStyle(VFXTheme.aqua.opacity(0.8))
                                .frame(maxWidth: .infinity, minHeight: 240)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: 300)
                    .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                    HStack(spacing: 10) {
                        Button {
                            previewURL = PreviewRequest(url: repository.modelURL(for: asset))
                        } label: {
                            Label("Quick Look 预览", systemImage: "eye.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(VFXCapsuleButtonStyle(filled: true))
                        Button {
                            do {
                                let copy = try repository.duplicate(asset)
                                dismiss()
                                _ = copy
                            } catch { show(error) }
                        } label: {
                            Label("复制", systemImage: "plus.square.on.square")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(VFXCapsuleButtonStyle(filled: false))
                    }

                    infoCard
                    heightCard
                    actionCard
                }
                .padding(20)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            renameText = asset.name
            heightCM = asset.realHeightMeters * 100
        }
        .sheet(item: $previewURL) { request in
            QuickLookPreview(url: request.url).ignoresSafeArea()
        }
        .alert("重命名模型", isPresented: $showRename) {
            TextField("名称", text: $renameText)
            Button("保存") { performRename() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只修改显示名称，不移动磁盘目录。")
        }
        .confirmationDialog("删除 \(asset.name)？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("删除模型", role: .destructive) { performDelete() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会同时删除本机保存的 USDZ、缩略图和元数据，不能撤销。")
        }
        .alert(item: $alertMessage) { item in
            Alert(title: Text(item.title), message: Text(item.text), dismissButton: .default(Text("知道了")))
        }
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("模型信息")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(VFXTheme.textPrimary)
            infoRow("来源", asset.source.title)
            infoRow("原始格式", asset.originalFormat.uppercased())
            infoRow("三角面", asset.triangleCount.formatted())
            infoRow("文件大小", ByteCountFormatter.string(fromByteCount: Int64(asset.fileSizeBytes), countStyle: .file))
            infoRow("真实高度", String(format: "%.1f cm", asset.realHeightMeters * 100))
            infoRow("创建时间", asset.createdAt.formatted(date: .abbreviated, time: .shortened))
            if asset.needsHeightCalibration {
                Text("该扫描模型的高度尚未标定，请填写真实高度。")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var heightCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("真实高度标定")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(VFXTheme.textPrimary)
            Text("扫描/导入结果没有可信的真实尺寸。填写厘米数或拖滑杆；换算后的米数写入 realHeightMeters。")
                .font(.system(size: 12))
                .foregroundStyle(VFXTheme.textMuted)
            HStack(spacing: 12) {
                Slider(value: $heightCM, in: 10...100, step: 1).tint(VFXTheme.aqua)
                TextField("cm", value: $heightCM, format: .number.precision(.fractionLength(0)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 62)
                    .padding(.horizontal, 9).padding(.vertical, 8)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(VFXTheme.textPrimary)
                Text("cm").font(.system(size: 12, weight: .semibold)).foregroundStyle(VFXTheme.textMuted)
            }
            Button {
                do { try repository.updateRealHeight(asset, centimeters: heightCM) }
                catch { show(error) }
            } label: {
                Label("保存真实高度", systemImage: "ruler").frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            Text("仅用于记录和比例参考；AR 中的舞台展示高度按玩法参数另行缩放。")
                .font(.system(size: 11))
                .foregroundStyle(VFXTheme.textMuted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var actionCard: some View {
        VStack(spacing: 10) {
            Button {
                do { try repository.setDefault(asset) } catch { show(error) }
            } label: {
                Label(asset.isDefault ? "当前默认模型" : "设为默认模型", systemImage: asset.isDefault ? "star.fill" : "star")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: asset.isDefault))
            .disabled(asset.isDefault)
            Button {
                renameText = asset.name
                showRename = true
            } label: {
                Label("重命名", systemImage: "pencil").frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
            Button(role: .destructive) {
                showDelete = true
            } label: {
                Label("删除模型", systemImage: "trash").frame(maxWidth: .infinity)
            }
            .buttonStyle(VFXCapsuleButtonStyle(filled: false))
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5)).foregroundStyle(VFXTheme.textMuted)
            Spacer()
            Text(value).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(VFXTheme.textPrimary)
        }
    }

    private func performRename() {
        do { try repository.rename(asset, to: renameText) }
        catch { show(error) }
    }

    private func performDelete() {
        do {
            try repository.delete(asset)
            dismiss()
        } catch { show(error) }
    }

    private func show(_ error: Error) {
        alertMessage = ModelLibraryMessage(
            title: "操作失败",
            text: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        )
    }
}

private struct PreviewRequest: Identifiable {
    let id = UUID()
    let url: URL
}

private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
