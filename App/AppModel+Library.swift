import Foundation
import SwiftUI
import Photos

extension AppModel {
    // MARK: - Effect library

    func selectFromLibrary(_ effect: InstalledEffect) {
        guard effect.enabled else {
            alert = IdentifiedMessage(title: "效果已禁用", message: "先在效果库中启用该效果，再从相机使用。")
            return
        }
        isLibraryPresented = false
        selectEffect(effect.id)
    }

    func toggleEffect(_ effect: InstalledEffect) {
        guard let repository else { return }
        if effect.id == selectedEffectID, effect.enabled {
            persistParamsNow()
            previousEffectID = nil
            clearActiveEffect()
        }
        do {
            try repository.setEnabled(effect, enabled: !effect.enabled)
            try reloadEffects()
        } catch {
            presentError("无法更改启用状态", error)
        }
    }

    func renameEffect(_ effect: InstalledEffect, to name: String) {
        guard let repository else { return }
        do {
            try repository.rename(effect, to: name)
            try reloadEffects()
        } catch {
            presentError("无法重命名", error)
        }
    }

    @discardableResult
    func duplicateEffect(_ effect: InstalledEffect) -> InstalledEffect? {
        guard let repository else { return nil }
        do {
            let copy = try repository.duplicate(effect)
            try reloadEffects()
            showToast("已创建副本")
            return effects.first(where: { $0.id == copy.id }) ?? copy
        } catch {
            presentError("无法复制效果", error)
            return nil
        }
    }

    func deleteEffect(_ effect: InstalledEffect) {
        guard let repository else { return }
        let deletingActive = effect.id == selectedEffectID
        if deletingActive { clearActiveEffect() }
        do {
            try repository.delete(effect)
            try reloadEffects()
            if let editing = editorSession, editing.effectID == effect.id { editorSession = nil }
        } catch {
            presentError("无法删除效果", error)
        }
    }

    func exportEffect(_ effect: InstalledEffect) {
        guard let repository else { return }
        do {
            let url = try repository.export(effect)
            shareFile = ExportedShare(url: url)
        } catch {
            presentError("无法导出效果", error)
        }
    }

    func restoreBuiltIns() {
        guard let repository else { return }
        let wasRecording = isRecording || isPreparingRecording
        guard !wasRecording else {
            alert = IdentifiedMessage(title: "正在录制", message: "请先停止录制，再恢复内置效果。")
            return
        }
        persistParamsNow()
        previousEffectID = nil
        clearActiveEffect()
        do {
            try repository.restoreBuiltIns()
            try reloadEffects()
            if let preferred = effects.first(where: { $0.enabled && $0.id.contains("hollow-purple") }) {
                selectEffect(preferred.id)
            }
            showToast("内置效果已恢复")
        } catch {
            presentError("无法恢复内置效果", error)
        }
    }

    // MARK: - Import / Files / share hand-off

    func handleIncomingURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "fxpkg" {
            prepareImport(url: url)
        } else if ModelImportService.supportedExtensions.contains(ext) {
            importIncomingModel(url)
        }
    }

    func importIncomingModel(_ url: URL) {
        guard let modelRepository else {
            alert = IdentifiedMessage(title: "模型库不可用", message: "无法打开本地 3D 模型仓库。")
            return
        }
        isModelLibraryPresented = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let asset = try await modelRepository.importModel(from: url)
                self.showToast("已导入模型：\(asset.name)")
            } catch {
                self.presentError("无法导入 3D 模型", error)
            }
        }
    }

    func prepareImport(url: URL) {
        guard !reviewMode else {
            alert = IdentifiedMessage(title: "审查模式已开启", message: "“仅内置特效”模式不导入或执行外部效果包。可在设置中关闭后重试。")
            return
        }
        guard let repository else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let inspected = try repository.inspectImport(url: url, originalFileName: url.lastPathComponent)
            if let previous = pendingImport { repository.cancelImport(previous) }
            // Close the library sheet before presenting the confirmation cover.
            let shouldDelay = isLibraryPresented
            isLibraryPresented = false
            Task { [weak self] in
                if shouldDelay { try? await Task.sleep(nanoseconds: 350_000_000) }
                guard let self, !self.reviewMode else {
                    self?.repository?.cancelImport(inspected)
                    return
                }
                self.pendingImport = inspected
            }
        } catch {
            presentError("无法导入效果包", error)
        }
    }

    func importConflict(_ inspected: InspectedPackage) -> Bool {
        guard let repository else { return false }
        return (try? repository.hasConflict(inspected.manifest)) ?? false
    }

    func confirmImport(_ inspected: InspectedPackage, replaceExisting: Bool) {
        guard let repository else { return }
        do {
            let installed = try repository.commitImport(inspected, replacingExisting: replaceExisting)
            pendingImport = nil
            try reloadEffects()
            if let effect = effects.first(where: { $0.id == installed.id }) {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    self?.selectEffect(effect.id)
                }
            }
            showToast("效果包已导入")
        } catch {
            pendingImport = nil
            presentError("无法安装效果", error)
        }
    }

    func cancelPendingImport() {
        if let pendingImport { repository?.cancelImport(pendingImport) }
        pendingImport = nil
    }

    // MARK: - Editor

    func openEditor(for effect: InstalledEffect) {
        guard !isRecording, !isFinalizing, !isPreparingRecording else {
            alert = IdentifiedMessage(title: "正在录制", message: "请先停止录制，再打开脚本编辑器。")
            return
        }
        guard !reviewMode else {
            alert = IdentifiedMessage(title: "审查模式已开启", message: "“仅内置特效”模式不执行用户脚本，也不提供编辑器。")
            return
        }
        guard let repository, let sourceManifest = effect.manifest else { return }
        let target: InstalledEffect
        if effect.isBuiltIn {
            guard let copy = duplicateEffect(effect) else { return }
            target = copy
        } else {
            target = effect
        }
        if !target.enabled {
            try? repository.setEnabled(target, enabled: true)
            try? reloadEffects()
        }
        persistParamsNow()
        isLibraryPresented = false
        if target.id != selectedEffectID || runtimeStatus != .ready {
            selectEffect(target.id)
        }
        let effectID = target.id
        let effectName = target.name
        _ = sourceManifest
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 360_000_000)
            guard let self, !self.reviewMode else { return }
            self.editorSession = EditorSession(effectID: effectID, effectName: effectName)
        }
    }

    func editorSource(for session: EditorSession) -> String {
        guard let effect = effects.first(where: { $0.id == session.effectID }) else { return "" }
        return repository?.loadSource(for: effect) ?? ""
    }

    func saveEditorDraft(_ source: String, effectID: String) {
        guard let repository, let effect = effects.first(where: { $0.id == effectID }) else { return }
        try? repository.saveDraft(source, for: effect)
    }

    func discardEditorDraft(effectID: String) {
        guard let repository, let effect = effects.first(where: { $0.id == effectID }) else { return }
        try? repository.discardDraft(for: effect)
        if effectID == selectedEffectID, let manifest = effect.manifest {
            startActivation(effect, manifest: manifest, previousID: nil)
        }
    }

    func saveAndReload(effectID: String, source: String) async -> ScriptSaveOutcome {
        guard let repository, let effect = effects.first(where: { $0.id == effectID }), let manifest = effect.manifest else {
            return ScriptSaveOutcome(success: false, message: "找不到要保存的效果。")
        }
        guard !reviewMode else {
            return ScriptSaveOutcome(success: false, message: "审查模式已开启，不能执行或保存自定义脚本。")
        }
        if source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ScriptSaveOutcome(success: false, message: "effect.js 不能为空。")
        }
        // Persist the candidate draft first. A failed candidate never replaces
        // the active source, but remains available for correction after relaunch.
        do {
            try repository.saveDraft(source, for: effect)
        } catch {
            return ScriptSaveOutcome(success: false, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }

        if effectID != selectedEffectID {
            selectEffect(effectID)
        }
        let preflightInput = makeScriptInput(time: 0, dt: 0, tracking: .empty)
        let validation = await ScriptRuntime.preflight(
            source: source, setupInput: preflightInput, allowedAssets: Set(manifest.assets)
        )
        switch validation {
        case .failure(let error):
            runtimeNotice = error.errorDescription
            return ScriptSaveOutcome(success: false, message: error.errorDescription ?? "脚本校验失败")
        case .success:
            do {
                try repository.commitScript(source, for: effect)
            } catch {
                return ScriptSaveOutcome(success: false, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            try? reloadEffects()
            if let refreshed = effects.first(where: { $0.id == effectID }), let refreshedManifest = refreshed.manifest {
                // Reload the candidate on the live context. The runtime only swaps
                // in the new context after setup + first frame succeed.
                startActivation(refreshed, manifest: refreshedManifest, previousID: nil)
            }
            runtimeNotice = nil
            return ScriptSaveOutcome(success: true, message: "已保存并重载；预览正在使用新的有效版本。")
        }
    }

    // MARK: - Helpers

    func presentError(_ title: String, _ error: Error) {
        alert = IdentifiedMessage(
            title: title,
            message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        )
    }
}
