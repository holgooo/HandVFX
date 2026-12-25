import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            switch model.cameraAccess {
            case .authorized:
                CameraHomeView()
            case .notDetermined:
                OnboardingView()
            case .denied, .restricted:
                CameraDeniedView()
            @unknown default:
                CameraDeniedView()
            }
        }
        .preferredColorScheme(.dark)
        .task { model.bootstrap() }
        .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            model.refreshOrientation()
        }
        .onOpenURL { url in model.handleIncomingURL(url) }
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                ToastView(text: toast)
                    .padding(.bottom, 26)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.85), value: model.toast)
        .sheet(item: $model.editorSession) { session in
            EditorView(session: session)
                .environmentObject(model)
        }
        .fullScreenCover(item: $model.pendingImport) { inspected in
            ImportConfirmationView(inspected: inspected)
                .environmentObject(model)
        }
        .fullScreenCover(isPresented: $model.isModelLibraryPresented) {
            if let repository = model.modelRepository {
                ModelLibraryView(repository: repository)
                    .environmentObject(model)
            } else {
                Color.black.ignoresSafeArea()
                    .overlay(Text("本地 3D 模型库不可用").foregroundStyle(.white))
            }
        }
        .fullScreenCover(isPresented: $model.isChristmasARPresented, onDismiss: {
            model.resumeCameraAfterExclusiveFeature()
        }) {
            if let repository = model.modelRepository, let asset = repository.defaultAsset,
               FileManager.default.fileExists(atPath: repository.modelURL(for: asset).path) {
                ChristmasARContainerView(modelURL: repository.modelURL(for: asset), modelName: asset.name)
                    .environmentObject(model)
            } else {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 14) {
                        Image(systemName: "tree.fill").font(.system(size: 44)).foregroundStyle(.green)
                        Text("还没有可用的默认 3D 模型").foregroundStyle(.white).font(.headline)
                        Text("请先在 设置 → 3D 模型 导入 USDZ 并设为默认。")
                            .foregroundStyle(.white.opacity(0.72)).font(.footnote)
                        Button("关闭") { model.isChristmasARPresented = false }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .alert(item: $model.alert) { item in
            alert(for: item)
        }
    }

    private func alert(for item: IdentifiedMessage) -> Alert {
        if let retryLabel = item.retryLabel {
            return Alert(
                title: Text(item.title),
                message: Text(item.message),
                primaryButton: .default(Text(retryLabel)) {
                    model.alert = nil
                    perform(item.action)
                },
                secondaryButton: .cancel(Text(item.secondaryLabel ?? "取消"))
            )
        }
        return Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("知道了")))
    }

    private func perform(_ action: FollowUpAction) {
        switch action {
        case .none:
            break
        case .retryRecording:
            model.retryPendingRecording()
        case .retryRecordingSetup:
            model.retryRecordingSetup()
        case .retryCamera:
            model.retryCamera()
        case .openSettings:
            model.openSystemSettings()
        }
    }
}
