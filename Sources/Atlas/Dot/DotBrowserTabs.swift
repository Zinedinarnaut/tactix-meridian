import Foundation
import Observation

/// Window-local. Nothing here is part of Atlas's regular tab archives or sync.
@MainActor @Observable final class DotBrowserTabs {
    static let limit = 4
    private(set) var items: [DotBrowserSession] = []
    private(set) var selected: DotBrowserSession?
    private(set) var isPresented = false
    private(set) var hasControl = true
    var expanded = false

    private var access: DotBrowserAccess?
    @ObservationIgnored private var skillReader: Task<DotSkillBrowserPage, Error>?
    var connected: Bool { access?.current() == true }
    var owner: DotBrowserAccess.Owner? { access?.owner }
    var canAdd: Bool { items.count < Self.limit }

    func bind(_ link: DotBrowserAccess?) {
        guard owner != link?.owner else { return }
        closeAll()
        access = link
    }

    /// The profile button reopens the same session. Opening a source preserves
    /// the previous document and never hands a user-controlled session back.
    @discardableResult func open(_ url: URL? = nil) -> Bool {
        if let url, !DotBrowserPolicy.allowed(url) { return false }
        guard url == nil || (connected && hasControl) else { return false }
        guard let selected else { return add(url) }
        if let url { return add(url) }
        isPresented = true
        selected.show(assistantControl: hasControl)
        return true
    }

    /// A chat instruction navigates the visible desktop. Takeover is sticky
    /// across reconnects and added tabs. Blocked instructions are discarded.
    @discardableResult func openForDot(_ url: URL) -> Bool {
        guard hasControl, connected, DotBrowserPolicy.allowed(url) else { return false }
        guard let selected else { return add(url) }
        resume()
        return selected.open(url)
    }

    @discardableResult func add(_ url: URL? = nil) -> Bool {
        guard canAdd, url == nil || (hasControl && connected && DotBrowserPolicy.allowed(url)) else { return false }
        let session = DotBrowserSession(access: access)
        items.append(session)
        select(session)
        if let url { session.open(url) }
        return true
    }

    func select(_ session: DotBrowserSession) {
        guard items.contains(where: { $0 === session }) else { return }
        if selected !== session {
            selected?.hide()
            selected = session
        }
        resume()
    }

    func takeOver() {
        guard hasControl else { return }
        hasControl = false
        cancelSkillReader()
        selected?.setControl(false)
    }

    func giveBack() {
        hasControl = true
        selected?.setControl(true)
    }

    func resume() {
        guard let selected else { return }
        isPresented = true
        selected.show(assistantControl: hasControl)
    }

    func suspend() {
        selected?.hide()
    }

    func hide() {
        isPresented = false
        expanded = false
        suspend()
    }

    func close(_ session: DotBrowserSession) {
        guard let index = items.firstIndex(where: { $0 === session }) else { return }
        session.reset()
        items.remove(at: index)
        guard selected === session else { return }
        selected = nil
        if items.isEmpty { closeAll() }
        else { select(items[min(index, items.count - 1)]) }
    }

    func closeAll() {
        cancelSkillReader()
        for item in items { item.reset() }
        items.removeAll()
        selected = nil
        hasControl = true
        hide()
    }

    func reset() { closeAll() }

    private func cancelSkillReader() {
        skillReader?.cancel()
        skillReader = nil
    }

    /// Only called after the user reviews a destination. A control handoff,
    /// even a brief one, invalidates a pending result for this window.
    func readForSkill(_ url: URL, cloud: DotCloudStore) async throws -> DotSkillBrowserPage {
        try Task.checkCancellation()
        guard hasControl else { throw AssistantError.api("Return browser control to Dot before reading a page.") }
        guard let access, access.current(), access.owner == cloud.browserOwner else {
            throw AssistantError.api("Sign in and allow network access for the cloud browser to read a page.")
        }
        guard DotSkillBrowserPage.allowed(url) else { throw AssistantError.api("Choose a public HTTPS page.") }
        guard skillReader == nil else { throw AssistantError.api("Finish reading the current page first.") }
        let id = UUID()
        let reader = try cloud.skillReader(url, session: id, owner: access.owner)
        skillReader = reader
        defer { if skillReader == reader { skillReader = nil } }
        let result = await withTaskCancellationHandler {
            await reader.result
        } onCancel: { reader.cancel() }
        // A cancelled request still needs an independent cleanup task. A
        // network revocation handles its own cleanup using the old owner.
        await Task { await access.close(id) }.value
        try Task.checkCancellation()
        guard skillReader == reader, hasControl, access.current() else { throw CancellationError() }
        do { return try result.get() }
        catch is CancellationError { throw CancellationError() }
        catch let error as AssistantError { throw error }
        catch { throw AssistantError.api(DotBrowserSession.describe(error)) }
    }
}
