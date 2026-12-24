import AVFoundation
import Observation

enum AssistantPageAction: String, CaseIterable, Identifiable {
    case summary = "Short summary"
    case explain = "Explain it simply"
    case checklist = "Make a checklist"
    case figures = "Extract key figures"
    case review = "Review claims"
    case study = "Make study cards"
    case explore = "Explore related ideas"

    var id: Self { self }
    var icon: String {
        switch self {
        case .summary: "text.alignleft"
        case .explain: "lightbulb"
        case .checklist: "checklist"
        case .figures: "number"
        case .review: "text.magnifyingglass"
        case .study: "rectangle.stack"
        case .explore: "globe"
        }
    }
    var prompt: String {
        switch self {
        case .summary:
            "Summarize this page in one or two sentences under 45 words. Skip headings and bullets."
        case .explain:
            "Explain this page in plain language. Define unfamiliar terms and give one short example."
        case .checklist:
            "Turn this page into a practical checklist. Include only steps, deadlines and prerequisites stated in the text. Say if it gives no instructions."
        case .figures:
            "Extract the key figures from this page into a small Markdown table with the value, unit, date and what it measures. Mark missing details clearly. Skip navigation and unrelated numbers."
        case .review:
            "Identify up to three important claims on this page. Pair each with the evidence the page actually provides and a question worth checking elsewhere. Do not imply external verification."
        case .study:
            "Make up to five study cards from this page. Give each a short question and a separate, precise answer based only on the excerpt."
        case .explore:
            "Suggest three useful questions to explore next based on this page and explain briefly why each matters."
        }
    }
}

/// The utterance identity keeps a late stop callback from clearing a new reply.
@MainActor @Observable
final class AssistantReader: NSObject, AVSpeechSynthesizerDelegate {
    private(set) var messageID: UUID?
    @ObservationIgnored private var current: ObjectIdentifier?
    @ObservationIgnored private lazy var speech: AVSpeechSynthesizer = {
        let speaker = AVSpeechSynthesizer()
        speaker.delegate = self
        return speaker
    }()

    func toggle(_ message: AssistantMessage) {
        let same = messageID == message.id
        stop()
        guard !same, message.role == .assistant, !message.isStreaming else { return }
        let text = MarkdownDocument(message.content).plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        current = ObjectIdentifier(utterance)
        messageID = message.id
        speech.speak(utterance)
    }

    func stop() {
        guard messageID != nil else { return }
        current = nil
        messageID = nil
        speech.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(utterance))
    }

    nonisolated private func finished(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, self.current == id else { return }
            self.current = nil
            self.messageID = nil
        }
    }
}
