import Foundation
import WebKit

extension PhoneBrowserStore {
    /// Uses WebKit's native text search; completion is ignored if the active
    /// tab/page changed while WebKit was finding the result.
    func findOnPage(_ query: String, backwards: Bool = false) async -> Bool? {
        let tab = selectedTab, url = selectedTab.url
        guard isProfileActive, !tab.isHome, let web = tab.webView, !query.isEmpty else { return nil }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards; configuration.wraps = true; configuration.caseSensitive = false
        guard let result = try? await web.find(query, configuration: configuration) else { return nil }
        guard !Task.isCancelled, isProfileActive, selection == tab.id, selectedTab.url == url, tab.webView === web else { return nil }
        return result.matchFound
    }
    func presentFindOnPage(query: String = "") async {
        let tab = selectedTab, url = selectedTab.url
        guard isProfileActive, !tab.isHome, let web = tab.webView else { return }
        web.isFindInteractionEnabled = true
        if !query.isEmpty { _ = await findOnPage(query) }
        guard !Task.isCancelled, isProfileActive, selection == tab.id, selectedTab.url == url, tab.webView === web else { return }
        if !query.isEmpty { web.findInteraction?.searchText = query }
        web.findInteraction?.presentFindNavigator(showingReplace: false)
    }
    /// Reloads only a known clean GET page. It never replays a submitted form
    /// or discards an edited/unknown page merely to change its presentation.
    @discardableResult func requestDesktopSite(_ enabled: Bool) async -> Bool {
        let tab = selectedTab, url = selectedTab.url
        guard isProfileActive else { return false }
        if tab.requestsDesktopSite == enabled { return true }
        if tab.isHome { tab.requestsDesktopSite = enabled; saveSession(); return true }
        guard let web = tab.webView, !web.isLoading, tab.lastNavigationWasSafeGET else {
            error = "Finish loading this page before changing its layout. Submitted forms won't be replayed."
            return false
        }
        let flags: [String: Any]? = await withCheckedContinuation { continuation in
            web.evaluateJavaScript("window.__ctosResourceState?.()", in: nil, in: .defaultClient) { result in
                switch result {
                case .success(let value): continuation.resume(returning: value as? [String: Any])
                case .failure: continuation.resume(returning: nil)
                }
            }
        }
        guard !Task.isCancelled, isProfileActive, selection == tab.id, tab.url == url, tab.webView === web else { return false }
        guard PhonePageActionPolicy.canChangeLayout(isLoading: web.isLoading || tab.isLoading,
            safeGET: tab.lastNavigationWasSafeGET, dirty: flags?["dirty"] as? Bool ?? true,
            known: flags?["known"] as? Bool ?? false) else {
            error = "This page may contain unsaved changes. Open it in a new tab to request another layout."
            return false
        }
        tab.requestsDesktopSite = enabled; tab.interactionState = nil
        tab.scroll = web.scrollView.contentOffset
        saveSession(); reloadOrStop()
        return true
    }
    /// A fresh GET copy is the explicit fallback for pages that cannot be
    /// safely reloaded. The original tab, edits and POST state stay untouched.
    func openLayoutCopy(url: String, desktop: Bool, sourceTabID: UUID, privateMode: Bool) {
        guard isProfileActive, selection == sourceTabID, isPrivate == privateMode, selectedTab.url == url,
              let value = URL(string: url), ["http", "https"].contains(value.scheme?.lowercased() ?? ""),
              value.host != nil, value.user == nil, value.password == nil else { return }
        newTab()
        selectedTab.requestsDesktopSite = desktop
        navigate(url)
    }
}
