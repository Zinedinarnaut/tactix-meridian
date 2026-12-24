import Foundation
import Observation

enum CanvasTrigger {
    static func document(answer: String, prompt: String, manual: Bool = false) -> CanvasDocument? {
        let body = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        let explicit = prompt.range(of: #"(?i)\b(?:use|open|in|on|to|with|create|start)\s+(?:(?:a|the|new)\s+)*canvas\b"#, options: .regularExpression) != nil
        if !manual {
            guard !AtlasSearchQuery.looksSensitive(body),
                  prompt.range(of: #"(?i)\b(?:no canvas|without (?:a )?canvas|(?:do not|don't) (?:use|open) (?:a )?canvas)\b"#, options: .regularExpression) == nil
            else { return nil }
        }
        let blocks = MarkdownDocument(body).blocks.compactMap { block -> (String, String?)? in
            guard case .code(let language, let code, true) = block, !code.isEmpty else { return nil }
            return (code, language)
        }
        let long = body.count >= 1_200 || body.split(whereSeparator: \.isNewline).count >= 24
        let rawCode = body.range(of: #"^(?:import (?:\w+|[\{\*])|from \w+ import |(?:async )?(?:def |function )\w+\(|(?:public |private )?(?:func|struct|class|fn) \w+|#include |<!DOCTYPE html)"#, options: .regularExpression) != nil && body.contains("\n")
        guard manual || explicit || long || !blocks.isEmpty || rawCode else { return nil }
        let title = String((prompt.isEmpty ? body : prompt).prefix(72))
        if blocks.count == 1, let (code, language) = blocks.first, !long || code.count * 2 > body.count {
            let lang = language?.split(whereSeparator: \.isWhitespace).first.map { String($0.prefix(24)) }
            return CanvasDocument(title: title, text: code, language: lang ?? "code")
        }
        return CanvasDocument(title: title, text: body, language: rawCode ? "code" : nil)
    }
}

/// Only document IDs and titles are read for the picker. Each document and
/// its revision history lives in a separate authenticated profile record.
@MainActor @Observable final class CanvasLibrary {
    struct Entry: Identifiable, Codable {
        let id: UUID
        let title: String
        let date: Date
    }
    private let vault: EncryptedVault
    private let indexKey = "dot-canvas-library-v1"
    private(set) var items: [Entry] = []
    private(set) var documents: [UUID: CanvasDocument] = [:]
    private(set) var temporary: Set<UUID> = []
    var entries: [Entry] {
        let unsaved = temporary.compactMap { documents[$0] }.map { Entry(id: $0.id, title: $0.title, date: $0.updatedAt) }
        return (items + unsaved).sorted { $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date }
    }
    private(set) var error: String?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var dirty = Set<UUID>()
    @ObservationIgnored private var save: Task<Void, Never>?
    init(vault: EncryptedVault) { self.vault = vault }
    private func key(_ id: UUID) -> String { "dot-canvas-" + id.uuidString }

    @discardableResult func load() -> Bool {
        guard vault.state == .ready else { error = "Unlock this profile to open Canvas."; return false }
        if loaded { return true }
        do {
            items = try vault.read([Entry].self, key: indexKey) ?? []
            loaded = true
            error = nil
            return true
        } catch {
            self.error = "Couldn’t open your canvases. Existing documents are unchanged."
            return false
        }
    }

    func open(_ id: UUID) -> Bool {
        guard load() else { return false }
        if documents[id] != nil { return true }
        guard items.contains(where: { $0.id == id }),
              let doc = try? vault.read(CanvasDocument.self, key: key(id)), doc.id == id else {
            error = "This canvas couldn’t be read. The original file is untouched."
            return false
        }
        documents[id] = doc
        error = nil
        return true
    }

    func create(_ doc: CanvasDocument, persist: Bool) -> Bool {
        guard load(), documents[doc.id] == nil, !items.contains(where: { $0.id == doc.id }) else { return false }
        if !persist { temporary.insert(doc.id) }
        documents[doc.id] = doc
        if persist { dirty.insert(doc.id); flush() }
        return true
    }

    func keep(_ id: UUID) {
        guard documents[id] != nil, temporary.contains(id) else { return }
        dirty.insert(id)
        if flush() { temporary.remove(id) } else { dirty.remove(id) }
    }

    func update(_ doc: CanvasDocument) {
        guard documents[doc.id] != nil else { return }
        documents[doc.id] = doc
        guard !temporary.contains(doc.id) else { return }
        dirty.insert(doc.id)
        save?.cancel()
        save = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(420)) } catch { return }
            self?.flush()
        }
    }

    @discardableResult func flush() -> Bool {
        save?.cancel()
        save = nil
        guard !dirty.isEmpty else { return true }
        guard load() else { return false }
        do {
            var index = items
            for id in dirty {
                guard let doc = documents[id] else { continue }
                try vault.write(doc, key: key(id))
                index.removeAll { $0.id == id }
                index.append(Entry(id: id, title: doc.title, date: doc.updatedAt))
            }
            index.sort { $0.date > $1.date }
            try vault.write(index, key: indexKey)
            items = index
            dirty.removeAll()
            error = nil
            return true
        } catch {
            self.error = "Couldn’t save Canvas. Keep TACTIX Meridian open and retry."
            return false
        }
    }

    func discardTemporary(_ id: UUID) {
        if temporary.remove(id) != nil { documents[id] = nil }
    }

    func remove(_ id: UUID) {
        guard flush(), load(), items.contains(where: { $0.id == id }) else { return }
        let remaining = items.filter { $0.id != id }
        do {
            try vault.write(remaining, key: indexKey)
            do { try vault.remove(key: key(id)) }
            catch { try vault.write(items, key: indexKey); throw error }
            items = remaining
            documents[id] = nil
            error = nil
        } catch { self.error = "Couldn’t remove this canvas." }
    }
}

/// A completion targets the window that sent the message. No replay on
/// history load, scheduled work, streamed fragments or a different window.
@MainActor @Observable final class CanvasPresentation {
    var selected: UUID?
    private(set) var browsing = false
    private(set) var listNotice: String?
    var visible: Bool { selected != nil || browsing }
    var width: Double?
    func show(_ doc: CanvasDocument, in library: CanvasLibrary, persist: Bool = true) {
        guard library.flush() else { return }
        listNotice = nil
        if library.create(doc, persist: persist) {
            selected = doc.id
            browsing = false
        } else { browsing = true }
    }
    func reply(_ answer: String, prompt: String, library: CanvasLibrary, persist: Bool) {
        guard let document = CanvasTrigger.document(answer: answer, prompt: prompt) else { return }
        show(document, in: library, persist: persist)
    }
    // Handle document navigation on-device, before planning, search or page
    // sharing. Neither a title lookup nor a list needs the model or a tool.
    func handle(_ prompt: String, library: CanvasLibrary, persist: Bool, previous: @autoclosure () -> String?) -> Bool {
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?i)^(?:(?:please|can you|could you|would you)\s+)+"#, with: "", options: .regularExpression)
        guard request.localizedCaseInsensitiveContains("canvas"), !request.contains("\n") else { return false }
        if DotIntelligence.blank(request) {
            show(CanvasDocument(title: "Untitled", text: ""), in: library, persist: persist)
            return true
        }
        let text = request.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        func matches(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        func list(_ notice: String? = nil) {
            guard library.flush(), library.load() else { browsing = true; return }
            listNotice = notice
            browsing = true
        }
        if matches(#"^(?:put|move|open|edit|copy|show) (?:that|this|it|(?:the |your )?(?:last |previous )?(?:answer|reply|response)) (?:in|into|to|on) (?:a |the |a new )?canvas$"#) {
            if let answer = previous(), !AtlasSearchQuery.looksSensitive(answer),
               let doc = CanvasTrigger.document(answer: answer, prompt: "", manual: true) {
                show(doc, in: library, persist: persist)
            } else { list("There’s no recent reply available to edit.") }
            return true
        }
        if matches(#"^(?:list|show|view|open|find)(?: me)?(?: all)?(?: my| the)?(?: saved| recent)? (?:canvases|canvas library)$"#) {
            list()
            return true
        }
        let prefix = #"(?i)^(?:reopen|open|show|resume|continue|edit)(?: me)?(?: my| the)?(?: last| latest| most recent| previous| saved)? canvas\b"#
        guard let match = text.range(of: prefix, options: .regularExpression) else { return false }
        let remainder = String(text[match.upperBound...])
        guard remainder.range(of: #"(?i)^\s+(?:and|to|for|with|so|then)\s+"#, options: .regularExpression) == nil else { return false }
        let title = remainder
            .replacingOccurrences(of: #"(?i)^\s*(?:(?:named|called|titled|number)\s+|[#:] *)?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"“”"))
        guard library.flush(), library.load() else { browsing = true; return true }
        let entries = library.entries
        let chosen: CanvasLibrary.Entry?
        if title.isEmpty {
            chosen = entries.first
        } else if let number = Int(title) {
            chosen = number > 0 && number <= entries.count ? entries[number - 1] : nil
        } else {
            let found = entries.filter { $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }
            if found.count > 1 {
                list("Several canvases share that title. Ask for one by number.")
                return true
            }
            chosen = found.first
        }
        if let chosen, library.open(chosen.id) {
            selected = chosen.id
            browsing = false
            listNotice = nil
        } else {
            list(entries.isEmpty ? nil : "I couldn’t open that canvas. Try a number from the list.")
        }
        return true
    }
    func close() { selected = nil; browsing = false; listNotice = nil }
}
