import SwiftUI

enum HomeAuthenticationRoute: String, CaseIterable, Identifiable {
    case signIn, register
    var id: Self { self }
    var title: String { self == .signIn ? "Sign in" : "Create account" }
}

/// Transient form values. Passwords are never placed in UserDefaults, the
/// browser renderer, profile metadata, or any persisted presentation state.
struct HomeAuthenticationFields {
    var username = ""
    var displayName = ""
    var password = ""
    var confirmation = ""
    mutating func clearSecrets() { password = ""; confirmation = "" }
}

@MainActor
struct HomeAuthenticationPage: View {
    @Bindable var account: HomeAccountStore
    @State private var route: HomeAuthenticationRoute = .signIn
    @State private var fields = HomeAuthenticationFields()
    @State private var choseRoute = false
    @State private var localError: String?
    @State private var submission: Task<Void, Never>?
    @State private var isSubmitting = false

    var body: some View {
        HomeAuthenticationForm(route: route, fields: $fields, hasInvitation: account.hasInvitation,
            isBusy: account.isBusy || isSubmitting,
            serviceFound: account.endpoint != nil && account.state == .signedOut,
            message: localError ?? account.message,
            canSubmit: canSubmit, selectRoute: { choseRoute = true; route = $0 },
            checkInvitation: { Task { await account.prepareSignIn() } }, submit: submit)
        .onAppear { preferReadyInvitation() }
        .onChange(of: account.hasInvitation) { preferReadyInvitation() }
        .onChange(of: account.registrationMayHaveCompleted) { _, uncertain in
            if uncertain { route = .signIn; choseRoute = true }
        }
        .onChange(of: route) {
            fields.clearSecrets()
            localError = nil
        }
        .onDisappear {
            fields.clearSecrets()
            submission?.cancel(); submission = nil; isSubmitting = false
            account.cancelSignIn()
        }
    }

    private var canSubmit: Bool {
        let username = fields.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !account.isBusy, !isSubmitting, HomeUser.validUsername(username), !fields.password.isEmpty,
              fields.password.utf8.count <= 1_024 else { return false }
        if route == .register {
            return account.hasInvitation && fields.password.count >= 12 && fields.password == fields.confirmation
                && fields.displayName.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count <= 80
                && !fields.displayName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        return true
    }
    private func preferReadyInvitation() {
        if account.hasInvitation && !choseRoute && !account.registrationMayHaveCompleted { route = .register }
    }
    private func submit() {
        guard canSubmit else { return }
        localError = nil
        let username = fields.username
        let password = fields.password
        let displayName = fields.displayName
        let registering = route == .register
        fields.clearSecrets()
        isSubmitting = true
        submission = Task {
            defer { isSubmitting = false; submission = nil }
            if registering { await account.createAccount(username: username, password: password, displayName: displayName) }
            else { await account.signIn(username: username, password: password) }
        }
    }
}

/// Presentation-only auth content. A preview or isolated UI harness can display
/// either route with synthetic bindings and no account, network, or Keychain IO.
@MainActor
struct HomeAuthenticationForm: View {
    var route: HomeAuthenticationRoute
    @Binding var fields: HomeAuthenticationFields
    var hasInvitation: Bool
    var isBusy: Bool
    var serviceFound: Bool
    var message: String?
    var canSubmit: Bool
    var selectRoute: (HomeAuthenticationRoute) -> Void
    var checkInvitation: () -> Void
    var submit: () -> Void
    @FocusState private var focus: Field?
    private enum Field { case username, displayName, password, confirmation }
    private var creating: Bool { route == .register }
    private var fieldsDisabled: Bool { isBusy || creating && !hasInvitation }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            heading
            routePicker
            if creating { invitationNotice }
            VStack(alignment: .leading, spacing: 13) {
                if creating {
                    field("Display name", hint: "How your household sees you", active: focus == .displayName) {
                        TextField("Your name", text: $fields.displayName)
                            .focused($focus, equals: .displayName).onSubmit { focus = .username }
                    }
                }
                field("Username", hint: creating ? "3–32 letters, numbers, dots, underscores or hyphens" : nil, active: focus == .username) {
                    TextField("Your household username", text: $fields.username)
                        .autocorrectionDisabled().textContentType(nil)
                        .focused($focus, equals: .username).onSubmit { focus = .password }
                }
                field("Password", hint: creating ? "At least 12 characters. Your password is never saved." : nil, active: focus == .password) {
                    SecureField(creating ? "Choose a password" : "Enter your password", text: $fields.password)
                        .textContentType(nil).privacySensitive()
                        .focused($focus, equals: .password)
                        .onSubmit { if creating { focus = .confirmation } else { submitIfReady() } }
                }
                if creating {
                    field("Confirm password", active: focus == .confirmation) {
                        SecureField("Enter your password again", text: $fields.confirmation)
                            .textContentType(nil).privacySensitive()
                            .focused($focus, equals: .confirmation).onSubmit(submitIfReady)
                    }
                    if !fields.confirmation.isEmpty && fields.password != fields.confirmation {
                        Text("The passwords do not match.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
            }.disabled(fieldsDisabled)
            if let message {
                Label { Text(message).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(11).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(message)
            }
            HStack(spacing: 10) {
                if isBusy { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                Button(route.title, action: submitIfReady)
                    .buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(!canSubmit)
            }
            if !isBusy && !serviceFound && !creating {
                Button("Find Private Home", action: checkInvitation).buttonStyle(SettingsActionButtonStyle())
            }
            Divider()
            Label("Only your household's Private Home account. Your website accounts stay separate.", systemImage: "house")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13))
        .onChange(of: route) { focus = creating ? .displayName : .username }
    }

    private var heading: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: creating ? "person.badge.plus" : "person.crop.circle")
                .font(.system(size: 22, weight: .regular)).foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(creating ? "Make yourself at Home" : "Welcome back")
                    .font(.system(size: 19, weight: .semibold))
                Text(creating ? "Create your profile with a household invitation." : "Sign in to your household's Private Home.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }.padding(.top, 2)
            Spacer(minLength: 0)
        }
    }
    private var routePicker: some View {
        HStack(spacing: 3) {
            ForEach(HomeAuthenticationRoute.allCases) { item in
                Button { selectRoute(item) } label: {
                    Text(item.title).font(.system(size: 12, weight: route == item ? .semibold : .regular))
                        .foregroundStyle(route == item ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity).frame(height: 31)
                        .background(route == item ? AtlasTheme.canvas : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .overlay { if route == item { RoundedRectangle(cornerRadius: 6).stroke(AtlasTheme.line, lineWidth: 1) } }
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).disabled(isBusy)
                    .accessibilityAddTraits(route == item ? .isSelected : [])
            }
        }.padding(3).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
    private var invitationNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: hasInvitation ? "checkmark.circle" : "envelope")
                .foregroundStyle(hasInvitation ? Color.accentColor : Color.secondary).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(hasInvitation ? "Your invitation is ready" : "An invitation is required")
                    .font(.system(size: 12, weight: .medium))
                Text(hasInvitation ? "Choose your own username and password below." : "Ask your household administrator for an invitation on this Mac, then check again.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !hasInvitation {
                    Button("Check for invitation", action: checkInvitation)
                        .buttonStyle(SettingsActionButtonStyle()).disabled(isBusy).padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(AtlasTheme.line, lineWidth: 1) }
    }
    private func field<Content: View>(_ title: String, hint: String? = nil, active: Bool, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium))
            content().textFieldStyle(.plain).font(.system(size: 13)).padding(.horizontal, 11).frame(height: 37)
                .background(AtlasTheme.canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(active ? Color.accentColor.opacity(0.65) : AtlasTheme.line, lineWidth: 1) }
                .accessibilityLabel(title)
            if let hint { Text(hint).font(.system(size: 10.5)).foregroundStyle(.secondary) }
        }
    }
    private func submitIfReady() { if canSubmit && !isBusy { submit() } }
}
