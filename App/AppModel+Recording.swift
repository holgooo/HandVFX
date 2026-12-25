import Foundation
@preconcurrency import AVFoundation
@preconcurrency import Photos
import UIKit

extension AppModel {
    func handleRecordButton() {
        if isRecording {
            stopRecording()
            return
        }
        guard !isPreparingRecording, !isFinalizing, !isSaving else { return }
        switch microphoneAccess {
        case .authorized:
            beginRecordingWithAudio()
        case .notDetermined:
            requestMicrophoneThenRecord()
        default:
            showMicrophonePrompt = true
        }
    }

    private func requestMicrophoneThenRecord() {
        guard !isPreparingRecording else { return }
        isPreparingRecording = true
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.microphoneAccess = granted ? .authorized : .denied
                self.isPreparingRecording = false
                if granted {
                    self.beginRecordingWithAudio()
                } else {
                    self.showMicrophonePrompt = true
                }
            }
        }
    }

    func recordSilently() {
        showMicrophonePrompt = false
        guard !isRecording, !isPreparingRecording, !isFinalizing, !isSaving else { return }
        actuallyStartRecording(includeAudio: false)
    }

    private func beginRecordingWithAudio() {
        guard microphoneAccess == .authorized, !isPreparingRecording else { return }
        guard !isRecording, !isFinalizing, !isSaving else { return }
        isPreparingRecording = true
        cameraController.enableAudio { [weak self] enabled in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPreparingRecording = false
                guard enabled else {
                    self.alert = IdentifiedMessage(
                        title: "无法启用麦克风",
                        message: "相机麦克风输入未能启动。可重试、到系统设置检查权限，或取消后选择静音录制。",
                        retryLabel: "重试", secondaryLabel: "取消", action: .retryRecordingSetup
                    )
                    return
                }
                self.configureAudioSessionForRecording()
                self.actuallyStartRecording(includeAudio: true)
            }
        }
    }

    private func configureAudioSessionForRecording() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker])
        try? session.setActive(true)
    }

    private func actuallyStartRecording(includeAudio: Bool) {
        guard !isRecording, !isPreparingRecording, !isFinalizing, !isSaving else { return }
        guard cameraAccess == .authorized, isSessionRunning else {
            alert = IdentifiedMessage(
                title: "相机尚未就绪", message: "请等待取景画面恢复后再开始录制。",
                retryLabel: "重试", secondaryLabel: "取消", action: .retryCamera
            )
            return
        }
        guard let repository else { return }
        let audio = includeAudio && microphoneAccess == .authorized
        let size = format.orientedSize(portrait: orientation.isPortrait)
        let url = repository.recordingURL()
        let newRecorder = VideoRecorder(
            outputURL: url, width: size.width, height: size.height,
            fps: format.fps, includeAudio: audio
        )
        do {
            try newRecorder.start()
        } catch {
            alert = IdentifiedMessage(
                title: "无法开始录制",
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
            return
        }
        recorder = newRecorder
        recordingIncludeAudio = audio
        recordingIsSilent = !audio
        recordingStartHost = nil
        recordingSoundEvents = []
        recordingElapsed = 0
        runtimeNotice = nil
        isRecording = true
        logDiagnostic("开始录制 · \(format.shortTitle) · \(size.width)x\(size.height) · 音频=\(audio)")
    }

    func stopRecording() {
        isPreparingRecording = false
        guard isRecording || recorder != nil else {
            isFinalizing = false
            return
        }
        isRecording = false
        logDiagnostic(String(format: "停止录制 · 时长=%.2fs", recordingElapsed))
        guard let recorder else {
            isFinalizing = false
            return
        }
        isFinalizing = true
        recorder.finish { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleRecorderFinished(result)
            }
        }
    }

    private func handleRecorderFinished(_ result: Result<URL, HandVFXError>) {
        recorder = nil
        recordingStartHost = nil
        switch result {
        case .success(let url):
            logDiagnostic("录制封装完成 · 音效事件=\(recordingSoundEvents.count)")
            let events = recordingSoundEvents
            recordingSoundEvents = []
            if events.isEmpty {
                finishPreparedRecording(url)
            } else {
                // Export a mixed copy off the recording path; the last valid
                // microphone-only file remains available if mixing fails.
                Task { [weak self] in
                    do {
                        let mixed = try await AudioPostMixer.mix(videoURL: url, events: events)
                        self?.finishPreparedRecording(mixed, removeOriginal: url)
                    } catch {
                        self?.finishPreparedRecording(url)
                        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        self?.showToast("\(message)；已保留原声成片")
                    }
                }
            }
        case .failure(let error):
            isFinalizing = false
            recordingSoundEvents = []
            pendingRecordingURL = nil
            alert = IdentifiedMessage(title: error.title, message: error.message + "\n没有产生可保存的成片，请重新录制。")
        }
    }

    private func finishPreparedRecording(_ url: URL, removeOriginal: URL? = nil) {
        isFinalizing = false
        pendingRecordingURL = url
        if let removeOriginal {
            try? FileManager.default.removeItem(at: removeOriginal)
        }
        Task { [weak self] in
            await self?.saveRecordingToPhotos(url: url)
        }
    }

    func saveRecordingToPhotos(url: URL) async {
        guard FileManager.default.fileExists(atPath: url.path) else {
            isSaving = false
            alert = IdentifiedMessage(title: "成片已不存在", message: "待保存的视频已被移除，请重新录制。")
            return
        }
        isSaving = true
        do {
            try await PhotoSaver.saveVideo(at: url)
            photoAccess = PhotoSaver.authorizationStatus()
            isSaving = false
            pendingRecordingURL = nil
            try? FileManager.default.removeItem(at: url)
            logDiagnostic("已保存到系统相册")
            showToast("已保存到系统相册")
        } catch {
            photoAccess = PhotoSaver.authorizationStatus()
            isSaving = false
            pendingRecordingURL = url
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            alert = IdentifiedMessage(
                title: "尚未写入相册",
                message: message + "\n成片已保留在 App 内。可到系统设置允许“添加照片”，然后重试保存。",
                retryLabel: "重试保存", secondaryLabel: "取消", action: .retryRecording
            )
        }
    }

    func retryPendingRecording() {
        guard let url = pendingRecordingURL else { return }
        alert = nil
        Task { [weak self] in
            await self?.saveRecordingToPhotos(url: url)
        }
    }

    func retryRecordingSetup() {
        alert = nil
        switch microphoneAccess {
        case .authorized: beginRecordingWithAudio()
        case .notDetermined: requestMicrophoneThenRecord()
        default: showMicrophonePrompt = true
        }
    }

    func discardPendingRecording() {
        if let url = pendingRecordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        pendingRecordingURL = nil
        isSaving = false
        alert = nil
    }

    func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
