import SwiftUI
import AVFoundation
import Speech

@MainActor
final class AssistantVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Phase { case idle, requesting, listening, finishing }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = ""
    @Published private(set) var denied = false
    @Published private(set) var speaking = false
    var busy: Bool { phase != .idle }
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private let speaker = AVSpeechSynthesizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var generation = UUID()
    private var timeout: Task<Void, Never>?
    private var installed = false
    private var hasText = false
    private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var utterance: AVSpeechUtterance?

    override init() {
        super.init()
        speaker.delegate = self
    }

    func listen(write: @escaping (String) -> Void) {
        guard !busy else { finish(); return }
        stopSpeaking()
        denied = false
        hasText = false
        let token = UUID()
        generation = token
        phase = .requesting
        message = "正在准备麦克风…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Only request permissions which have not already been resolved.
            let allowed: Bool
            if AVAudioApplication.shared.recordPermission == .undetermined {
                allowed = await AVAudioApplication.requestRecordPermission()
            } else {
                allowed = AVAudioApplication.shared.recordPermission == .granted
            }
            guard self.generation == token else { return }
            guard allowed else {
                self.denied = true
                self.stop("请在系统设置中允许使用麦克风。")
                return
            }
            let status = await Self.speechPermission()
            guard self.generation == token else { return }
            guard status == .authorized else {
                self.denied = true
                self.stop(status == .restricted ? "此设备限制语音识别，可使用系统键盘听写。" : "请在系统设置中允许语音识别。")
                return
            }
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) else {
                self.stop("普通话语音识别暂不可用，可使用系统键盘听写。")
                return
            }
            self.recognizer = recognizer
            let local = recognizer.supportsOnDeviceRecognition
            guard local || recognizer.isAvailable else {
                self.stop("语音识别暂不可用，请联网重试或使用系统键盘听写。")
                return
            }
            self.beginRecognition(recognizer, token: token, local: local, retry: false, write: write)
        }
    }

    private nonisolated static func speechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        let status = SFSpeechRecognizer.authorizationStatus()
        if status != .notDetermined { return status }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private func beginRecognition(_ recognizer: SFSpeechRecognizer, token: UUID, local: Bool, retry: Bool,
                                  write: @escaping (String) -> Void) {
        do {
            try record(recognizer, token: token, local: local, retry: retry, write: write)
        } catch {
            let ns = error as NSError
            stop("无法启动麦克风，请检查音频设备后重试（\(ns.code)）。")
        }
    }

    private func record(_ recognizer: SFSpeechRecognizer, token: UUID, local: Bool, retry: Bool,
                        write: @escaping (String) -> Void) throws {
        let audio = AVAudioSession.sharedInstance()
        previousAudio = (audio.category, audio.mode, audio.categoryOptions)
        // A fresh engine after activating the session avoids stale route/format state.
        try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audio.setActive(true)
        let engine = AVAudioEngine()
        self.engine = engine
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, audio.isInputAvailable else {
            throw URLError(.resourceUnavailable)
        }
        let buffer = SFSpeechAudioBufferRecognitionRequest()
        buffer.shouldReportPartialResults = true
        buffer.requiresOnDeviceRecognition = local
        buffer.taskHint = .dictation
        request = buffer
        recognition = Self.startTask(recognizer, request: buffer) { [weak self] text, final, code in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if let text, !text.isEmpty {
                    self.hasText = true
                    write(text)
                }
                if final {
                    self.stop(self.hasText ? "请核对文字后发送。" : "未识别到语音，请重试。")
                } else if let code {
                    // Some devices advertise local capability before its assets are ready.
                    // Never resend captured audio; a new, visibly labelled session starts.
                    if local && !retry && !self.hasText && self.phase == .listening && recognizer.isAvailable {
                        self.stop()
                        self.recognizer = recognizer
                        self.hasText = false
                        let next = UUID()
                        self.generation = next
                        self.phase = .requesting
                        self.beginRecognition(recognizer, token: next, local: false, retry: true, write: write)
                    } else {
                        self.stop(self.hasText ? "已保留识别文字，请核对后发送。" : "语音识别失败（\(code)），请重试或使用系统键盘听写。")
                    }
                }
            }
        }
        Self.installInput(input, request: buffer)
        installed = true
        engine.prepare()
        try engine.start()
        phase = .listening
        message = local ? "正在本机识别普通话…" : (retry ? "本机识别不可用，已切换 Apple 在线识别，请重新说话…" : "正在使用 Apple 在线语音识别…")
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(55)) } catch { return }
            guard let self, self.generation == token else { return }
            self.finish()
        }
    }

    // Both system callbacks are created outside the UI actor.
    private nonisolated static func startTask(_ recognizer: SFSpeechRecognizer,
                                              request: SFSpeechAudioBufferRecognitionRequest,
                                              handler: @escaping @Sendable (String?, Bool, Int?) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            handler(result?.bestTranscription.formattedString, result?.isFinal == true, (error as NSError?)?.code)
        }
    }

    private nonisolated static func installInput(_ input: AVAudioInputNode,
                                                 request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { pcm, _ in request.append(pcm) }
    }

    private func endAudio() {
        if let engine {
            if engine.isRunning { engine.stop() }
            if installed { engine.inputNode.removeTap(onBus: 0) }
            engine.reset()
        }
        engine = nil
        installed = false
        request?.endAudio()
        request = nil
        if let previousAudio {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(previousAudio.0, mode: previousAudio.1, options: previousAudio.2)
            self.previousAudio = nil
        }
    }

    func finish() {
        if phase == .requesting { stop("已取消语音输入。"); return }
        guard phase == .listening else { return }
        phase = .finishing
        message = "正在整理文字…"
        endAudio()
        recognition?.finish()
        timeout?.cancel()
        let token = generation
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.generation == token else { return }
            self.stop(self.hasText ? "请核对文字后发送。" : "未识别到语音，请重试或使用系统键盘听写。")
        }
    }

    func stop(_ notice: String = "") {
        generation = UUID()
        timeout?.cancel()
        timeout = nil
        endAudio()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        phase = .idle
        message = notice
        stopSpeaking()
    }

    func read(_ text: String) {
        guard !busy, !text.isEmpty else { return }
        stopSpeaking()
        let line = AVSpeechUtterance(string: text)
        line.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        line.rate = 0.49
        utterance = line
        speaking = true
        speaker.speak(line)
    }

    func stopSpeaking() {
        if speaking { speaker.stopSpeaking(at: .immediate) }
        speaking = false
        utterance = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.utterance, ObjectIdentifier(current) == id else { return }
            self.speaking = false
            self.utterance = nil
        }
    }
}
