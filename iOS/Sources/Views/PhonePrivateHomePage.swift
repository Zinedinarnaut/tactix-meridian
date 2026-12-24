import SwiftUI
import UniformTypeIdentifiers

struct PhonePrivateHomePage: View {
    @Bindable var home: PhoneHomeStore
    @State private var importing = false
    @State private var username = ""
    @State private var password = ""
    @State private var localError: String?
    @State private var pending = false
    @State private var signOutConfirmation = false
    @State private var request: Task<Void, Never>?
    @FocusState private var passwordFocused: Bool
    var body: some View {
        List {
            if let user = home.user {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "person.crop.circle").font(.system(size: 48, weight: .light)).foregroundStyle(.secondary).padding(.bottom, 4)
                        Text(user.title).font(.title2.weight(.semibold))
                        Text("@" + user.username).foregroundStyle(.secondary)
                        Text(user.role == .admin ? "Administrator" : "Household member").font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 10)
                    LabeledContent("Home", value: home.statusLabel)
                    Button("Refresh connection") { Task { await home.refresh() } }.disabled(home.isBusy)
                    Button("Sign out on this iPhone…", role: .destructive) { signOutConfirmation = true }.disabled(home.isBusy)
                }
            } else {
                Section {
                    Text("Welcome to Private Home").font(.title2.weight(.semibold))
                    Text("Sign in to your existing household account using your Mac's public connection profile.").font(.subheadline).foregroundStyle(.secondary)
                }
                Section {
                    Button(home.hasConnectionProfile ? "Replace connection profile…" : "Import connection profile…", systemImage: "square.and.arrow.down") { importing = true }.disabled(home.isBusy)
                    if let endpoint = home.endpoint { Text(endpoint.url.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                } header: { Text("1. Connect to Home") } footer: {
                    Text("On your Mac, open Meridian Settings → Profile → Connect iPhone. AirDrop the exported connection profile to this iPhone, then import it here. It contains the public server address and certificate pin.")
                }
                if home.hasConnectionProfile {
                    Section {
                        TextField("Username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                            .submitLabel(.next).onSubmit { passwordFocused = true }
                        SecureField("Password", text: $password).textContentType(.password).focused($passwordFocused)
                            .submitLabel(.go).onSubmit(signIn).privacySensitive()
                        Button(action: signIn) {
                            HStack { Text("Sign in"); Spacer(); if pending || home.isBusy { ProgressView() } }
                        }.disabled(!canSignIn)
                    } header: { Text("2. Sign in") } footer: {
                        Text("Create a household account on your Mac if you don't have one. Your password is not saved by Meridian.")
                    }
                }
                LabeledContent("Home", value: home.statusLabel)
            }
            if home.hasPendingRevocation {
                Section {
                    Text("You're signed out here. Home still needs to confirm server revocation.").font(.caption).foregroundStyle(.secondary)
                    Button("Retry sign-out confirmation") { Task { await home.finishSignOut() } }.disabled(home.isBusy)
                }
            }
            if let message = localError ?? home.message {
                Section { Label(message, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Section { Text("Your private Home connection stays separate from Meridian account sync and website logins.").font(.caption).foregroundStyle(.secondary) }
        }.navigationTitle("Private Home").navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls): if let url = urls.first { importProfile(url) }
                case .failure(let error): localError = error.localizedDescription
                }
            }
            .confirmationDialog("Sign out of Private Home on this iPhone?", isPresented: $signOutConfirmation, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await home.signOut() } }
            }
            .task { await home.restore() }
            .onDisappear { password = ""; request?.cancel(); request = nil }
    }
    private var canSignIn: Bool { !pending && !home.isBusy && home.hasConnectionProfile && HomeUser.validUsername(username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) && !password.isEmpty && password.utf8.count <= 1_024 }
    private func signIn() {
        guard canSignIn else { return }
        let name = username; let secret = password; password = ""; pending = true; localError = nil; passwordFocused = false
        request = Task {
            defer { pending = false; request = nil }
            await home.signIn(username: name, password: secret)
        }
    }
    private func importProfile(_ url: URL) {
        localError = nil
        request = Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() }; request = nil }
            do { try await home.importConnectionProfile(from: url) }
            catch { localError = error.localizedDescription }
        }
    }
}
