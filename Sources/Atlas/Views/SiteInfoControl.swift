import AppKit
import SwiftUI

/// Both the local page reader and assistant must agree before a page can
/// be attached. A child hostname cannot silently lift a parent's restriction.
@MainActor struct SiteVisibility {
    let store: BrowserStore
    let assistant: AssistantStore
    private var url: String { store.selectedTab.url }
    private var host: String { AssistantConfiguration.normalizedHost(store.selectedTab.host) }

    var editable: Bool {
        !store.isPrivate && store.selectedTab.isWebsite && !host.isEmpty
            && ["http", "https"].contains(URL(string: url)?.scheme?.lowercased() ?? "")
            && store.library.storageAvailable && assistant.storageAvailable
            && assistant.configuration.pageContextEnabled
    }

    var allowed: Bool {
        editable && store.library.canRead(url) && assistant.configuration.allowsPageContext(for: url)
    }

    var parentRestriction: String? {
        let blocked = store.library.blockedDomains.union(assistant.configuration.disabledContextHosts)
        return blocked.map(AssistantConfiguration.normalizedHost)
            .filter { !$0.isEmpty && host.hasSuffix("." + $0) }.min { $0.count < $1.count }
    }

    func setAllowed(_ value: Bool) {
        guard editable, !value || parentRestriction == nil else { return }
        store.library.setVisibility(host: host, allowed: value)
        assistant.setPageVisibility(value, for: host)
    }
}

struct SiteInfoControl: View {
    var store: BrowserStore
    var assistant: AssistantStore
    @State private var visibilityOpen = false
    @State private var settingsOpen = false
    @State private var isOpen = false
    @State private var certificateOpen = false
    @State private var cookiesOpen = false
    @State private var security: [String: Any] = [:]
    @State private var cookieCount: Int?
    @State private var cookieError: String?
    @State private var passkeyWindowError = false
    @State private var requestID = UUID()
    @Environment(\.openWindow) private var openWindow

    private var scheme: String { URL(string: store.selectedTab.url)?.scheme?.lowercased() ?? "" }
    private var host: String { store.selectedTab.host }
    private var isWebAddress: Bool { ["https", "http"].contains(scheme) }
    private var secure: Bool { security["status"] as? String == "secure" && security["url"] as? String == store.selectedTab.url }
    private var validCertificate: Bool { security["certificateValid"] as? Bool == true && security["url"] as? String == store.selectedTab.url }
    private var visibility: SiteVisibility { .init(store: store, assistant: assistant) }
    private var currentSecurity: [String: Any] {
        let details = store.selectedTab.webView?.siteSecurityInfo as? [String: Any] ?? [:]
        return details["url"] as? String == store.selectedTab.url ? details : [:]
    }

    var body: some View {
        ChromeButton(icon: "slider.horizontal.2", label: "Site information", active: isOpen) { isOpen.toggle() }
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { siteInformation }
            .onChange(of: isOpen) { _, open in
                requestID = UUID(); certificateOpen = false; cookiesOpen = false
                cookieCount = nil; cookieError = nil
                passkeyWindowError = false; visibilityOpen = false; settingsOpen = false
                security = open ? currentSecurity : [:]
            }
            .onChange(of: store.selectedTab.isLoading) { _, loading in
                if isOpen {
                    security = currentSecurity
                    requestID = UUID(); cookieCount = nil; cookieError = nil
                    if !loading && cookiesOpen { loadCookieCount() }
                }
            }
            .onChange(of: store.selection) { isOpen = false }
            .onChange(of: store.selectedTab.url) { isOpen = false }
    }

    private var siteInformation: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: secure ? "lock" : "info.circle").font(.system(size: 15)).frame(width: 17)
                Text(connectionTitle).font(.system(size: 13, weight: .medium)).lineLimit(2)
                Spacer(minLength: 5)
                if secure { Image(systemName: "checkmark").font(.system(size: 14, weight: .medium)) }
            }
            .foregroundStyle(secure ? Color(nsColor: .systemGreen) : Color.primary)
            .padding(.horizontal, 15).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(secure ? Color.green.opacity(0.055) : Color.primary.opacity(0.025))
            .help(host)
            .accessibilityValue(host)
            Rectangle().fill(secure ? Color.green.opacity(0.22) : AtlasTheme.line).frame(height: 0.5)
            VStack(spacing: 0) {
                if isWebAddress, let blocked = security["shieldBlocked"] as? NSNumber {
                    SiteInformationRow(title: "Ads & trackers", icon: "shield.lefthalf.filled",
                                       detail: "\(blocked.intValue) blocked")
                        .help("Requests blocked on this page. MEN also restricts cross-site cookies.")
                        .task {
                            while !Task.isCancelled {
                                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                                let latest = currentSecurity
                                if latest["shieldBlocked"] as? NSNumber != security["shieldBlocked"] as? NSNumber {
                                    security = latest
                                }
                            }
                        }
                }
                Button { visibilityOpen.toggle() } label: {
                    SiteInformationRow(title: "Dot page visibility", icon: "sparkles", disclosure: true, active: visibilityOpen)
                }.buttonStyle(.plain).disabled(!visibility.editable).help(visibilityDetail)
                    .accessibilityValue(visibility.allowed ? "Allowed" : "Not Allowed")
                    .popover(isPresented: $visibilityOpen, arrowEdge: .trailing) { visibilityMenu }
                if !visibility.editable {
                    Text(visibilityDetail).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.bottom, 7)
                }
                Divider().padding(.vertical, 5)
                Button { certificateOpen.toggle(); cookiesOpen = false } label: {
                    SiteInformationRow(title: validCertificate ? "Certificate is valid" : "Connection details", icon: "doc.text", active: certificateOpen)
                }.buttonStyle(.plain)
                if certificateOpen {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(host).font(.system(size: 12, weight: .medium)).textSelection(.enabled)
                        certificateDetails
                        Button("Copy URL", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(store.selectedTab.url, forType: .string)
                            isOpen = false
                        }.buttonStyle(.plain).foregroundStyle(store.atlasAccent)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                }
                if isWebAddress {
                    Button { cookiesOpen.toggle(); certificateOpen = false; if cookiesOpen { loadCookieCount() } } label: {
                        SiteInformationRow(title: "Cookies and site data", icon: "curlybraces", active: cookiesOpen)
                    }.buttonStyle(.plain)
                    if cookiesOpen {
                        VStack(alignment: .leading, spacing: 6) {
                            if let cookieCount { Text("\(cookieCount) \(cookieCount == 1 ? "cookie" : "cookies") available to this page") }
                            else if let cookieError { Text(cookieError) }
                            else { HStack(spacing: 8) { ProgressView().controlSize(.mini); Text("Checking site cookies…") } }
                            Text("Website data stays in this browser profile on this Mac. It is separate from account sync.")
                        }.font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                }
                Button { settingsOpen.toggle() } label: {
                    SiteInformationRow(title: "Site settings", icon: "gearshape", disclosure: true, active: settingsOpen)
                }.buttonStyle(.plain)
                    .popover(isPresented: $settingsOpen, arrowEdge: .trailing) { siteSettings }
            }.padding(6)
        }.frame(width: 260).background(AtlasTheme.canvas)
    }

    private var siteSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: showSettings) {
                SiteInformationRow(title: "Page permissions…", icon: "gearshape")
            }.buttonStyle(.plain)
            if secure && !store.isPrivate && !store.selectedTab.isLoading {
                Button {
                    if store.selectedTab.webView?.openWebsiteAuthenticationWindow() == true {
                        isOpen = false
                    } else {
                        passkeyWindowError = true
                    }
                } label: {
                    SiteInformationRow(title: "Open for passkeys", icon: "key.horizontal")
                }.buttonStyle(.plain)
                    .help("Open this website in a Chromium window for phone passkeys and security keys.")
                if passkeyWindowError {
                    Text("Couldn’t open the site for passkeys. Try again after the page loads.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
        }.padding(6).frame(width: 235).background(AtlasTheme.canvas)
    }

    private var visibilityMenu: some View {
        VStack(alignment: .leading, spacing: 1) {
            visibilityOption(true).disabled(visibility.parentRestriction != nil)
            visibilityOption(false)
            Divider().padding(.vertical, 5)
            if let parent = visibility.parentRestriction {
                Text("Visibility is off for \(parent) and its subdomains.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                Button("Manage disabled sites…", action: showSettings)
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(store.atlasAccent).padding(8)
            } else {
                Text("When disabled, Dot can’t read this site or its subdomains.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.bottom, 4)
            }
        }.padding(6).frame(width: 204).background(AtlasTheme.canvas)
    }

    private func visibilityOption(_ allowed: Bool) -> some View {
        let selected = allowed == visibility.allowed
        return Button {
            visibility.setAllowed(allowed)
            visibilityOpen = false
        } label: {
            HStack {
                Text(allowed ? "Allowed" : "Not Allowed").font(.system(size: 13))
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 15)) }
            }.padding(.horizontal, 8).frame(height: 33)
                .background(selected ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var connectionTitle: String {
        if secure { return "Connection is secure" }
        if scheme == "http" { return "Connection is not encrypted" }
        if security["status"] as? String == "insecure" { return "Connection is not fully secure" }
        if scheme == "https" { return "Checking secure connection" }
        return "Browser page"
    }
    private var certificateDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if security["hasCertificate"] as? Bool == true {
                if let subject = security["subject"] as? String, !subject.isEmpty { detail("Issued to", subject) }
                if let issuer = security["issuer"] as? String, !issuer.isEmpty { detail("Issued by", issuer) }
                if let from = security["validFrom"] as? Date { detail("Valid from", from.formatted(date: .abbreviated, time: .omitted)) }
                if let to = security["validTo"] as? Date { detail("Expires", to.formatted(date: .abbreviated, time: .omitted)) }
                if !secure { Text("Chromium has not reported a fully secure connection for this page.") }
            } else { Text(scheme == "http" ? "HTTP does not encrypt this connection or provide a TLS certificate." : "Certificate information is available after the website finishes connecting.") }
        }.font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(label).fontWeight(.medium); Text(value).textSelection(.enabled) }
    }
    private var visibilityDetail: String {
        if store.isPrivate { return "Page assistance is off in this private window." }
        if !isWebAddress { return "Page assistance is available on websites." }
        if !store.library.storageAvailable || !assistant.storageAvailable { return "Unlock local storage to manage site visibility." }
        if !assistant.configuration.pageContextEnabled { return "Page context is turned off in Settings." }
        return visibility.allowed ? "Dot can read this site when you ask for help." : "Dot cannot read this site or save new browser notes from it."
    }
    private func showSettings() {
        isOpen = false
        BrowserCommandTarget.shared.presentSettings(.browsing, from: store, using: openWindow)
    }
    private func loadCookieCount() {
        guard let view = store.selectedTab.webView else { cookieError = "This page has not connected yet."; return }
        let token = UUID(); requestID = token
        let url = store.selectedTab.url
        cookieCount = nil; cookieError = nil
        view.getSiteCookieCount { count, error in
            guard isOpen, cookiesOpen, requestID == token, store.selectedTab.webView === view, store.selectedTab.url == url else { return }
            if error != nil { cookieError = "Site cookies could not be read. Try again after the page loads." }
            else { cookieCount = count }
        }
    }
}

private struct SiteInformationRow: View {
    var title: String
    var icon: String
    var detail: String?
    var disclosure = false
    var active = false
    @State private var hovered = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).frame(width: 17).foregroundStyle(.primary.opacity(0.86))
            Text(title).font(.system(size: 13))
            Spacer(minLength: 7)
            if let detail { Text(detail).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary) }
            if disclosure { Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary) }
        }.padding(.horizontal, 9).frame(height: 34)
            .background(hovered || active ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: AtlasMetrics.cornerRadius))
            .contentShape(Rectangle()).onHover { hovered = $0 }
    }
}
