import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PhoneProfileHeader: View {
    let title: String
    let username: String?
    let userID: String?
    var banner: PhoneBannerStore
    var avatars: PhoneAvatarStore
    var profile: BrowserProfile?
    var allowEditing = true
    @State private var avatarSelectionError: String?
    @State private var photoSelection: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var isLoadingSelection = false
    @State private var selectionError: String?
    private var isBusy: Bool { isLoadingSelection || banner.isImporting }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
                .overlay(alignment: .topTrailing) { bannerMenu.padding(12) }
                .overlay(alignment: .bottomLeading) {
                    PhoneAvatarEditor(userID: userID, displayName: title, store: avatars, profile: profile, error: $avatarSelectionError, allowEditing: allowEditing)
                        .offset(y: 32).padding(.leading, 18)
                }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title2.weight(.semibold))
                if let username { Text("@" + username).font(.subheadline).foregroundStyle(.secondary) }
                else { Text("Make yourself at home.").font(.subheadline).foregroundStyle(.secondary) }
                Text("Pictures can be animated; banners use a still frame. Up to 5 MB each.")
                    .font(.caption2).foregroundStyle(.secondary).padding(.top, 7)
                if let error = selectionError ?? avatarSelectionError ?? avatars.errorMessage ?? banner.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red).padding(.top, 6)
                        .accessibilityLabel("Profile image error: " + error)
                }
            }.padding(.horizontal, 20).padding(.top, 42).padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .photosPicker(isPresented: $showPhotos, selection: $photoSelection, matching: .images, preferredItemEncoding: .current)
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.png, .jpeg, .heic, .heif, .gif]) { result in
            switch result {
            case .success(let url):
                Task { await importFile(url) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { selectionError = error.localizedDescription }
            }
        }
        .task(id: BannerLoadIdentity(userID: userID, storageAvailable: banner.storageAvailable)) {
            guard banner.storageAvailable else { return }
            await banner.load(for: userID, force: true)
        }
        .task(id: photoSelection) {
            guard let item = photoSelection else { return }
            isLoadingSelection = true; selectionError = nil; banner.clearError()
            defer { isLoadingSelection = false }
            do {
                guard let selected = try await item.loadTransferable(type: PhoneBannerSelection.self) else { throw PhoneBannerError.fileAccess }
                try Task.checkCancellation()
                try await banner.setImage(selected.data, for: userID)
            } catch {
                if !Task.isCancelled && error as? PhoneBannerError != .superseded { selectionError = error.localizedDescription }
            }
        }
    }

    private struct BannerLoadIdentity: Hashable { let userID: String?; let storageAvailable: Bool }
    private struct BannerOwnerIdentity: Hashable { let userID: String?; let profileID: UUID? }

    private var cover: some View {
        PhoneBannerCover(image: banner.image(for: userID))
            // A different owner starts a new cover immediately, without retaining the old image.
            .id(BannerOwnerIdentity(userID: userID, profileID: profile?.id)).transition(.identity)
            .frame(height: 154)
            .accessibilityLabel("Profile banner")
    }

    private var bannerMenu: some View {
        Menu {
            Button("Choose from Photos", systemImage: "photo.on.rectangle") { selectionError = nil; showPhotos = true }
            Button("Choose from Files", systemImage: "folder") { selectionError = nil; showFiles = true }
            if banner.hasImage(for: userID) {
                Button("Remove banner", systemImage: "trash", role: .destructive) { selectionError = nil; banner.removeImage(for: userID) }
            }
        } label: {
            HStack(spacing: 5) {
                if isBusy { ProgressView().controlSize(.small) }
                else { Image(systemName: "photo") }
                Text("Edit banner")
            }
            .font(.caption.weight(.semibold)).padding(.horizontal, 11).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
        }
        .tint(.primary).disabled(!allowEditing || isBusy || !banner.storageAvailable).accessibilityIdentifier("profile.banner.edit")
    }

    private func importFile(_ url: URL) async {
        isLoadingSelection = true; selectionError = nil; banner.clearError()
        defer { isLoadingSelection = false }
        do {
            let data = try await Task.detached(priority: .userInitiated) { try PhoneBannerDecoder.readFile(at: url) }.value
            try Task.checkCancellation()
            try await banner.setImage(data, for: userID)
        } catch {
            if !Task.isCancelled && error as? PhoneBannerError != .superseded { selectionError = error.localizedDescription }
        }
    }
}

/// Read-only identity for the browser dropdown; editing remains on the Profile page.
struct PhoneProfileMenuHeader: View {
    let title: String
    let userID: String?
    var profile: BrowserProfile
    var banner: PhoneBannerStore
    var avatars: PhoneAvatarStore
    var isPrivate = false
    var visible = true
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var bannerHeight: CGFloat { isPrivate ? 28 : verticalSizeClass == .compact ? 48 : 104 }
    private var avatarSize: CGFloat { isPrivate ? 34 : 46 }
    private var avatarOverlap: CGFloat { isPrivate ? 0 : 20 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if isPrivate {
                    LinearGradient(colors: [Color.primary.opacity(0.15), Color.primary.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .overlay(alignment: .trailing) { Image(systemName: "eye.slash").font(.system(size: 22, weight: .light)).foregroundStyle(.secondary.opacity(0.45)).padding(.trailing, 14) }
                } else { PhoneBannerCover(image: banner.image(for: userID)) }
            }
            .frame(height: bannerHeight).clipped().accessibilityHidden(true)
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if isPrivate {
                        Image(systemName: "eye.slash").font(.system(size: 18, weight: .light)).foregroundStyle(.secondary)
                            .frame(width: 34, height: 34).background(PhoneTheme.surface, in: Circle())
                    } else {
                        PhoneProfileAvatar(userID: userID, displayName: title, size: avatarSize, store: avatars, profile: profile, visible: visible)
                    }
                }
                .padding(3).background(PhoneTheme.surface, in: Circle())
                .offset(y: -avatarOverlap).padding(.bottom, -avatarOverlap)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isPrivate ? "Private browsing" : title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                    Text(isPrivate ? "This session only" : profile.name)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, isPrivate ? 0 : 8)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    .padding(.top, isPrivate ? 13 : 21)
            }
            .padding(.horizontal, 11)
            .padding(.top, isPrivate ? 8 : 0).padding(.bottom, isPrivate ? 8 : 10)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 11))
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .id(OwnerIdentity(userID: userID, profileID: profile.id, privateMode: isPrivate)).transition(.identity)
        .task(id: LoadIdentity(userID: userID, profileID: profile.id, ready: banner.storageAvailable, privateMode: isPrivate)) {
            guard !isPrivate, banner.storageAvailable else { return }
            await banner.load(for: userID)
        }
    }
    private struct OwnerIdentity: Hashable { let userID: String?; let profileID: UUID; let privateMode: Bool }
    private struct LoadIdentity: Hashable { let userID: String?; let profileID: UUID; let ready: Bool; let privateMode: Bool }
}

private struct PhoneBannerCover: View {
    var image: PhoneBannerImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(decorative: image.cgImage, scale: 1).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        .id(image.id).transition(.opacity)
                } else { PhoneDefaultBanner().transition(.opacity) }
            }
            .animation(PhoneMotion.animation(PhoneMotion.quick, reduceMotion: reduceMotion), value: image?.id)
        }
    }
}

private struct PhoneDefaultBanner: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.10, green: 0.16, blue: 0.17), Color(red: 0.17, green: 0.36, blue: 0.33),
                                Color(red: 0.54, green: 0.75, blue: 0.64)], startPoint: .bottomLeading, endPoint: .topTrailing)
            .overlay {
                GeometryReader { geometry in
                    Path { path in
                        for index in 0..<6 {
                            let inset = CGFloat(index) * 25
                            path.addEllipse(in: CGRect(x: geometry.size.width * 0.50 - inset, y: -110 - inset,
                                                       width: 220 + inset * 2, height: 220 + inset * 2))
                        }
                    }.stroke(.white.opacity(0.12), lineWidth: 1)
                }
            }.accessibilityHidden(true)
    }
}

/// The system supplies a temporary file, which is checked and read before its permission ends.
private struct PhoneBannerSelection: Transferable, Sendable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            PhoneBannerSelection(data: try PhoneBannerDecoder.readFile(at: received.file))
        }
    }
}
