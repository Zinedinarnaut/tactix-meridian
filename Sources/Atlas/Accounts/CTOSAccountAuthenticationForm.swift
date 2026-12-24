import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Native online sign-in/registration. Transient passwords never enter storage.
@MainActor struct CTOSAccountAuthenticationForm: View {
    @Bindable var account: CTOSAccountStore
    @State private var creating = false
    @State private var username = ""
    @State private var displayName = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var pending = false
    @State private var request: Task<Void, Never>?
    @State private var requestID: UUID?
    @State private var passkeyAvailability: CTOSPasskeyAvailability?
    @State private var waitingForPasskey = false
    @State private var passkeyMessage: String?
    @FocusState private var focus: Field?
    private enum Field { case username, displayName, password, confirmation }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            #if os(macOS)
            Text(creating ? "Create your account" : "Sign in")
                .font(.system(size: 27, weight: .semibold))
            #else
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: creating ? "person.badge.plus" : "person.crop.circle")
                    .font(.system(size: 25, weight: .light)).foregroundStyle(.tint).frame(width: 42, height: 44)
                VStack(alignment: .leading, spacing: 5) {
                    Text(creating ? "Create your account" : "Welcome back").font(.title2.weight(.semibold))
                    Text(creating ? "Choose your own username and password." : "Enter your username and password to continue.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            #endif
            HStack(spacing: 3) {
                routeButton("Sign in", creating: false)
                routeButton("Create account", creating: true)
            }.padding(3).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 13) {
                if creating {
                    field("Display name", focused: focus == .displayName) {
                        TextField("Your name", text: $displayName).focused($focus, equals: .displayName).onSubmit { focus = .username }
                    }
                }
                field("Username", focused: focus == .username) {
                    usernameField.focused($focus, equals: .username).onSubmit { focus = .password }
                }
                #if os(macOS)
                if creating || (!normalizedUsername.isEmpty && !HomeUser.validUsername(normalizedUsername)) {
                    Text("Use 3–32 letters, numbers, dots, underscores or hyphens. Start with a letter or number.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                #else
                if creating { Text("3–32 letters, numbers, dots, underscores or hyphens").font(.caption).foregroundStyle(.secondary) }
                #endif
                field("Password", focused: focus == .password) {
                    SecureField(creating ? "Choose a password" : "Enter your password", text: $password)
                        .privacySensitive().focused($focus, equals: .password)
                        .onSubmit { if creating { focus = .confirmation } else { submit() } }
                }
                if creating {
                    Text("Use at least 12 characters. Your password isn't saved.").font(.caption).foregroundStyle(.secondary)
                    field("Confirm password", focused: focus == .confirmation) {
                        SecureField("Enter your password again", text: $confirmation).privacySensitive()
                            .focused($focus, equals: .confirmation).onSubmit(submit)
                    }
                    if !confirmation.isEmpty && password != confirmation { Text("The passwords don't match.").font(.caption).foregroundStyle(.secondary) }
                }
            }.disabled(!account.isConfigured || account.isBusy || pending || account.hasPendingRevocation)
            if let message = account.message {
                Label(message, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            #if os(macOS)
            Button(action: submit) {
                HStack {
                    if account.isBusy || (pending && !waitingForPasskey) { ProgressView().controlSize(.small) }
                    Text(creating ? "Create account" : "Sign in")
                }
            }
            .buttonStyle(AccountActionStyle(primary: true))
            .disabled(!canSubmit)
            #else
            HStack {
                if account.isBusy || pending { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
                Button(creating ? "Create account" : "Sign in", action: submit)
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!canSubmit)
            }
            #endif
            if !creating { passkeyControls }
            Text("Turn on sync to share saved sites, history and tabs across your devices. Private browsing stays on this device.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: account.endpoint) {
            passkeyAvailability = await AtlasPasskeyBrowser.availability(for: account.endpoint)
        }
        #if os(macOS)
        .onAppear { focus = .username }
        #endif
        .onChange(of: creating) {
            clearSecrets(); passkeyMessage = nil
            #if os(macOS)
            focus = creating ? .displayName : .username
            #endif
        }
        .onChange(of: account.registrationMayHaveCompleted) { _, uncertain in if uncertain { creating = false; clearSecrets() } }
        .onDisappear { cancelRequest(); account.cancelAuthentication(); clearSecrets() }
    }

    @ViewBuilder private var passkeyControls: some View {
        if passkeyAvailability == .ready {
            Divider()
            if waitingForPasskey {
                Text("Finish verification in your browser, then return to TACTIX Meridian.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Cancel passkey sign-in", action: cancelRequest).buttonStyle(.bordered)
            } else {
                Button("Sign in with a passkey or security key", systemImage: "key", action: submitPasskey)
                    #if os(macOS)
                    .buttonStyle(AccountActionStyle(primary: false))
                    #else
                    .buttonStyle(.bordered)
                    #endif
                    .disabled(!canSubmitPasskey)
                if !HomeUser.validUsername(normalizedUsername) {
                    Text("Enter your username to use a passkey or security key.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if let explanation = passkeyAvailability?.explanation, account.isConfigured {
            Label(explanation, systemImage: "key").font(.caption).foregroundStyle(.secondary)
        }
        if let passkeyMessage {
            Label(passkeyMessage, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var usernameField: some View {
        #if os(iOS)
        TextField("Username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
        #else
        TextField("Username", text: $username).autocorrectionDisabled()
        #endif
    }
    private func routeButton(_ title: String, creating value: Bool) -> some View {
        Button { creating = value } label: {
            Text(title).font(.subheadline.weight(creating == value ? .semibold : .regular))
                .foregroundStyle(creating == value ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity).frame(minHeight: 34)
                .background(creating == value ? Color.primary.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).disabled(account.isBusy || pending).accessibilityAddTraits(creating == value ? .isSelected : [])
    }
    private func field<Content: View>(_ title: String, focused: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.medium))
            content().textFieldStyle(.plain).padding(.horizontal, 12).frame(minHeight: 40)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).stroke(focused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12), lineWidth: 1).allowsHitTesting(false) }
                .accessibilityLabel(title)
        }
    }
    private var canSubmit: Bool {
        guard account.isConfigured, !account.isBusy, !pending, !account.hasPendingRevocation,
              HomeUser.validUsername(normalizedUsername), !password.isEmpty, password.utf8.count <= 1_024 else { return false }
        return !creating || (password.count >= 12 && password == confirmation && displayName.unicodeScalars.count <= 80
            && !displayName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains))
    }
    private var normalizedUsername: String { username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var canSubmitPasskey: Bool {
        passkeyAvailability == .ready && !account.isBusy && !pending && !account.hasPendingRevocation && HomeUser.validUsername(normalizedUsername)
    }
    private func submit() {
        guard canSubmit else { return }
        let name = username, secret = password
        let display = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let registering = creating
        let id = UUID(); requestID = id
        clearSecrets(); focus = nil; pending = true; passkeyMessage = nil
        request = Task {
            defer { if requestID == id { pending = false; request = nil; requestID = nil } }
            if registering { await account.register(username: name, password: secret, displayName: display.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : display) }
            else { await account.signIn(username: name, password: secret) }
        }
    }
    private func submitPasskey() {
        guard canSubmitPasskey else { return }
        let name = normalizedUsername
        let id = UUID(); requestID = id
        clearSecrets(); focus = nil; pending = true; waitingForPasskey = true; passkeyMessage = nil
        request = Task {
            defer {
                if requestID == id { pending = false; waitingForPasskey = false; request = nil; requestID = nil }
            }
            do { try await account.signInWithPasskey(username: name, open: AtlasPasskeyBrowser.open) }
            catch is CancellationError { }
            catch { if requestID == id { passkeyMessage = error.localizedDescription } }
        }
    }
    private func cancelRequest() {
        request?.cancel(); request = nil; requestID = nil; pending = false; waitingForPasskey = false
    }
    private func clearSecrets() { password = ""; confirmation = "" }
}

#if os(macOS)
private struct AccountActionStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 41)
            .foregroundStyle(primary ? AtlasTheme.canvas : Color.primary)
            .background(primary ? Color.primary : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
    }
}
#endif

@MainActor private enum AtlasPasskeyBrowser {
    static func availability(for endpoint: CTOSAccountEndpoint?) async -> CTOSPasskeyAvailability {
        guard let endpoint else { return .unavailable }
        return await CTOSAccountClient(endpoint: endpoint).passkeyAvailability()
    }

    static func open(_ url: URL) async throws {
        #if os(macOS)
        // Safari provides system passkeys even when Atlas's embedded browser is the default.
        if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: .init())
        } else if !NSWorkspace.shared.open(url) {
            throw CTOSPasskeyError.browserUnavailable
        }
        #elseif os(iOS)
        guard await UIApplication.shared.open(url) else { throw CTOSPasskeyError.browserUnavailable }
        #endif
    }
}

/// Passkey credentials belong to the signed-in account, not this device's browser profile.
@MainActor struct CTOSPasskeysPanel: View {
    let account: CTOSAccountStore
    @State private var availability: CTOSPasskeyAvailability?
    @State private var keys: [CTOSPasskeyCredential] = []
    @State private var edit: Edit?
    @State private var password = ""
    @State private var name = ""
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    @State private var operationID: UUID?
    @State private var waitingForBrowser = false

    private enum Edit: Equatable { case add, remove(CTOSPasskeyCredential) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if availability == .ready {
                if keys.isEmpty {
                    Text("Add a passkey or a FIDO2 security key to sign in with a PIN, fingerprint or face scan.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(keys) { key in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(key.name, systemImage: "key")
                            Text(key.createdAt, format: .dateTime.year().month().day())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove…", role: .destructive) { beginEditing(.remove(key)) }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(key.name)")
                    }.disabled(operationID != nil || !account.isAuthenticated)
                }
                if let edit { editControls(edit) }
                else if waitingForBrowser {
                    ProgressView().controlSize(.small)
                    Text("Finish verification in your browser, then return to TACTIX Meridian.").font(.subheadline)
                    Button("Cancel enrollment", action: cancelOperation).buttonStyle(.bordered)
                } else {
                    HStack {
                        Button("Add key…", systemImage: "plus") { beginEditing(.add) }
                        #if os(iOS)
                        Button("Refresh", action: refresh)
                        #endif
                        if operationID != nil { ProgressView().controlSize(.small) }
                    }.buttonStyle(.bordered).disabled(operationID != nil || !account.isAuthenticated)
                }
            } else if let explanation = availability?.explanation {
                Label(explanation, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
                if availability == .unreachable { Button("Retry", action: refresh).buttonStyle(.bordered) }
            } else {
                #if os(macOS)
                ProgressView().controlSize(.small).accessibilityLabel("Checking passkey availability")
                #else
                ProgressView("Checking passkey availability…").controlSize(.small)
                #endif
            }
            if let message {
                Label(message, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .task(id: account.user?.id) { await reloadAvailability() }
        .onDisappear { cancelOperation(); edit = nil; clearPassword() }
    }

    private func editControls(_ edit: Edit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if edit == .add {
                TextField("Key name", text: $name)
                    .accessibilityLabel("Key name")
            } else if case .remove(let key) = edit {
                Text("Confirm removal of \(key.name) from your account.").font(.subheadline)
            }
            SecureField("Current password", text: $password)
                .privacySensitive().onSubmit(submit)
            HStack {
                switch edit {
                case .add: Button("Continue in browser", action: submit).buttonStyle(.borderedProminent).disabled(!canSubmit)
                case .remove: Button("Remove key", role: .destructive, action: submit).buttonStyle(.bordered).disabled(!canSubmit)
                }
                Button("Cancel") { self.edit = nil; clearPassword() }.buttonStyle(.bordered)
            }
        }
    }

    private var canSubmit: Bool {
        guard let edit, account.isAuthenticated, !account.isBusy, operationID == nil,
              (1...1_024).contains(password.utf8.count) else { return false }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return edit != .add || ((1...64).contains(label.unicodeScalars.count)
            && !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains))
    }

    private func beginEditing(_ value: Edit) {
        message = nil
        clearPassword()
        name = value == .add ? "TACTIX Meridian passkey" : ""
        edit = value
    }

    private func submit() {
        guard canSubmit, let edit else { return }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var secret = password
        clearPassword(); self.edit = nil; message = nil
        perform { context in
            switch edit {
            case .add:
                let flow = try await account.startPasskeyEnrollment(name: label, password: secret, context: context)
                secret = ""
                try Task.checkCancellation()
                waitingForBrowser = true
                try await AtlasPasskeyBrowser.open(flow.verificationURL)
                try await account.finishPasskeyEnrollment(flow, context: context)
            case .remove(let key):
                try await account.removePasskey(id: key.id, password: secret, context: context)
                secret = ""
            }
            keys = try await account.loadPasskeys(context: context)
        }
    }

    private func refresh() {
        perform { _ in await reloadAvailability() }
    }

    private func reloadAvailability() async {
        let context = account.authenticationContext
        let result = await AtlasPasskeyBrowser.availability(for: account.endpoint)
        guard !Task.isCancelled, account.authenticationContext == context else { return }
        availability = result
        guard result == .ready, account.isAuthenticated else { return }
        do { keys = try await account.loadPasskeys(context: context) }
        catch is CancellationError { }
        catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func perform(_ action: @escaping @MainActor (UUID) async throws -> Void) {
        guard operationID == nil else { return }
        let context = account.authenticationContext
        let id = UUID(); operationID = id; message = nil
        operation = Task {
            defer {
                if operationID == id { operationID = nil; operation = nil; waitingForBrowser = false }
            }
            do { try await action(context) }
            catch is CancellationError { }
            catch { if operationID == id { message = error.localizedDescription } }
        }
    }

    private func cancelOperation() {
        operation?.cancel(); operation = nil; operationID = nil; waitingForBrowser = false
    }

    private func clearPassword() { password = "" }
}
