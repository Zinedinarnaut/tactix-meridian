import SwiftUI

struct PhoneBottomBar: View {
    var browser: PhoneBrowserStore
    var showLibrary: () -> Void
    var showTabs: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            PhoneChromeButton(icon: "chevron.left", label: "Back") { browser.goBack() }
                .disabled(!browser.selectedTab.canGoBack).frame(maxWidth: .infinity)
            PhoneChromeButton(icon: "chevron.right", label: "Forward") { browser.goForward() }
                .disabled(!browser.selectedTab.canGoForward).frame(maxWidth: .infinity)
            Button { browser.newTab() } label: {
                Image(systemName: "plus").font(.system(size: 22, weight: .medium))
                    .frame(width: 42, height: 42)
                    .background((browser.isPrivate ? Color.primary : Color.accentColor).opacity(0.10), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(PhonePressButtonStyle()).frame(maxWidth: .infinity)
                .accessibilityLabel(browser.isPrivate ? "New private tab" : "New tab")
                .accessibilityIdentifier("browser.new-tab")
            PhoneChromeButton(icon: "book", label: "Bookmarks and history", action: showLibrary)
                .disabled(browser.isPrivate).frame(maxWidth: .infinity)
            Button(action: showTabs) {
                Text("\(browser.tabs.count)").font(.caption.weight(.semibold)).monospacedDigit()
                    .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(browser.tabs.count)))
                    .animation(PhoneMotion.animation(PhoneMotion.response, reduceMotion: reduceMotion), value: browser.tabs.count)
                    .frame(width: 22, height: 23)
                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(lineWidth: 1.5) }
                    .frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(PhonePressButtonStyle()).frame(maxWidth: .infinity)
                .accessibilityLabel("\(browser.tabs.count) tabs")
                .accessibilityIdentifier("browser.tabs")
        }
        .foregroundStyle(browser.isPrivate ? Color.primary : Color.accentColor)
        .padding(.horizontal, 12).padding(.vertical, 6).background(.regularMaterial)
        .overlay(alignment: .top) { Rectangle().fill(PhoneTheme.line).frame(height: 0.5).allowsHitTesting(false) }
    }
}
