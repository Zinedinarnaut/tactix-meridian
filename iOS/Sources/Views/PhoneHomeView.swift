import SwiftUI

struct PhoneHomeView: View {
    var browser: PhoneBrowserStore
    var focusAddress: () -> Void
    var ask: (String) -> Void
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(spacing: 14) {
                    if browser.isPrivate { Image(systemName: "eye.slash").font(.system(size: 46, weight: .light)).foregroundStyle(.secondary) }
                    else { AtlasBrandMark(size: 68) }
                    Text(browser.isPrivate ? "Private Browsing" : "Meridian").font(.largeTitle.weight(.semibold))
                    Text(browser.isPrivate ? "These tabs aren't saved to history or synced. Page assistance is off in this space." : "Your next page starts here.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.top, 38)
                Button(action: focusAddress) {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        Text("Search or enter address").foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(.tertiary)
                    }.padding(18).background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 17))
                }.buttonStyle(PhonePressButtonStyle())
                if !browser.isPrivate {
                    Button { ask("") } label: {
                        HStack(spacing: 14) {
                            PhoneAssistantMark(size: 23).foregroundStyle(Color.accentColor)
                                .frame(width: 46, height: 46).background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Ask Meridian").font(.headline)
                                Text("Write clearly. Understand more. Explore an idea.").font(.caption).foregroundStyle(.secondary).lineSpacing(2)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }.padding(17).background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 20))
                            .overlay { RoundedRectangle(cornerRadius: 20).stroke(PhoneTheme.line, lineWidth: 0.5).allowsHitTesting(false) }
                    }.buttonStyle(PhonePressButtonStyle())
                }
                if !browser.isPrivate && browser.library.storageAvailable && !browser.library.bookmarks.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Favorites").font(.headline)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), alignment: .leading, spacing: 22) {
                            ForEach(Array(browser.library.bookmarks.prefix(12))) { entry in
                                Button { browser.navigate(entry.url) } label: {
                                    VStack(spacing: 9) {
                                        Image(systemName: "globe").font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
                                            .frame(width: 54, height: 54).background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 15))
                                        Text(entry.title).font(.caption).lineLimit(1)
                                    }.frame(maxWidth: .infinity)
                                }.buttonStyle(PhonePressButtonStyle())
                            }
                        }
                    }
                }
                Spacer(minLength: 20)
            }.padding(.horizontal, 24)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 6)
        }.background(PhoneTheme.canvas)
            .onAppear {
                withAnimation(PhoneMotion.animation(PhoneMotion.settle, reduceMotion: reduceMotion)) { appeared = true }
            }
    }
}
