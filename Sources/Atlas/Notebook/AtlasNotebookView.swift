import SwiftUI
import AppKit

@MainActor struct AtlasNotebookView: View {
    let store: AtlasNotebookStore
    let openLink: (URL) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controller = NotebookFormatController()
    @State private var showPages = false
    @State private var confirmDelete: NotebookPage?
    @State private var query = ""
    @State private var onlySaved = false
    @State private var flippedBack = false
    @State private var picture: NSImage?
    @State private var previewPicture = false

    private var dark: Bool { scheme == .dark }
    private var paper: Color {
        dark ? Color(red: 0.165, green: 0.169, blue: 0.18) : Color(red: 1, green: 0.991, blue: 0.942)
    }
    private var ribbonColor: Color { Color(red: 0.78, green: 0.24, blue: 0.16) }

    var body: some View {
        GeometryReader { bounds in
            let compact = bounds.size.width < 565
            let side: CGFloat = compact ? 10 : 24
            let gap: CGFloat = bounds.size.height < 500 ? 7 : 14
            VStack(spacing: gap) {
                if let page = store.current {
                    controls(compact: compact)
                    if let message = store.errorMessage {
                        HStack {
                            Text(message).font(.callout)
                            Button("Retry") { store.retry() }
                        }
                    }
                    boundPaper(page, compact: compact)
                    navigation(page)
                } else {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "book.closed").font(.title)
                        Text(store.errorMessage ?? "Opening notebook…")
                            .multilineTextAlignment(.center).frame(maxWidth: 360)
                        if store.errorMessage != nil { Button("Retry") { store.retry() } }
                    }
                    Spacer()
                }
            }
            .frame(maxWidth: 895, maxHeight: .infinity)
            .padding(.horizontal, side).padding(.vertical, gap)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            LinearGradient(colors: dark ? [Color(white: 0.113), Color(white: 0.075)] :
                [Color(red: 0.921, green: 0.919, blue: 0.91), Color(red: 0.86, green: 0.862, blue: 0.846)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .onAppear { store.load() }
        .onDisappear { store.flush() }
        .onChange(of: store.vaultState) { _, state in if state == .ready { store.retry() } }
        .onChange(of: store.selected, initial: true) { _, id in
            previewPicture = false
            picture = store.current?.hasPicture == true ? id.flatMap { store.picture($0) }.flatMap(NSImage.init(data:)) : nil
        }
        .alert("Delete this page?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
               presenting: confirmDelete) { page in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { store.delete(page.id) }
        } message: { page in
            Text("“\(page.name.prefix(80))” and any attached clipping will be removed from this notebook.")
        }
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 7) {
            Button { showPages.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "book.closed")
                    if !compact { Text("Notebook").fontWeight(.semibold) }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }.padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Notebook pages").help("Search pages and bookmarks")
            .popover(isPresented: $showPages, arrowEdge: .bottom) { contents }
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                forStyle(.bold, "bold", "Bold (⌘B)")
                forStyle(.italic, "italic", "Italic (⌘I)")
                forStyle(.underline, "underline", "Underline (⌘U)")
                forStyle(.highlight, "highlighter", "Highlight text")
            }
            .padding(2).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.07), lineWidth: 0.8))
            Spacer(minLength: 0)
            if !compact {
                Image(systemName: store.hasUnsavedChanges ? "clock" : "lock")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .help(store.hasUnsavedChanges ? "Changes pending" : "Encrypted on this Mac")
            }
            Button {
                flippedBack = false
                store.add()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                    if !compact { Text("New page") }
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
            }.buttonStyle(.plain).help("New page").accessibilityLabel("New page")
        }
        .font(.system(size: 13, weight: .medium))
    }

    private func forStyle(_ style: NotebookStyle, _ symbol: String, _ label: String) -> some View {
        NotebookButton(symbol, label) { controller.toggle(style) }
    }

    private func boundPaper(_ page: NotebookPage, compact: Bool) -> some View {
        let binding: CGFloat = compact ? 35 : 53
        return ZStack(alignment: .leading) {
            ForEach([6, 3], id: \.self) { offset in
                RoundedRectangle(cornerRadius: 9)
                    .fill(paper)
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(.primary.opacity(0.12), lineWidth: 0.9))
                    .brightness(-0.04)
                    .offset(x: CGFloat(offset) / 2, y: CGFloat(offset))
            }
            RoundedRectangle(cornerRadius: 9).fill(paper)
            ZStack {
                pageContent(page, compact: compact)
                    .padding(.leading, binding)
                    .background(paper)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.red.opacity(dark ? 0.32 : 0.25))
                            .frame(width: 0.8).padding(.leading, binding-1)
                            .allowsHitTesting(false)
                    }
                    .id(page.id)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .modifier(active: PageTurn(degrees: flippedBack ? -22 : 22), identity: PageTurn(degrees: 0)),
                        removal: .modifier(active: PageTurn(degrees: flippedBack ? 22 : -22), identity: PageTurn(degrees: 0))))
            }
            .animation(.easeOut(duration: reduceMotion ? 0.10 : 0.28), value: page.id)
            .clipShape(RoundedRectangle(cornerRadius: 9))
            LinearGradient(colors: [.black.opacity(0.17), .black.opacity(0.04), .clear],
                           startPoint: .leading, endPoint: .trailing).frame(width: binding*0.7)
                .clipShape(RoundedRectangle(cornerRadius: 9)).allowsHitTesting(false)
            NotebookCoils().frame(width: min(binding-2, 37)).offset(x: -7).allowsHitTesting(false)
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.bottom, 6)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 6)
    }

    private func pageContent(_ page: NotebookPage, compact: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.updated.formatted(date: .long, time: .omitted))
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    TextField("Untitled page", text: Binding(get: { page.title }, set: { store.updateTitle($0, for: page.id) }))
                        .textFieldStyle(.plain).font(.system(size: compact ? 21 : 25, weight: .semibold, design: .serif))
                        .lineLimit(1).accessibilityLabel("Page title")
                }.padding(.top, compact ? 12 : 21)
                Spacer(minLength: 0)
                Button {
                    store.toggleBookmark(page.id)
                } label: {
                    ZStack(alignment: .top) {
                        BookmarkRibbon().fill(page.saved ? ribbonColor : Color.secondary.opacity(0.12))
                            .frame(width: 28, height: page.saved ? 57 : 42)
                            .overlay(BookmarkRibbon().stroke(Color.primary.opacity(0.1), lineWidth: 0.6))
                        Image(systemName: page.saved ? "bookmark.fill" : "bookmark")
                            .foregroundStyle(page.saved ? Color.white : .secondary).padding(.top, 10)
                    }.animation(reduceMotion ? nil : .spring(duration: 0.25), value: page.saved)
                }.buttonStyle(.plain)
                    .accessibilityLabel(page.saved ? "Remove bookmark" : "Bookmark page")
                    .help(page.saved ? "Remove bookmark" : "Bookmark page")
            }.padding(.leading, 14).padding(.trailing, 12).padding(.bottom, 11)
            if let source = page.source {
                HStack(spacing: 8) {
                    if page.hasPicture {
                        if let picture {
                            Button { previewPicture = true } label: {
                                Image(nsImage: picture).resizable().scaledToFill().frame(width: 64, height: 42)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain).accessibilityLabel("View clipped image")
                                .popover(isPresented: $previewPicture) {
                                    Image(nsImage: picture).resizable().scaledToFit().frame(maxWidth: 610, maxHeight: 475).padding(8)
                                }
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary).help("Clipped image unavailable")
                        }
                    }
                    Button { openLink(source) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "link")
                            Text(source.host ?? "Source").lineLimit(1).truncationMode(.middle)
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                    }.foregroundStyle(Color.accentColor).buttonStyle(.plain).help(source.absoluteString)
                    Spacer(minLength: 0)
                }.padding(.leading, 14).padding(.bottom, 8)
            }
            Divider()
            NotebookEditor(value: page.body, controller: controller, onEdit: { store.edit($0, for: page.id) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.trailing, compact ? 6 : 15).padding(.bottom, 15)
    }

    private func navigation(_ page: NotebookPage) -> some View {
        HStack(spacing: 4) {
            NotebookButton("trash", "Delete page") { confirmDelete = page }
            Spacer()
            NotebookButton("chevron.left", "Previous page") {
                flippedBack = true
                store.step(-1)
            }.disabled(store.index == 0)
            Text("Page \(store.index + 1) of \(store.pages.count)").monospacedDigit().font(.system(size: 12, weight: .medium))
            NotebookButton("chevron.right", "Next page") {
                flippedBack = false
                store.step(1)
            }.disabled(store.index + 1 == store.pages.count)
            Spacer()
            NotebookButton("magnifyingglass", "Find a page") { showPages = true }
        }
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Notebook").font(.headline)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a page or source", text: $query).textFieldStyle(.plain)
            }.padding(8).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            Picker("Pages", selection: $onlySaved) {
                Text("All pages").tag(false)
                Text("Bookmarks").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            let matches = store.matches(query, bookmarksOnly: onlySaved)
            if matches.isEmpty {
                Text("No matching pages").foregroundStyle(.secondary).padding(.vertical, 10)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(matches) { page in
                            Button {
                                flippedBack = (store.pages.firstIndex(where: { $0.id == page.id }) ?? 0) < store.index
                                store.select(page.id)
                                showPages = false
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: page.saved ? "bookmark.fill" : "doc.text")
                                        .foregroundStyle(page.saved ? ribbonColor : .secondary)
                                    Text(page.name).lineLimit(1)
                                    Spacer()
                                    if store.selected == page.id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                }.padding(8).contentShape(Rectangle())
                                    .background(Color.accentColor.opacity(store.selected == page.id ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: min(270, CGFloat(matches.count) * 38))
            }
        }.padding(15).frame(width: 300)
    }
}

private struct PageTurn: ViewModifier, Animatable {
    var degrees: Double
    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(degrees), axis: (0,1,0), anchor: .leading, perspective: 0.55)
            .opacity(max(0, 1 - abs(degrees)/22)).brightness(-abs(degrees)/160)
    }
}

private struct BookmarkRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: rect.width, y: 0))
            path.addLine(to: CGPoint(x: rect.width, y: rect.height))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.height - 9))
            path.addLine(to: CGPoint(x: 0, y: rect.height))
            path.closeSubpath()
        }
    }
}

private struct NotebookCoils: View {
    var body: some View {
        Canvas { context, size in
            let count = max(2, Int(size.height / 43))
            let step = size.height/CGFloat(count)
            for index in 0..<count {
                let y = (CGFloat(index) + 0.5)*step
                let x = size.width - 9
                let hole = Path(ellipseIn: CGRect(x: x-6, y: y-6, width: 12, height: 12))
                context.fill(hole, with: .color(.black.opacity(0.72)))
                context.stroke(hole, with: .color(Color.gray.opacity(0.56)), lineWidth: 1.7)
                let ring = Path(roundedRect: CGRect(x: 0, y: y-4, width: x+3, height: 8), cornerRadius: 4)
                context.fill(ring, with: .linearGradient(Gradient(colors: [0.18, 0.65, 0.98, 0.72, 0.30, 0.15].map { Color(white: $0) }),
                        startPoint: .init(x: 0, y: y-4), endPoint: .init(x: 0, y: y+4)))
                context.stroke(ring, with: .color(.black.opacity(0.22)), lineWidth: 0.6)
            }
        }.shadow(color: .black.opacity(0.24), radius: 2.5, y: 2)
    }
}

private struct NotebookButton: View {
    let symbol, title: String
    let action: () -> Void
    @State private var hover = false
    init(_ symbol: String, _ title: String, action: @escaping () -> Void) {
        self.symbol = symbol; self.title = title; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 30, height: 30)
                .background(.primary.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.accessibilityLabel(title).help(title)
    }
}
