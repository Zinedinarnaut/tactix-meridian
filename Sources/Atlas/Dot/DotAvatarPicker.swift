import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct DotAvatarPicker: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: DotAvatarStyle?
    @State private var name = ""
    @State private var editing = false
    @State private var importing = false
    @State private var removeImage = false
    @State private var message: String?
    @FocusState private var nameFocused: Bool

    private var selected: DotAvatarStyle { .resolve(dot.avatarID, hasImage: dot.avatarImage != nil) }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 5)
    private let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    portrait.id("portrait")
                    if let message {
                        Text(message).font(.callout).foregroundStyle(dotTint)
                            .multilineTextAlignment(.center).padding(.bottom, 14)
                    }
                    LazyVGrid(columns: columns, spacing: 10) {
                        utility(icon: "plus", help: dot.avatarImage == nil ? "Add an image" : "Replace your image") {
                            Task { await chooseImage() }
                        }.disabled(importing)
                        ForEach(DotAvatarStyle.plush) { tile($0) }
                    }
                    Text("Custom").font(.system(size: 14)).foregroundStyle(.white.opacity(0.54))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 27).padding(.bottom, 10)
                    LazyVGrid(columns: columns, spacing: 10) {
                        utility(icon: "sparkles", help: "Surprise me") {
                            if let choice = DotAvatarStyle.pixel.filter({ $0 != selected }).randomElement() { select(choice) }
                        }
                        if dot.avatarImage != nil {
                            tile(.custom).contextMenu {
                                Button("Replace image…") { Task { await chooseImage() } }
                                Button("Remove image", role: .destructive) { removeImage = true }
                            }
                        }
                        ForEach(DotAvatarStyle.pixel) { tile($0) }
                    }
                    if dot.avatarImage != nil {
                        Button("Remove imported image", role: .destructive) { removeImage = true }
                            .buttonStyle(SettingsActionButtonStyle(destructive: true)).padding(.top, 18)
                    }
                }.padding(.horizontal, 24).padding(.bottom, 24)
            }
            .onChange(of: editing) {
                if editing {
                    reader.scrollTo("portrait", anchor: .top)
                    nameFocused = true
                }
            }
            .onChange(of: selected) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { reader.scrollTo("portrait", anchor: .top) }
            }
        }
        .scrollIndicators(.hidden)
        .frame(width: 520, height: min(640, max(320, (NSScreen.main?.visibleFrame.height ?? 800) - 168)))
        .background(DotStyle.canvas)
        .overlay(alignment: .topTrailing) {
            DotIcon("xmark", "Close appearance") {
                if saveName() { dismiss() }
            }.keyboardShortcut(.cancelAction)
                .background(DotStyle.canvas.opacity(0.9), in: Circle()).padding(18)
        }
        .foregroundStyle(.white)
        .tint(dotTint)
        .dotAppearance(dot)
        .sheet(isPresented: $removeImage) {
            AtlasConfirmation(title: "Remove the imported image?",
                              detail: "This removes the copy saved with Dot. Your original file stays on your Mac.",
                              actionTitle: "Remove image", destructive: true) {
                dot.setAvatarImage(nil)
                message = dot.error
            }
        }
    }

    private var portrait: some View {
        VStack(spacing: 14) {
            DotAvatar(size: 103, working: dot.isRunning)
                .id(selected).transition(.scale(scale: 0.86).combined(with: .opacity))
                .animation(reduceMotion ? nil : .spring(duration: 0.31, bounce: 0.22), value: selected)
            Group {
                if editing {
                    HStack(spacing: 4) {
                        DotIcon("xmark", "Cancel rename") { editing = false; message = nil }
                        TextField("Name", text: $name)
                            .textFieldStyle(.plain).focused($nameFocused)
                            .onSubmit { _ = saveName() }
                            .onExitCommand { editing = false; message = nil }
                        DotIcon("checkmark", "Save name") { _ = saveName() }
                    }
                } else {
                    Button { edit() } label: {
                        Text(verbatim: dot.name).minimumScaleFactor(0.6)
                    }.buttonStyle(.plain).help("Rename Dot")
                }
            }.font(.system(size: 31, weight: .semibold))
                .multilineTextAlignment(.center).lineLimit(1).frame(height: 42)
        }.padding(.top, 32).padding(.bottom, 31)
    }

    private func tile(_ style: DotAvatarStyle) -> some View {
        let picked = style == selected
        return Button {
            if picked { edit() } else { select(style) }
        } label: {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .background(Color(white: hover == style ? 0.17 : 0.101), in: shape)
                .overlay {
                    DotAvatar(size: 65, style: style, animate: hover == style || picked)
                        .scaleEffect(hover == style && !reduceMotion ? 1.055 : 1)
                }
                .overlay { if picked { shape.strokeBorder(.white, lineWidth: 1.8) } }
                .overlay(alignment: .bottomTrailing) {
                    if picked {
                        Image(systemName: "pencil").font(.system(size: 15, weight: .medium))
                            .frame(width: 25, height: 25)
                            .background(DotStyle.canvas.opacity(0.94), in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.12), lineWidth: 0.5)).padding(6)
                    }
                }.contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(picked ? "Rename Dot" : style.label)
        .accessibilityLabel(picked ? "\(style.label), rename Dot" : style.label)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .onHover { inside in
            if inside { hover = style } else if hover == style { hover = nil }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover == style)
    }

    private func utility(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .background(Color(white: 0.101), in: shape)
                .overlay {
                    if importing && icon == "plus" { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName: icon).font(.system(size: 23, weight: .light))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }.contentShape(shape)
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private func edit() {
        name = dot.name
        message = nil
        editing = true
    }

    private func saveName() -> Bool {
        guard editing else { return true }
        guard dot.rename(name) else { message = dot.error; return false }
        editing = false
        message = nil
        return true
    }

    private func select(_ style: DotAvatarStyle) {
        guard saveName() else { return }
        dot.selectAvatar(style.rawValue)
        message = dot.error
    }

    private func chooseImage() async {
        guard !importing, saveName() else { return }
        importing = true
        defer { importing = false }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .heic, .heif]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Choose an image for Dot"
        panel.message = "PNG, JPEG, HEIC, GIF or animated PNG up to 1 MB. Stored with this profile."
        panel.prompt = dot.avatarImage == nil ? "Add image" : "Replace image"
        guard let window = NSApp.keyWindow else { return }
        let response = await panel.beginSheetModal(for: window)
        guard response == .OK, let url = panel.url else { return }
        do {
            let data = try await Task.detached(priority: .userInitiated) { try DotAvatarImport.read(url) }.value
            guard dot.storageAvailable, !Task.isCancelled else { return }
            dot.setAvatarImage(data)
            guard dot.avatarImage == data else { message = dot.error; return }
            select(.custom)
        } catch { message = error.localizedDescription }
    }
}

enum DotAvatarImport {
    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw ProfileAvatarError.fileAccess }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ProfileAvatarError.fileAccess
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: DotAvatarStyle.imageLimit + 1) ?? Data()
        guard data.count <= DotAvatarStyle.imageLimit else {
            throw NSError(domain: "Atlas.DotAvatar", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Choose a smaller image or animation, up to 1 MB."])
        }
        _ = try ProfileAvatarDecoder.decode(data, limits: DotAvatarStyle.decodeLimits)
        return data
    }
}
