import AVFoundation
import Foundation

@MainActor protocol DotCallInput: AnyObject {
    func listen(onDevice: Bool, event: @escaping (DictationService.Event) -> Void)
    func stop()
}

extension DictationService: DotCallInput {}

@MainActor protocol DotCallOutput: AnyObject {
    func speak(_ text: String, completion: @escaping (Bool) -> Void)
    func stop()
}

@MainActor final class DotCallSpeech: NSObject, DotCallOutput, AVSpeechSynthesizerDelegate {
    private lazy var speaker: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()
    private var current: AVSpeechUtterance?
    private var completion: ((Bool) -> Void)?

    static func spokenText(_ source: String) -> String {
        let text = MarkdownDocument(source).blocks.map { block in
            switch block {
            case .code: "I’ve put the code in chat."
            case .table: "I’ve put the table in chat."
            default: block.plainText
            }
        }.joined(separator: "\n")
            .replacingOccurrences(of: #"https?://\S+"#, with: "a link in chat", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > 1_500 else { return text }
        let excerpt = text.prefix(1_500)
        let cut = excerpt.lastIndex(where: { ".?!".contains($0) }) ?? excerpt.lastIndex(of: " ") ?? excerpt.index(before: excerpt.endIndex)
        return String(excerpt[...cut]) + " The rest is in chat."
    }

    func speak(_ text: String, completion: @escaping (Bool) -> Void) {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier.replacingOccurrences(of: "_", with: "-"))
        current = utterance
        self.completion = completion
        speaker.speak(utterance)
    }

    func stop() {
        guard current != nil else { return }
        current = nil
        completion = nil
        speaker.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        complete(ObjectIdentifier(utterance), success: true)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        complete(ObjectIdentifier(utterance), success: false)
    }

    private nonisolated func complete(_ id: ObjectIdentifier, success: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let current, ObjectIdentifier(current) == id else { return }
            let callback = completion
            self.current = nil
            completion = nil
            callback?(success)
        }
    }
}
