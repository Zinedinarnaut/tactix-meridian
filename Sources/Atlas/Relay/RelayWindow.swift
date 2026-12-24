import SwiftUI
import WebKit

private enum RelayFocusKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var relayFocus: (() -> Void)? {
        get { self[RelayFocusKey.self] }
        set { self[RelayFocusKey.self] = newValue }
    }
}

@MainActor struct RelayWindow: View {
    @StateObject private var session = RelayBrowser()
    @State private var input = ""
    @State private var reconnect = UUID()
    @State private var details = false
    @FocusState private var editing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ChromeButton(icon: "chevron.left", label: "Back") { session.browser?.goBack() }
                    .disabled(session.browser?.canGoBack != true)
                ChromeButton(icon: "chevron.right", label: "Forward") { session.browser?.goForward() }
                    .disabled(session.browser?.canGoForward != true)
                ChromeButton(icon: session.loading ? "xmark" : "arrow.clockwise", label: session.loading ? "Stop" : "Reload") {
                    if session.loading { session.browser?.stopLoading() }
                    else if !session.address.isEmpty { session.visit(session.address) }
                    else { reconnect = UUID() }
                }.keyboardShortcut("r")
                HStack(spacing: 8) {
                    Image(systemName: "network").foregroundStyle(.secondary)
                    TextField("Search or enter an HTTPS address", text: $input)
                        .textFieldStyle(.plain).focused($editing).onSubmit {
                            session.visit(input)
                            editing = false
                        }
                        .disabled(session.browser == nil)
                }
                .padding(.horizontal, 12).frame(height: 32)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(editing ? Color.accentColor : .clear))
                .frame(maxWidth: 850).frame(maxWidth: .infinity)
                Button { details.toggle() } label: {
                    HStack(spacing: 6) {
                        Circle().fill(session.browser != nil ? Color.green : .secondary).frame(width: 7, height: 7)
                        Text("Relay").font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.down").font(.system(size: 9))
                    }.padding(7).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .popover(isPresented: $details, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 11) {
                        Label(session.browser == nil ? "Disconnected" : "Connected to the relay", systemImage: "network")
                            .font(.headline)
                        Text("This window uses one encrypted relay. Sites see the relay’s public IP. Other browser windows keep their normal connection.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("End session") { session.close(); dismiss() }.buttonStyle(SettingsActionButtonStyle())
                    }.padding(16).frame(width: 270)
                }
            }.padding(.leading, 82).padding(.trailing, 12).frame(height: 52)
            Divider()
            if let error = session.error, session.browser != nil {
                Label(error, systemImage: "exclamationmark.circle").font(.callout)
                    .frame(maxWidth: .infinity).padding(9).background(.orange.opacity(0.1))
            }
            ZStack {
                if let view = session.browser {
                    RelayPage(web: view).id(ObjectIdentifier(view))
                        .opacity(session.address.isEmpty ? 0 : 1)
                }
                if session.address.isEmpty {
                    VStack(spacing: 14) {
                        HStack(spacing: 10) {
                            pathIcon("laptopcomputer")
                            line
                            pathIcon("server.rack")
                            line
                            pathIcon("globe")
                        }.foregroundStyle(Color.accentColor).padding(.bottom, 8)
                        Text(session.connecting ? "Connecting to relay…" : session.browser != nil ? "Browse with a relay" : "Relay")
                            .font(.system(size: 25, weight: .semibold))
                        if session.browser != nil {
                            Text("This window uses the relay’s internet connection.\nCookies and browsing history stay in this session.")
                                .multilineTextAlignment(.center).lineSpacing(4).foregroundStyle(.secondary)
                        } else if let error = session.error {
                            Text(error).foregroundStyle(.secondary)
                            Button("Reconnect") { reconnect = UUID() }.buttonStyle(SettingsActionButtonStyle())
                        }
                    }.padding(.bottom, 52)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 690, minHeight: 440)
        .navigationTitle(session.pageTitle.isEmpty ? "Relay" : session.pageTitle + " · Relay")
        .task(id: reconnect) {
            input = ""
            await session.connect()
            if !Task.isCancelled { editing = session.browser != nil }
        }
        .onChange(of: session.address) { if !editing || session.address.isEmpty { input = session.address } }
        .onChange(of: editing) {
            if !editing && session.error == nil { input = session.address }
        }
        .focusedSceneValue(\.relayFocus, {
            guard session.browser != nil else { return }
            editing = true
            DispatchQueue.main.async {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
            }
        })
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in session.close() }
        .onDisappear { session.close() }
    }

    private func pathIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 22, weight: .medium))
            .frame(width: 56, height: 56).background(Color.accentColor.opacity(0.09), in: Circle())
    }
    private var line: some View {
        Capsule().frame(width: 28, height: 2).opacity(session.browser == nil ? 0.15 : 0.6)
    }
}

private struct RelayPage: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
