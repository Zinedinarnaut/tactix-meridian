import SwiftUI

/// The credential is write-only from the settings UI. Its value never comes
/// back from the vault to this field, even when replacing an existing key.
struct GroqSetupView: View {
    var assistant: AssistantStore
    @State private var candidate = ""
    @State private var editing = false
    @State private var confirmRemoval = false
    @State private var validation: Task<Void, Never>?
    @State private var problem: String?
    private let console = URL(string: "https://console.groq.com/keys")!
    private var hasKey: Bool { assistant.groqConfigured }
    private var selection: Binding<AssistantProvider> {
        Binding(get: { assistant.configuration.provider }, set: { value in
            assistant.selectProvider(value)
            problem = nil
        })
    }
    private var canCheck: Bool {
        assistant.storageAvailable && !candidate.isEmpty && validation == nil
    }
    private var explanation: String {
        #if os(macOS)
        "Cloud receives your messages and attachments. Connected pages include text or, for visual questions, a snapshot. Disconnect a page to exclude it."
        #else
        "Your cloud provider receives your message, reply preferences and up to one previous exchange. Dot asks before sharing page text. Search sends terms to the tool you choose. Swarm uses three cloud requests. Your key is encrypted in this profile on this device."
        #endif
    }
    private var keyInput: some View {
        SecureField("API key", text: $candidate)
            .privacySensitive().accessibilityIdentifier("assistant.groq.key")
            .autocorrectionDisabled().disabled(validation != nil)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .onSubmit { connect() }
    }
    private var checkTitle: String { validation == nil ? "Connect" : "Checking…" }

    var body: some View {
        content
            .disabled(!assistant.storageAvailable)
            .onDisappear { stopEditing() }
            #if os(macOS)
            .sheet(isPresented: $confirmRemoval) {
                AtlasConfirmation(title: "Remove this profile’s cloud key?",
                                  detail: "This profile will use Apple Intelligence. To revoke the key everywhere, delete it in the provider console.",
                                  actionTitle: "Remove", destructive: true, confirm: removeKey)
            }
            #else
            .alert("Remove this profile’s cloud key?", isPresented: $confirmRemoval) {
                Button("Cancel", role: .cancel) { }
                Button("Remove", role: .destructive, action: removeKey)
            } message: {
                Text("This profile will use Apple Intelligence. To revoke the key everywhere, delete it in the provider console.")
            }
            #endif
    }

    private func removeKey() {
        stopEditing()
        do { try assistant.disconnectGroq() }
        catch { problem = "Couldn’t remove the key. Unlock the profile and try again." }
    }

    #if os(macOS)
    private var content: some View {
        SettingsSection("Connection") {
            SettingsRow("Model", detail: assistant.providerAvailability.reason) {
                if hasKey || assistant.usesGroq {
                    SettingsChoicePicker(title: "Model", selection: selection, choices: [
                        SettingsChoice(AssistantProvider.apple.title, value: .apple, icon: "laptopcomputer"),
                        SettingsChoice(AssistantProvider.groq.title, value: .groq, icon: "cloud", disabled: !hasKey)
                    ]).disabled(validation != nil)
                } else {
                    Label(assistant.providerName, systemImage: "laptopcomputer").foregroundStyle(.secondary)
                }
            }
            if assistant.usesGroq && hasKey && !editing {
                SettingsNote(explanation, icon: "hand.raised")
            } else if !assistant.usesGroq {
                Link("Apple Intelligence settings ↗", destination: URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
                    .font(.system(size: 12)).padding(.horizontal, 14).padding(.bottom, 14)
            }
            Divider().padding(.horizontal, 14)
            if editing {
                keyEditor
            } else {
                SettingsRow(hasKey ? "Cloud key" : "Cloud access",
                            detail: hasKey ? "Encrypted in this profile." : nil) {
                    HStack(spacing: 8) {
                        Button(hasKey ? "Replace key" : "Connect…") {
                            problem = nil
                            editing = true
                        }.buttonStyle(SettingsActionButtonStyle())
                        if hasKey {
                            Button("Remove…") { confirmRemoval = true }
                                .buttonStyle(SettingsActionButtonStyle(destructive: true))
                        }
                    }
                }
                if hasKey {
                    Divider().padding(.horizontal, 14)
                    GroqUsageMeter(assistant: assistant).padding(14)
                }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout)
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
    }

    private var keyEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Connect to Cloud").font(.system(size: 13, weight: .medium))
                Spacer()
                Link("Get an API key ↗", destination: console)
            }
            Text(explanation).foregroundStyle(.secondary)
            Text("Connecting switches this profile to Cloud and encrypts your key on this Mac. Check your plan before connecting. Billing is managed by your provider.")
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                keyInput.textFieldStyle(.plain).font(.body)
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                Button("Cancel") { stopEditing() }.buttonStyle(SettingsActionButtonStyle())
                Button(checkTitle) { connect() }.buttonStyle(SettingsActionButtonStyle(prominent: true)).disabled(!canCheck)
            }
        }.font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true).padding(14)
    }
    #else
    private var content: some View {
        Section {
            if hasKey || assistant.usesGroq {
                Picker("Model", selection: selection) {
                    ForEach(AssistantProvider.allCases) { Text($0.title).tag($0) }
                }.disabled(validation != nil)
            } else {
                LabeledContent("Model", value: assistant.providerName)
            }
            Link(destination: console) {
                Label("API keys", systemImage: "arrow.up.right.square")
            }
            if !hasKey || editing {
                Text("Use a key from an organization on the free plan. Check your billing plan before continuing.")
                    .font(.footnote).foregroundStyle(.secondary)
                keyInput
                Button(checkTitle) { connect() }.disabled(!canCheck)
                if hasKey || validation != nil { Button("Cancel") { stopEditing() } }
            } else {
                Button("Replace key") { editing = true }
                Button("Remove key…", role: .destructive) { confirmRemoval = true }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        } header: { Text("Dot · GPT-OSS 120B") } footer: { Text(explanation) }
    }
    #endif

    private func stopEditing() {
        validation?.cancel()
        validation = nil
        editing = false
        candidate = ""
        problem = nil
    }

    private func connect() {
        guard canCheck else { return }
        problem = nil
        let input = candidate
        candidate = ""
        validation = Task { @MainActor in
            do {
                try await assistant.connectGroq(input)
                editing = false
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                problem = (error as? AssistantError)?.localizedDescription ?? "Unlock your encrypted profile and try again."
            }
            validation = nil
        }
    }
}
