import SwiftUI

@MainActor
struct ProfileIdentityCard: View {
    let user: HomeUser?
    let profile: BrowserProfile
    let avatars: ProfileAvatarStore
    let banners: ProfileBannerStore
    let canEdit: Bool
    let openAccount: () -> Void
    @State private var showDecorations = false

    private var title: String { user?.title ?? profile.name }
    private var saving: Bool { avatars.isImporting || banners.isImporting }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            HStack(alignment: .center, spacing: 19) {
                avatar.padding(.top, -54)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title).font(.system(size: 23, weight: .semibold))
                        .lineLimit(1).truncationMode(.tail).textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                    if let user {
                        Text(verbatim: "@" + user.username)
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .lineLimit(1).textSelection(.enabled)
                    } else {
                        Button(action: openAccount) {
                            HStack(spacing: 4) {
                                Text("Account settings")
                                Image(systemName: "arrow.right").font(.system(size: 10, weight: .medium))
                            }
                        }.buttonStyle(.link).font(.system(size: 12))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                editMenu
            }
            .padding(.horizontal, 28).padding(.bottom, 23).padding(.top, 14)
            if saving {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(banners.isImporting ? "Saving banner…" : "Saving profile picture…")
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .padding(.horizontal, 28).padding(.bottom, 14)
            } else if let error = banners.errorMessage ?? avatars.errorMessage {
                Label(error, systemImage: "info.circle").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 28).padding(.bottom, 15)
            }
        }
        .sheet(isPresented: $showDecorations) {
            AvatarDecorationPicker(userID: user?.id, displayName: title, avatars: avatars)
        }
    }

    private var avatar: some View {
        Button { Task { await avatars.chooseImage(for: user?.id) } } label: {
            ProfileAvatar(userID: user?.id, size: 104, displayName: title, store: avatars)
                .padding(7).background(AtlasTheme.canvas, in: Circle())
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "camera.fill").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 29, height: 29)
                        .background(AtlasTheme.canvas, in: Circle())
                        .overlay { Circle().stroke(AtlasTheme.line, lineWidth: 1) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Change your static or animated profile picture")
        .accessibilityLabel("Change profile picture")
        .disabled(!canEdit || saving)
    }

    private var editMenu: some View {
        Menu {
            Button(avatars.hasImage(for: user?.id) ? "Change picture…" : "Choose picture…", systemImage: "camera") {
                Task { await avatars.chooseImage(for: user?.id) }
            }
            Button("Avatar decorations…", systemImage: "sparkles") { showDecorations = true }
            if avatars.hasImage(for: user?.id) {
                Button("Remove picture", role: .destructive) { avatars.removeImage(for: user?.id) }
            }
            Divider()
            Button(banners.hasImage(for: user?.id) ? "Change banner…" : "Choose banner…", systemImage: "photo") {
                Task { await banners.chooseImage(for: user?.id) }
            }
            if banners.hasImage(for: user?.id) {
                Button("Remove banner", role: .destructive) { banners.removeImage(for: user?.id) }
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "pencil")
                Text("Edit profile")
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 13).frame(height: 33)
            .background(.primary.opacity(0.045), in: Capsule())
            .overlay { Capsule().strokeBorder(AtlasTheme.line) }
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Edit profile").disabled(!canEdit || saving)
    }

    private var cover: some View {
        Color.clear.aspectRatio(4.5, contentMode: .fit)
            .frame(minHeight: 144, maxHeight: 286)
            .frame(maxWidth: .infinity)
            .overlay {
                if let image = banners.image(for: user?.id)?.cgImage {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    ProfileCoverArtwork(accent: profile.accent.color)
                }
            }
            .clipped().accessibilityHidden(true)
    }
}

/// The browser dropdown shares the account's actual appearance without edit controls.
struct ProfileMenuIdentityCard: View {
    let userID: String?
    let title: String
    let username: String?
    let profileName: String
    let needsLogin: Bool
    var avatars: ProfileAvatarStore
    var banners: ProfileBannerStore
    var accent: Color

    @State private var hovered = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geometry in
                Group {
                    if let image = banners.image(for: userID)?.cgImage {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        ProfileCoverArtwork(accent: accent)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.14)], startPoint: .center, endPoint: .bottom))
            }.frame(height: 88).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 10) {
                ProfileAvatar(userID: userID, size: 50, displayName: title, store: avatars)
                    .padding(5).background(AtlasTheme.canvas, in: Circle()).padding(.top, -21)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text(needsLogin ? "Sign in or register" : username.map { "@" + $0 } ?? profileName)
                        .font(.system(size: 11)).foregroundStyle(needsLogin ? Color.accentColor : .secondary)
                        .lineLimit(1)
                }.padding(.top, 9)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary).padding(.top, 19)
            }.padding(.horizontal, 12).padding(.bottom, 12)
        }
        .background(Color.primary.opacity(hovered ? 0.05 : 0.02))
        .clipShape(RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: AtlasMetrics.panelRadius, style: .continuous).strokeBorder(AtlasTheme.line).allowsHitTesting(false) }
        .contentShape(Rectangle()).onHover { hovered = $0 }
        .id(Identity(userID: userID, profileName: profileName)).transition(.identity)
        .accessibilityElement(children: .combine)
    }
    private struct Identity: Hashable { let userID: String?; let profileName: String }
}

private struct ProfileCoverArtwork: View {
    var accent: Color
    var body: some View {
        GeometryReader { geometry in
            LinearGradient(colors: [Color(red: 0.07, green: 0.15, blue: 0.17), accent.opacity(0.65), Color(red: 0.63, green: 0.86, blue: 0.79)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                ForEach(0..<5) { index in
                    Ellipse().stroke(.white.opacity(0.10), lineWidth: 1)
                        .frame(width: geometry.size.width * 0.95 + CGFloat(index) * 65, height: 170 + CGFloat(index) * 40)
                        .rotationEffect(.degrees(-18)).offset(x: geometry.size.width * 0.26, y: 65)
                }
            }
            .overlay(alignment: .trailing) {
                AtlasBrandMark(size: min(72, geometry.size.height * 0.45)).opacity(0.20)
                    .padding(.trailing, min(48, geometry.size.width * 0.08))
            }
            .clipped()
        }.accessibilityHidden(true)
    }
}
