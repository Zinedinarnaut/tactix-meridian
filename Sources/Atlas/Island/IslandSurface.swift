import SwiftUI

// Atlas uses its own native controls and artwork. The expanding black camera
// silhouette and two-wing navigation follow the Atoll desktop interaction.
struct IslandOutline: Shape {
    var expanded: Bool
    func path(in rect: CGRect) -> Path {
        let ear = min(expanded ? 19.0 : 9.0, rect.height / 3)
        let foot = min(expanded ? 25.0 : 11.0, (rect.height - ear) / 2)
        let l = rect.minX, r = rect.maxX, y = rect.minY, b = rect.maxY
        var p = Path()
        p.move(to: CGPoint(x: l, y: y))
        p.addLine(to: CGPoint(x: r, y: y))
        p.addQuadCurve(to: CGPoint(x: r-ear, y: y+ear), control: CGPoint(x: r-ear, y: y))
        p.addLine(to: CGPoint(x: r-ear, y: b-foot))
        p.addQuadCurve(to: CGPoint(x: r-ear-foot, y: b), control: CGPoint(x: r-ear, y: b))
        p.addLine(to: CGPoint(x: l+ear+foot, y: b))
        p.addQuadCurve(to: CGPoint(x: l+ear, y: b-foot), control: CGPoint(x: l+ear, y: b))
        p.addLine(to: CGPoint(x: l+ear, y: y+ear))
        p.addQuadCurve(to: CGPoint(x: l, y: y), control: CGPoint(x: l+ear, y: y))
        p.closeSubpath()
        return p
    }
}

@MainActor struct IslandSurface: View {
    let state: IslandPresentation
    let store: BrowserStore
    let assistant: AssistantStore
    let timer: AtlasFocusTimer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var transfers: [DownloadItem] { store.transferQueue.activeItems }

    var body: some View {
        ZStack(alignment: .top) {
            if state.expanded {
                VStack(spacing: 10) {
                    navigation.frame(height: max(42, state.geometry.topHeight))
                    sectionBody
                        .frame(width: IslandGeometry.bodyWidth, height: IslandGeometry.bodyHeight)
                        .id(state.section).transition(.opacity)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: state.section)
                }
                .frame(width: IslandGeometry.expandedWidth)
                .transition(.opacity)
            } else {
                compact.frame(height: state.geometry.topHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.black)
        .clipShape(IslandOutline(expanded: state.expanded))
        .foregroundStyle(.white)
        .font(.system(size: 13, weight: .medium))
        .buttonStyle(.plain)
        .environment(\.colorScheme, .dark)
        .onHover { state.pointer($0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Island")
        .accessibilityIdentifier("atlas.island")
    }

    private var compact: some View {
        HStack(spacing: 0) {
            Button { state.open() } label: {
                HStack(spacing: 0) {
                    Group {
                        switch state.activity {
                        case .focus: Image(systemName: timer.didFinish ? "checkmark.circle.fill" : "timer").foregroundStyle(.green)
                        case .download: Image(systemName: "arrow.down.circle.fill").foregroundStyle(.cyan)
                        case .assistant:
                            if dotActive, let dot = store.dot { DotAvatar(size: 22).dotAppearance(dot) }
                            else { Image(systemName: "sparkles").foregroundStyle(.purple) }
                        case .idle: AtlasBrandMark(size: 17)
                        }
                    }.frame(width: 24)
                    Spacer(minLength: state.geometry.cameraWidth)
                    Group {
                        switch state.activity {
                        case .idle: Image(systemName: "square.grid.2x2").font(.system(size: 12))
                        case .focus:
                            VStack(spacing: 2) {
                                Text(timer.display).monospacedDigit()
                                Capsule().fill(.white.opacity(0.14)).frame(width: 44, height: 2)
                                    .overlay(alignment: .leading) { Capsule().fill(.green).frame(width: 44 * timer.progress) }
                            }
                        case .download:
                            if let fraction = transfers.first?.progress {
                                Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            } else { Text("↓ \(transfers.count)") }
                        case .assistant: Text(dotActive ? (store.dot?.isRunning == true ? "Working" : "Update") : "Thinking").font(.caption)
                        }
                    }.frame(minWidth: 20)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
            }.accessibilityLabel("Open the Island")
            if state.activity == .focus && state.geometry.hasCamera {
                HStack(spacing: 6) {
                    tool(timer.isRunning ? "pause.fill" : "play.fill", timer.isRunning ? "Pause" : "Start", size: 23) {
                        timer.isRunning ? timer.pause() : timer.start()
                    }
                    tool("xmark", "Reset timer", size: 23) { timer.reset() }
                }.padding(.leading, 8)
            }
        }.padding(.horizontal, 18)
    }

    private var navigation: some View {
        HStack(spacing: 10) {
            ForEach([IslandSection.home, .tools, .timer], id: \.self) { tab in tabButton(tab) }
            Spacer(minLength: state.geometry.cameraWidth)
            ForEach([IslandSection.downloads, .assistant], id: \.self) { tab in tabButton(tab) }
            tool("gearshape", "Island settings") { leave { store.openSettings(.island) } }
            tool("chevron.up", "Collapse island") { state.close() }
        }.frame(width: 580)
    }

    private func tabButton(_ tab: IslandSection) -> some View {
        tool(tab.icon, tab.rawValue, selected: state.section == tab) { state.section = tab }
            .accessibilityAddTraits(state.section == tab ? .isSelected : [])
    }

    private func tool(_ icon: String, _ name: String, size: CGFloat = 30, selected: Bool = false, action: @escaping () -> Void) -> some View {
        IslandIcon(icon: icon, name: name, size: size, selected: selected, action: action)
    }

    @ViewBuilder private var sectionBody: some View {
        switch state.section {
        case .home: overview
        case .timer: IslandTimer(timer: timer)
        case .tools: workspace
        case .downloads: downloadList
        case .assistant: assistantControls
        }
    }

    private var overview: some View {
        HStack(spacing: 17) {
            ZStack(alignment: .bottomTrailing) {
                AtlasBrandMark(size: 119)
                Image(systemName: store.selectedTab.tabSymbol).font(.system(size: 14, weight: .semibold))
                    .frame(width: 29, height: 29).background(.gray.gradient, in: RoundedRectangle(cornerRadius: 8))
                    .offset(x: 6, y: 6)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: store.selectedTab.title).font(.system(size: 16, weight: .bold)).lineLimit(2)
                Text(store.selectedTab.isWebsite ? store.selectedTab.host : "TACTIX Meridian")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(.cyan).lineLimit(1)
                HStack {
                    Text("Tab \((store.tabs.firstIndex(where: { $0.id == store.selection }) ?? 0) + 1) of \(store.tabs.count)")
                    Spacer()
                    if store.selectedTab.isLoading { Text("Loading") }
                }.font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    tool("backward.fill", "Previous tab", size: 36) { store.selectNext(-1) }
                    tool("plus", "New tab", size: 36, selected: true) { leave { store.newTab() } }
                    tool("forward.fill", "Next tab", size: 36) { store.selectNext(1) }
                    tool("square.on.square", "Search tabs", size: 36) { leave { store.showTabSearch = true } }
                }
            }.frame(width: 198, alignment: .leading).padding(.leading, 5)
            Divider().overlay(.white.opacity(0.06))
            VStack(alignment: .leading, spacing: 9) {
                Text(Date.now, format: .dateTime.weekday().month().day()).font(.system(size: 13, weight: .semibold))
                activityRow("timer", timer.state == .ready ? "Focus timer" : timer.display, .orange) { state.section = .timer }
                activityRow("arrow.down.circle", transfers.isEmpty ? "Downloads" : "\(transfers.count) in progress", .cyan) { state.section = .downloads }
                activityRow("sparkles", assistant.isSending || store.dot?.isRunning == true ? "Thinking…" : "Ask Dot", .purple) { state.section = .assistant }
            }.frame(maxWidth: .infinity)
        }.padding(.horizontal, 3).frame(height: 134)
    }

    private func activityRow(_ icon: String, _ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).foregroundStyle(color)
                Text(label).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).frame(height: 28).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var workspace: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
            ForEach(DeskAction.create + [.dot, .clip, .split, .workspace]) { action in
                let enabled = action.supported(isPrivate: store.isPrivate, website: store.selectedTab.isWebsite)
                Button { leave { store.runDesk(action) } } label: {
                    VStack(spacing: 7) {
                        Image(systemName: action.symbol).font(.system(size: 19)).foregroundStyle(action.tint)
                        Text(action == .workspace ? "All tools" : (action == .split && store.splitActive ? "Exit split" : action.rawValue))
                            .font(.system(size: 12, weight: .medium))
                    }.frame(maxWidth: .infinity).frame(height: 68)
                        .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
                }.disabled(!enabled).opacity(enabled ? 1 : 0.4)
            }
        }
    }

    private var downloadList: some View {
        VStack(spacing: 9) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                Button("Show all") { leave { store.showDownloads = true } }.foregroundStyle(.cyan)
            }
            if store.downloads.isEmpty {
                Label("No downloads in this window", systemImage: "arrow.down.to.line")
                    .foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach((transfers + store.downloads.filter { !$0.active }).prefix(8)) { file in
                            HStack(spacing: 8) {
                                Image(systemName: file.complete ? "checkmark.circle.fill" : "arrow.down.circle").foregroundStyle(.cyan)
                                Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if let progress = file.progress { ProgressView(value: progress).frame(width: 98).tint(.cyan) }
                                Text(file.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.padding(9).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }
            }
        }
    }

    private var dotActive: Bool { store.dot?.isRunning == true || store.dotUnread > 0 }

    private var assistantControls: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 7) {
                    if let dot = store.dot { DotAvatar(size: 24).dotAppearance(dot) }
                    Text(store.dot?.name ?? "Dot").font(.title3.weight(.semibold)).lineLimit(1)
                }
                Text(store.dot?.progress ?? assistant.providerName).foregroundStyle(.secondary).lineLimit(1)
                if assistant.isSending || store.dot?.isRunning == true { ProgressView().progressViewStyle(.linear).tint(store.dot?.tint ?? .accentColor) }
                Button(dotActive ? "View updates" : "Open Dot") { leave { store.runDesk(.ask) } }
                    .buttonStyle(.borderedProminent).tint(store.dot?.tint ?? .accentColor)
                if assistant.isSending || store.selectedTab.isWebsite {
                    Button(assistant.isSending ? "View page response" : "Ask about this page") { leave { store.showAssistant = true } }
                }
                Button("Dot settings") { leave { store.openSettings(.assistant) } }.font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            if assistant.groqConfigured {
                ScrollView { GroqUsageMeter(assistant: assistant, compact: true) }.frame(width: 288)
            } else {
                VStack(spacing: 9) {
                    activityRow("book.closed", "Saved answers", .cyan) { leave { store.runDesk(.answers) } }
                    activityRow("text.bubble", "Prompts", .indigo) { leave { store.runDesk(.prompts) } }
                    activityRow("bubble.left.and.bubble.right", "Chats", .purple) { leave { store.runDesk(.chats) } }
                }.frame(width: 270)
            }
        }
    }

    private func leave(_ action: @escaping () -> Void) {
        state.close()
        DispatchQueue.main.async {
            guard let owner = store.browserWindow, owner.isKeyWindow, !store.isPrivate, owner.attachedSheet == nil else { return }
            action()
        }
    }
}

private struct IslandIcon: View {
    let icon: String
    let name: String
    let size: CGFloat
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size * 0.52, weight: .medium))
                .foregroundStyle(.white.opacity(selected || hovered ? 1 : 0.77))
                .frame(width: size, height: size).background(.white.opacity(hovered ? 0.2 : selected || size < 26 ? 0.13 : 0), in: Circle())
                .contentShape(Rectangle())
        }.help(name).accessibilityLabel(name).onHover { hovered = $0 }
    }
}
