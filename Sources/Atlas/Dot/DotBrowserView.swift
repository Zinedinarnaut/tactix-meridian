import SwiftUI

@MainActor struct DotBrowserPanel: View {
    @Environment(\.dotTint) private var dotTint
    let tabs: DotBrowserTabs
    let name: String
    let store: BrowserStore
    var canExpand = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ending = false

    var body: some View {
        VStack(spacing: 0) {
            strip
            if let session = tabs.selected, !store.isPrivate {
                if !tabs.connected {
                    VStack(spacing: 14) {
                        DotAvatar(size: 66)
                        Text("Open \(name)’s browser").font(.title2.weight(.semibold))
                        Text("Enable network access in Customize Dot and connect to Dot Cloud to open a browser.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 310)
                        Button("Set up Dot Cloud") { store.dotDraft.route = .cloud }
                            .buttonStyle(SettingsActionButtonStyle(prominent: true)).tint(dotTint)
                    }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if session.live {
                    DotDesktopView(tabs: tabs, session: session, name: name)
                        .id(session.identifier)
                } else if let message = session.message {
                    VStack(spacing: 14) {
                        DotAvatar(size: 60)
                        Text(session.expired ? "Browser session expired" : "Browser unavailable")
                            .font(.title3.weight(.semibold))
                        Text(message).multilineTextAlignment(.center)
                            .foregroundStyle(.secondary).frame(maxWidth: 308)
                        Button(session.expired ? "Start new session" : "Reconnect") {
                            session.reconnect()
                        }.buttonStyle(SettingsActionButtonStyle(prominent: true)).tint(dotTint)
                    }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    DotBrowserWake()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DotStyle.canvas)
        .overlay(alignment: .leading) { Color.white.opacity(0.13).frame(width: 0.7) }
        .task {
            guard !store.isPrivate else { tabs.closeAll(); return }
            tabs.resume()
        }
        .onDisappear { tabs.suspend() }
        .sheet(isPresented: $ending) {
            AtlasConfirmation(title: "End this browser session?",
                              detail: "Dot will close the temporary cloud tabs. Unreachable tabs expire after 10 minutes of inactivity. Your regular tabs stay open.",
                              actionTitle: "End session", destructive: true) {
                tabs.closeAll()
                store.dotDraft.clearTools()
            }
        }
    }

    private var strip: some View {
        GeometryReader { geometry in
            let count = CGFloat(max(1, tabs.items.count))
            let available = max(0, geometry.size.width - (canExpand ? 107 : 73))
            let width = min(230, max(104, (available - 5 * (count - 1)) / count))
            HStack(spacing: 5) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            ForEach(tabs.items, id: \.identifier) { item in
                                tab(item, width: width).id(item.identifier)
                            }
                        }
                    }
                    .frame(width: min(available, width * count + 5 * (count - 1)))
                    .scrollIndicators(.hidden)
                    .task(id: tabs.selected?.identifier) {
                        await Task.yield()
                        if !Task.isCancelled, let value = tabs.selected?.identifier { proxy.scrollTo(value) }
                    }
                }
                DotIcon("plus", "New research tab") {
                    tabs.add()
                }.disabled(!tabs.canAdd).opacity(tabs.canAdd ? 1 : 0.4)
                Spacer(minLength: 0)
                if canExpand {
                    DotIcon(tabs.expanded ? "arrow.down.forward.and.arrow.up.backward" : "arrow.up.backward.and.arrow.down.forward",
                            tabs.expanded ? "Restore split" : "Expand browser") {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { tabs.expanded.toggle() }
                    }
                }
                DotIcon("sidebar.right", "Hide browser", active: true) { tabs.hide() }
            }.frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 9).frame(height: 47)
        .overlay(alignment: .bottom) { Color.white.opacity(0.11).frame(height: 0.7) }
        .contextMenu {
            Button("End browser session", role: .destructive) { ending = true }
        }
    }

    private func tab(_ session: DotBrowserSession, width: CGFloat) -> some View {
        let current = tabs.selected === session
        let title = tabs.items.count == 1 ? "\(name)’s browser" : (session.title ?? session.requestedURL?.host ?? "New tab")
        return HStack(spacing: 3) {
            Button { tabs.select(session) } label: {
                HStack(spacing: 6) {
                    if width >= 130 { Image(systemName: "safari").font(.system(size: 14, weight: .medium)) }
                    Text(verbatim: title).lineLimit(1).font(.system(size: 13, weight: .regular))
                    Spacer(minLength: 2)
                }
                .padding(.leading, 9).frame(height: 29).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
            Button { tabs.close(session) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary).frame(width: 27, height: 27).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Close \(title)")
        }
        .frame(width: width, height: 29)
        .help(session.title ?? title)
        .background(.white.opacity(current ? 0.085 : 0.015), in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(.white.opacity(current ? 1 : 0.69))
        .contextMenu {
            Button("Close tab") { tabs.close(session) }
            Button("End browser session", role: .destructive) { ending = true }
        }
    }
}

/// The colored surround is outside the streamed desktop. Chromium itself
/// paints the toolbar, pages, menus and tabs within the 4:3 viewport.
@MainActor private struct DotDesktopView: View {
    let tabs: DotBrowserTabs
    let session: DotBrowserSession
    let name: String
    @Environment(\.dotTint) private var dotTint
    @State private var focusRequest = 0

    var body: some View {
        GeometryReader { proxy in
            let border = 5.5
            let margin: CGFloat = proxy.size.width < 425 ? 9 : 15
            let usable = max(0, proxy.size.width - 2 * (margin + border))
            let width = min(usable, max(0, (proxy.size.height - 52 - 2 * (margin + border)) * 4 / 3))
            let lip = min(328, width + 2 * border - 27)
            // Keep the two owners visually distinct even when Dot wears blue.
            let tint = tabs.hasControl ? DotStyle.pink
                                       : Color(red: 67/255, green: 142/255, blue: 247/255)
            let radius = min(24, width * 0.055)
            VStack(spacing: 0) {
                DotBrowserSurface(session: session, tabs: tabs, focusRequest: focusRequest)
                    .frame(width: width, height: width * 0.75)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .padding(border)
                    .background(tint, in: RoundedRectangle(cornerRadius: radius + border, style: .continuous))
                footer
                    .frame(width: max(0, lip - 56), height: 52)
                    .frame(width: max(0, lip))
                    .background(ControlLip().fill(tint).padding(.top, -1))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack(spacing: 9) {
            Text(tabs.hasControl ? "\(name) has control" : "You have control")
                .font(.system(size: 14)).lineLimit(1).minimumScaleFactor(0.8)
            Button {
                if tabs.hasControl {
                    tabs.takeOver()
                    focusRequest &+= 1
                } else {
                    tabs.giveBack()
                }
            } label: {
                Text(tabs.hasControl ? "Take over" : "Return control")
                    .font(.system(size: 14, weight: .semibold)).padding(.horizontal, 10)
                    .frame(height: 32).background(.black.opacity(0.14), in: Capsule())
            }.buttonStyle(.plain).fixedSize()
        }.foregroundStyle(.white).offset(y: -1)
    }
}

/// Smooth shoulders join the border and controls without a seam.
private struct ControlLip: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(1, rect.width / 300)
        let left = rect.minX, right = rect.maxX, top = rect.minY, bottom = rect.maxY
        var path = Path()
        path.move(to: CGPoint(x: left, y: top))
        path.addCurve(to: CGPoint(x: left + 62*s, y: bottom),
                      control1: CGPoint(x: left + 55*s, y: top),
                      control2: CGPoint(x: left + 8*s, y: bottom))
        path.addLine(to: CGPoint(x: right - 62*s, y: bottom))
        path.addCurve(to: CGPoint(x: right, y: top),
                      control1: CGPoint(x: right - 8*s, y: bottom),
                      control2: CGPoint(x: right - 55*s, y: top))
        path.closeSubpath()
        return path
    }
}
