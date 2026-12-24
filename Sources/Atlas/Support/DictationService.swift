import AppKit
import Speech
import AVFoundation
import Accelerate
import Observation

@MainActor @Observable final class DictationService {
    enum Event {
        case listening, text(String), level(Double), finished, failed(String)
    }

    private(set) var isRecording = false
    var error: String?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var changes: NSObjectProtocol?

    func toggle(onText: @escaping (String) -> Void) {
        if isRecording { stop(); return }
        listen(onDevice: false) { event in
            if case .text(let text) = event { onText(text) }
        }
    }

    /// A call uses local recognition only. Ordinary one-shot dictation retains
    /// its system recognition policy and never enables the level meter.
    func listen(onDevice: Bool, event: @escaping (Event) -> Void) {
        stop()
        error = nil
        let token = session
        Task { [weak self] in
            var speech = SFSpeechRecognizer.authorizationStatus()
            if speech == .notDetermined {
                speech = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
                }
            }
            guard self?.session == token else { return }
            guard speech == .authorized else {
                self?.fail("Enable Speech Recognition for TACTIX Meridian in System Settings.", event)
                return
            }
            let microphone = await AVCaptureDevice.requestAccess(for: .audio)
            guard let self, self.session == token else { return }
            guard microphone else {
                self.fail("Enable microphone access for TACTIX Meridian in System Settings.", event)
                return
            }
            guard !onDevice || NSApp.isActive else {
                self.fail("Return to TACTIX Meridian to start the call.", event)
                return
            }
            self.start(onDevice: onDevice, event: event)
        }
    }

    private func start(onDevice: Bool, event: @escaping (Event) -> Void) {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            fail("Dictation is unavailable right now.", event)
            return
        }
        guard !onDevice || recognizer.supportsOnDeviceRecognition else {
            fail("This language needs on-device speech recognition. Check the Dictation language in System Settings → Keyboard.", event)
            return
        }
        let token = session
        let audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { fail("No microphone is available.", event); return }
        let speechRequest = SFSpeechAudioBufferRecognitionRequest()
        speechRequest.shouldReportPartialResults = true
        if onDevice {
            speechRequest.requiresOnDeviceRecognition = true
            speechRequest.taskHint = .dictation
        }
        Self.tap(input: input, request: speechRequest, metering: onDevice) { [weak self] value in
            guard self?.session == token else { return }
            event(.level(value))
        }
        do {
            audioEngine.prepare()
            try audioEngine.start()
            self.recognizer = recognizer
            engine = audioEngine
            request = speechRequest
            isRecording = true
            changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                              object: audioEngine, queue: nil) { [weak self] _ in
                // Never tear down the audio engine synchronously on its I/O queue.
                Task { @MainActor in
                    guard self?.session == token else { return }
                    self?.fail("The audio device changed. Check your microphone and try again.", event)
                }
            }
            task = recognizer.recognitionTask(with: speechRequest) { [weak self] result, failure in
                let final = result?.isFinal == true
                let text = result?.bestTranscription.formattedString
                Task { @MainActor in
                    guard let self, self.session == token else { return }
                    if let text { event(.text(text)) }
                    guard self.session == token else { return }
                    if failure != nil { self.fail("Speech recognition stopped. Check your microphone and try again.", event) }
                    else if final { self.stop(); event(.finished) }
                }
            }
            event(.listening)
        } catch {
            input.removeTap(onBus: 0)
            audioEngine.stop()
            fail("The microphone couldn’t start. Check your sound input in System Settings.", event)
        }
    }

    private nonisolated static func tap(input: AVAudioInputNode, request: SFSpeechAudioBufferRecognitionRequest,
                                        metering: Bool, level: @escaping @MainActor (Double) -> Void) {
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            request.append(buffer)
            guard metering, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var rms: Float = 0
            vDSP_rmsqv(samples, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            let amount = min(1, max(0, (20 * log10(max(0.0001, Double(rms))) + 54) / 42))
            Task { @MainActor in level(amount) }
        }
    }

    private func fail(_ message: String, _ event: (Event) -> Void) {
        stop()
        error = message
        event(.failed(message))
    }

    func stop() {
        session = UUID()
        if let changes { NotificationCenter.default.removeObserver(changes); self.changes = nil }
        if let engine { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        engine = nil
        isRecording = false
    }
}
