import SwiftUI
import WebKit

struct PhoneTabsSheet: View {
    var browser: PhoneBrowserStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnails: [UUID: UIImage] = [:]
    @State private var search: PhoneTabSearchSession
    private var visibleTabs: [PhoneBrowserTab] { PhoneTabSearch.filter(browser.tabs, query: search.text) }
    init(browser: PhoneBrowserStore) {
        self.browser = browser
        _search = State(initialValue: PhoneTabSearchSession(privateMode: browser.isPrivate))
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PhoneChoicePicker(choices: [("Tabs", false), ("Private", true)], selection: Binding(get: { browser.isPrivate }, set: { value in
                    switchMode(value)
                })).padding(.horizontal, 20).padding(.bottom, 12)
                ScrollView {
                    if visibleTabs.isEmpty {
                        ContentUnavailableView.search(text: search.text).frame(minHeight: 280)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                            ForEach(visibleTabs) { tab in tabCard(tab) }
                        }.padding(20).id(browser.isPrivate)
                            .animation(reduceMotion ? nil : PhoneMotion.response, value: browser.tabs.map(\.id))
                    }
                }
                HStack {
                    Text(search.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         ? "\(browser.tabs.count) \(browser.tabs.count == 1 ? "tab" : "tabs")"
                         : "\(visibleTabs.count) of \(browser.tabs.count) tabs").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                        .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: visibleTabs.count)
                        .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: browser.tabs.count)
                    Spacer()
                    Button { browser.newTab(); dismiss() } label: {
                        Label(browser.isPrivate ? "New private tab" : "New tab", systemImage: "plus").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 17).frame(height: 44).background(Color.accentColor.opacity(0.09), in: Capsule())
                    }.buttonStyle(PhonePressButtonStyle())
                }.padding(.horizontal, 20).padding(.vertical, 12).background(.regularMaterial)
            }.background(PhoneTheme.grouped)
                .navigationTitle(browser.isPrivate ? "Private Browsing" : "Tabs").navigationBarTitleDisplayMode(.inline)
                .searchable(text: search.textBinding(for: browser.isPrivate), isPresented: search.presentationBinding(for: browser.isPrivate),
                            placement: .navigationBarDrawer(displayMode: .always), prompt: "Search these tabs")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
                .task(id: browser.isPrivate) { await capturePreviews() }
                .onChange(of: browser.isPrivate) { _, value in resetForMode(value) }
                .onChange(of: browser.isProfileActive) { _, active in if !active { clearPreviews() } }
                .onDisappear { clearPreviews() }
        }.id(browser.isPrivate)
    }
    private func tabCard(_ tab: PhoneBrowserTab) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if tab.isPinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).transition(.opacity) }
                Text(tab.title).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Button { close(tab.id) } label: { Image(systemName: "xmark").font(.caption).frame(width: 34, height: 38) }
                    .buttonStyle(PhonePressButtonStyle()).accessibilityLabel("Close \(tab.title)")
            }.padding(.leading, 12).padding(.trailing, 3)
                .animation(reduceMotion ? nil : PhoneMotion.quick, value: tab.isPinned)
            Button { browser.select(tab.id); dismiss() } label: {
                ZStack {
                    PhoneTheme.surface
                    if let image = thumbnails[tab.id] {
                        Image(uiImage: image).resizable().scaledToFill().frame(height: 170, alignment: .top).clipped()
                            .transaction { $0.animation = nil; $0.disablesAnimations = true }
                    } else {
                        VStack(spacing: 12) {
                            if tab.isHome { AtlasBrandMark(size: 45) }
                            else { Image(systemName: tab.isSleeping ? "moon.zzz" : "globe").font(.system(size: 32, weight: .light)).foregroundStyle(.secondary) }
                            Text(tab.isHome ? "New Tab" : tab.host).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            if tab.isSleeping { Text("Sleeping").font(.caption2).foregroundStyle(.tertiary) }
                        }.padding(12)
                    }
                }.frame(height: 170).clipped().contentShape(Rectangle())
            }.buttonStyle(PhonePressButtonStyle())
        }.background(PhoneTheme.canvas, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .transition(.opacity)
            .overlay { RoundedRectangle(cornerRadius: 16).stroke(browser.selection == tab.id ? Color.accentColor : PhoneTheme.line, lineWidth: browser.selection == tab.id ? 2 : 1).allowsHitTesting(false) }
            .contextMenu {
                Button(tab.isPinned ? "Unpin tab" : "Pin tab", systemImage: "pin") { browser.setPinned(!tab.isPinned, tabID: tab.id) }
                Button("Duplicate tab", systemImage: "plus.square.on.square") { browser.newTab(url: tab.url); dismiss() }
                Button("Close tab", systemImage: "xmark", role: .destructive) { close(tab.id) }
            }
    }
    private func close(_ id: UUID) {
        thumbnails.removeValue(forKey: id)
        if reduceMotion { browser.closeTab(id) }
        else { withAnimation(PhoneMotion.response) { browser.closeTab(id) } }
    }
    private func switchMode(_ value: Bool) {
        guard value != browser.isPrivate else { return }
        var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
        withTransaction(transaction) {
            search.switchMode(value); thumbnails.removeAll(); browser.setPrivate(value)
        }
    }
    private func resetForMode(_ value: Bool) {
        var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
        withTransaction(transaction) { search.switchMode(value); thumbnails.removeAll() }
    }
    private func clearPreviews() {
        var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
        withTransaction(transaction) { thumbnails.removeAll(); search.endEditing() }
    }
    @MainActor private func capturePreviews() async {
        let privateSpace = browser.isPrivate
        let candidates = browser.tabs.sorted { $0.id == browser.selection && $1.id != browser.selection }.filter { $0.webView != nil }.prefix(8)
        for tab in candidates {
            guard !Task.isCancelled, browser.isProfileActive, privateSpace == browser.isPrivate, let web = tab.webView else { return }
            let configuration = WKSnapshotConfiguration(); configuration.snapshotWidth = 200
            guard let image = try? await web.takeSnapshot(configuration: configuration),
                  !Task.isCancelled, browser.isProfileActive, privateSpace == browser.isPrivate, tab.webView === web,
                  browser.tabs.contains(where: { $0.id == tab.id }) else { continue }
            thumbnails[tab.id] = image
        }
    }
}
