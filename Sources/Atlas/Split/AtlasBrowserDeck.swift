import SwiftUI
import ChromiumBridge

/// Flat, ID-keyed children keep each Chromium NSView mounted while a page
/// moves, receives focus, or gains neighbours. No nested split views to rebuild.
@MainActor struct AtlasBrowserDeck<Content: View>: View {
    let store: BrowserStore
    @ViewBuilder let content: (BrowserTab) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var column: CGFloat = 0.5
    @State private var row: CGFloat = 0.5
    @State private var stacked = false

    var body: some View {
        let tabs = store.visibleTabs
        // Import owns a cancellable read and a preview. Keep it alive on a
        // tab switch, but release it on close, navigation or a section change.
        let mounted = store.settingsCategory == .importData && !store.showingSettings
            ? tabs + store.tabs.filter { $0.internalPage == .settings } : tabs
        let split = tabs.count > 1
        GeometryReader { geometry in
            let layout = SplitGeometry(size: geometry.size, count: tabs.count,
                                       stacked: stacked, column: column, row: row)
            ZStack(alignment: .topLeading) {
                ForEach(mounted) { tab in
                    let index = tabs.firstIndex(where: { $0.id == tab.id })
                    let rect = index.map { layout.cells[$0] } ?? CGRect(origin: .zero, size: geometry.size)
                    VStack(spacing: 0) {
                        if split && index != nil {
                            SplitHeader(store: store, tab: tab, width: rect.width, stacked: $stacked) {
                                column = 0.5; row = 0.5
                            }
                        }
                        content(tab)
                            .overlay { PageStatus(store: store, tab: tab) }
                    }
                    .frame(width: rect.width, height: rect.height)
                    .clipped()
                    .offset(x: rect.minX, y: rect.minY)
                    .opacity(index == nil ? 0 : 1)
                    .allowsHitTesting(index != nil)
                    .accessibilityHidden(index == nil)
                    .disabled(index == nil)
                    .transition(split ? .identity : .opacity)
                }
                if let divider = layout.columns {
                    SplitHandle(vertical: true, rect: divider, extent: geometry.size.width, ratio: $column)
                }
                if let divider = layout.rows {
                    SplitHandle(vertical: false, rect: divider, extent: geometry.size.height, ratio: $row)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(split ? nil : (reduceMotion ? .easeOut(duration: 0.12) : AtlasMotion.quick), value: store.selection)
            .animation(nil, value: split)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SplitGeometry {
    let cells: [CGRect]
    let columns: CGRect?
    let rows: CGRect?
    static let gutter: CGFloat = 8

    /// Keep both sides usable as the assistant or library opens. Three panes
    /// have one full-height lead page and a pair of smaller reference pages.
    static func limits(for extent: CGFloat, vertical: Bool) -> ClosedRange<CGFloat> {
        let minSide: CGFloat = vertical ? 210 : 146
        let minimum = min(0.5, (minSide + gutter/2) / max(1, extent))
        return minimum...(1-minimum)
    }

    init(size: CGSize, count: Int, stacked: Bool, column: CGFloat, row: CGFloat) {
        let w = max(0, size.width), h = max(0, size.height)
        let g = min(Self.gutter, w, h)
        func start(_ total: CGFloat, _ ratio: CGFloat, _ vertical: Bool) -> CGFloat {
            let limits = Self.limits(for: total, vertical: vertical)
            let clamped = max(limits.lowerBound, min(limits.upperBound, ratio))
            return max(0, min(total-g, (total*clamped-g/2).rounded()))
        }
        let x = start(w, column, true)
        let y = start(h, row, false)
        let right = max(0, w - x - g), bottom = max(0, h - y - g)
        let full = CGRect(origin: .zero, size: size)
        let left = CGRect(x: 0, y: 0, width: x, height: h)
        let vertical = CGRect(x: x, y: 0, width: g, height: h)
        let horizontal = CGRect(x: 0, y: y, width: w, height: g)
        let tr = CGRect(x: x+g, y: 0, width: right, height: y)
        let br = CGRect(x: x+g, y: y+g, width: right, height: bottom)
        switch count {
        case 2 where stacked || w < 420:
            cells = [CGRect(x: 0, y: 0, width: w, height: y), CGRect(x: 0, y: y+g, width: w, height: bottom)]
            columns = nil; rows = horizontal
        case 2:
            cells = [left, CGRect(x: x+g, y: 0, width: right, height: h)]
            columns = vertical; rows = nil
        case 3:
            cells = [left, tr, br]
            columns = vertical; rows = CGRect(x: x+g, y: y, width: right, height: g)
        case 4:
            cells = [CGRect(x: 0, y: 0, width: x, height: y), tr,
                     CGRect(x: 0, y: y+g, width: x, height: bottom), br]
            columns = vertical; rows = horizontal
        default:
            cells = [full]; columns = nil; rows = nil
        }
    }
}

private struct SplitHandle: View {
    let vertical: Bool
    let rect: CGRect
    let extent: CGFloat
    @Binding var ratio: CGFloat
    @State private var initial: CGFloat?
    @State private var hovering = false
    private var limits: ClosedRange<CGFloat> { SplitGeometry.limits(for: extent, vertical: vertical) }
    private func clamp(_ value: CGFloat) -> CGFloat { max(limits.lowerBound, min(limits.upperBound, value)) }

    var body: some View {
        let active = hovering || initial != nil
        Rectangle().fill(AtlasTheme.chrome)
            .overlay {
                Capsule().fill(active ? Color.accentColor : Color.secondary.opacity(0.42))
                    .frame(width: vertical ? 3 : 34, height: vertical ? 34 : 3)
            }
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set() }
                else { NSCursor.arrow.set() }
            }
            .onTapGesture(count: 2) { ratio = 0.5 }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                let base = initial ?? clamp(ratio)
                initial = base
                let delta = vertical ? drag.translation.width : drag.translation.height
                ratio = clamp(base + delta / max(1, extent))
            }.onEnded { _ in initial = nil })
            .help("Drag to resize. Double-click to balance.")
            .accessibilityLabel(vertical ? "Column divider" : "Row divider")
            .accessibilityValue("\(Int(clamp(ratio) * 100)) percent")
            .accessibilityAdjustableAction { direction in
                ratio = clamp(clamp(ratio) + (direction == .increment ? 0.05 : -0.05))
            }
            .offset(x: rect.minX, y: rect.minY)
    }
}

private struct SplitHeader: View {
    let store: BrowserStore
    let tab: BrowserTab
    let width: CGFloat
    @Binding var stacked: Bool
    let balance: () -> Void
    private var active: Bool { tab.id == store.selection }

    private func activate() {
        if !active { store.select(tab.id) }
        tab.webView?.focusPage()
    }
    private func swap(_ id: UUID) {
        var order = store.splitPaneIDs
        guard let a = order.firstIndex(of: tab.id), let b = order.firstIndex(of: id) else { return }
        order.swapAt(a, b)
        _ = store.setSplitPanes(order)
    }

    var body: some View {
        HStack(spacing: 0) {
            if width >= 320 {
                ChromeButton(icon: "chevron.left", label: "Back in this pane") { activate(); tab.webView?.goBack() }
                    .disabled(!tab.canGoBack)
                ChromeButton(icon: "chevron.right", label: "Forward in this pane") { activate(); tab.webView?.goForward() }
                    .disabled(!tab.canGoForward)
                ChromeButton(icon: tab.isLoading ? "xmark" : "arrow.clockwise",
                             label: tab.isLoading ? "Stop loading" : "Reload this pane") { activate(); store.reload() }
            }
            if width >= 88 {
                Button(action: activate) {
                    HStack(spacing: 6) {
                        Circle().fill(active ? Color.accentColor : .secondary.opacity(0.38)).frame(width: 6, height: 6)
                        Text(tab.host.isEmpty ? tab.title : tab.host)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium)).lineLimit(1).truncationMode(.middle)
                    }.padding(.horizontal, 7).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("Focus \(tab.title)").help(tab.url)
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
            if width >= 196 && store.splitPaneIDs.count < 4 {
                ChromeButton(icon: "plus", label: "Add another pane") { store.showSplitPicker = true }
            }
            Menu {
                if width < 88 { Button("Focus \(String(tab.title.prefix(60)))", action: activate) }
                Button("Choose tabs…") { store.showSplitPicker = true }
                if store.splitPaneIDs.count == 2 {
                    Button(stacked ? "Arrange Side by Side" : "Stack Vertically") { stacked.toggle() }
                }
                Button("Balance Panes", action: balance)
                Menu("Swap With") {
                    ForEach(store.visibleTabs.filter { $0.id != tab.id }) { other in
                        let number = (store.splitPaneIDs.firstIndex(of: other.id) ?? 0) + 1
                        Button("\(number) · \(String(other.title.prefix(60)))") { swap(other.id) }
                    }
                }
                Divider()
                Button("Remove from Split") { store.removeSplitPane(tab.id) }
                Button("Show Only This Tab") { activate(); store.endSplit() }
            } label: {
                Image(systemName: "ellipsis").frame(width: 26, height: 26)
            }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Pane options").help("Pane options")
            if width >= 175 {
                ChromeButton(icon: "arrow.up.left.and.arrow.down.right", label: "Show only this tab") {
                    activate(); store.endSplit()
                }
            }
        }
        .padding(.horizontal, 4).frame(height: 33)
        .background(active ? Color.accentColor.opacity(0.075) : Color.primary.opacity(0.035))
        .overlay(alignment: .bottom) { (active ? Color.accentColor : AtlasTheme.line).frame(height: active ? 1.5 : 0.5) }
    }
}

private struct PageStatus: View {
    let store: BrowserStore
    let tab: BrowserTab

    var body: some View {
        if tab.engineConnection == .restarting {
            ProgressView("Restarting Chromium…")
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(AtlasTheme.canvas)
        } else if let error = tab.error {
            let interrupted = tab.engineConnection == .interrupted
            VStack(spacing: 14) {
                Image(systemName: interrupted ? "arrow.clockwise.circle" : "network.slash")
                    .font(.system(size: 34)).foregroundStyle(.secondary)
                Text(interrupted ? "The browser process stopped" : "This page couldn't be loaded").font(.title2)
                Text(error).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                Button(interrupted ? "Reload page" : "Try again") { store.retryPage(tab) }
            }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity).background(AtlasTheme.canvas)
        }
    }
}
