import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PhoneAvatarEditor: View {
    let userID: String?
    let displayName: String
    var store: PhoneAvatarStore
    var profile: BrowserProfile?
    @Binding var error: String?
    var allowEditing = true
    @State private var photoSelection: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showDecorations = false
    @State private var isLoadingSelection = false

    var body: some View {
        Menu {
            Button("Choose from Photos", systemImage: "photo.on.rectangle") { error = nil; showPhotos = true }
            Button("Choose from Files", systemImage: "folder") { error = nil; showFiles = true }
            Button("Avatar decorations", systemImage: "sparkles") { error = nil; showDecorations = true }
            if store.hasImage(for: userID) {
                Button("Remove profile picture", systemImage: "trash", role: .destructive) { error = nil; store.removeImage(for: userID) }
            }
        } label: {
            PhoneProfileAvatar(userID: userID, displayName: displayName, size: 62, store: store, profile: profile,
                visible: !showDecorations && !showPhotos && !showFiles)
                .padding(5).background(.background, in: Circle())
                .overlay(alignment: .bottomTrailing) {
                    Group {
                        if isLoadingSelection || store.isImporting { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "pencil").font(.system(size: 9, weight: .bold)) }
                    }.frame(width: 22, height: 22).background(.regularMaterial, in: Circle())
                }
        }
        .tint(.primary).disabled(!allowEditing || isLoadingSelection || store.isImporting || !store.storageAvailable)
        .accessibilityLabel("Change profile picture").accessibilityIdentifier("profile.avatar.edit")
        .sheet(isPresented: $showDecorations) { AvatarDecorationPicker(userID: userID, displayName: displayName, avatars: store) }
        .photosPicker(isPresented: $showPhotos, selection: $photoSelection, matching: .images, preferredItemEncoding: .current)
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.png, .jpeg, .heic, .heif, .gif]) { result in
            switch result {
            case .success(let url): Task { await importFile(url) }
            case .failure(let failure): if (failure as? CocoaError)?.code != .userCancelled { error = failure.localizedDescription }
            }
        }
        .task(id: photoSelection) {
            guard let item = photoSelection else { return }
            isLoadingSelection = true; error = nil; store.clearError()
            defer { isLoadingSelection = false }
            do {
                guard let selection = try await item.loadTransferable(type: PhoneAvatarSelection.self) else { throw ProfileAvatarError.fileAccess }
                try Task.checkCancellation()
                try await store.setImage(selection.data, for: userID)
            } catch {
                if !Task.isCancelled && error as? ProfileAvatarError != .superseded { self.error = error.localizedDescription }
            }
        }
    }
    private func importFile(_ url: URL) async {
        isLoadingSelection = true; error = nil; store.clearError()
        defer { isLoadingSelection = false }
        do {
            let data = try await Task.detached(priority: .userInitiated) { try PhoneAvatarImport.readFile(at: url) }.value
            try Task.checkCancellation()
            try await store.setImage(data, for: userID)
        } catch {
            if !Task.isCancelled && error as? ProfileAvatarError != .superseded { self.error = error.localizedDescription }
        }
    }
}

private struct PhoneAvatarSelection: Transferable, Sendable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            PhoneAvatarSelection(data: try PhoneAvatarImport.readFile(at: received.file))
        }
    }
}
