import SwiftUI
import AppKit

@MainActor struct DotPreferences: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    let cloud: DotCloudStore
    let assistant: AssistantStore
    let draft: DotDraft
    let memoryOnly: Bool
    @Environment(\.dismiss) private var dismiss
    var openTools: (() -> Void)? = nil
    private var provider: AssistantProvider { assistant.configuration.provider }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button { draft.route = .avatars } label: { DotAvatar(size: 44) }
                    .buttonStyle(.plain).help("Choose an avatar")
                Text(memoryOnly ? "Memory" : "Customize Dot").font(.title2.weight(.semibold))
                Spacer()
                DotIcon("xmark", "Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if memoryOnly {
                DotMemoryControls(dot: dot, assistant: assistant)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        option("person.crop.circle", "Name, avatar and colour", .setup)
                        HStack {
                            Label("Model", systemImage: "sparkles")
                            Spacer()
                            SettingsChoicePicker(title: "Model", selection: Binding(
                                get: { provider }, set: { assistant.selectProvider($0) }),
                                choices: AssistantProvider.allCases.map {
                                    SettingsChoice($0.title, value: $0, icon: $0 == .groq ? "cloud" : "laptopcomputer",
                                                   disabled: $0 == .groq && !assistant.groqConfigured)
                                }).disabled(dot.isRunning)
                        }
                        Divider()
                        option("brain", "Memory", .memory)
                        option("envelope", "Email", .email)
                        option("cloud", "Dot Cloud", .cloud)
                        if let openTools {
                            AtlasMenuRow(icon: "puzzlepiece.extension", title: "Dot tools", disclosure: "arrow.up.right", action: openTools)
                        }
                        browserPermissions
                    }.padding(.horizontal, 3)
                }
            }
        }.padding(22).frame(width: 490, height: 580).background(DotStyle.bubble).tint(dotTint).buttonStyle(SettingsActionButtonStyle())
            .onAppear { dot.dismissError() }
    }


    private func option(_ icon: String, _ title: String, _ route: DotRoute) -> some View {
        AtlasMenuRow(icon: icon, title: title, disclosure: "chevron.right") { draft.route = route }
    }

    private var browserPermissions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Allow network access", systemImage: "globe")
                    Text(cloud.closingBrowsers ? "Closing cloud browser sessions…" :
                            (cloud.enabled ? "The cloud browser uses a temporary workspace to visit public sites. Turning this off ends its sessions." :
                                "Connect to Dot Cloud to browse public websites."))
                        .font(.callout).foregroundStyle(DotStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("Allow network access", isOn: Binding(
                    get: { cloud.enabled && cloud.browserNetworkAllowed },
                    set: { cloud.setBrowserNetworkAllowed($0) }
                )).toggleStyle(AtlasSwitchStyle(compact: true))
                    .disabled(!cloud.enabled || cloud.closingBrowsers)
            }
        }
        .padding(13).background(DotStyle.field, in: RoundedRectangle(cornerRadius: 13))
        .sheet(isPresented: Binding(
            get: { cloud.browserNotice != nil },
            set: { if !$0 { cloud.dismissBrowserNotice() } }
        )) {
            AtlasConfirmation(title: "Cloud browser access", detail: cloud.browserNotice ?? "",
                              actionTitle: "OK", cancelable: false) { cloud.dismissBrowserNotice() }
        }
    }
}

@MainActor struct DotDeviceDetails: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    let store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("This Mac", systemImage: "laptopcomputer").font(.title2.weight(.semibold))
                Spacer()
                DotIcon("xmark", "Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Dot can run tasks in this unlocked profile. Dot Cloud receives typing, clicks and scrolling inside the cloud browser. The session expires after 10 minutes of inactivity.")
            Text("Pausing stops Mac tasks and chat. Manage cloud tasks separately in Dot Cloud.")
                .foregroundStyle(DotStyle.muted)
            Divider()
            HStack {
                Button("End browser session") {
                    store.dotBrowser.reset(); store.dotDraft.clearTools()
                }.disabled(store.dotBrowser.items.isEmpty)
                Spacer()
                Button(dot.paused ? "Resume on Mac" : "Pause on Mac") { dot.setPaused(!dot.paused); dismiss() }
            }
        }.padding(22).frame(width: 430).background(DotStyle.bubble).tint(dotTint).buttonStyle(SettingsActionButtonStyle())
    }
}

/// The Pi operator provisions the mailbox. Only its public address belongs on this Mac.
@MainActor struct DotMailboxEditor: View {
    let dot: DotStore
    var inSettings = false
    @State private var address = ""
    @State private var editing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if inSettings && !editing {
                SettingsRow("Email", detail: dot.mailbox) { mailboxActions }
            } else if let saved = dot.mailbox, !editing {
                HStack {
                    Text(verbatim: saved).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    mailboxActions
                }
            } else {
                Text("Use an existing mailbox configured in Dot Cloud.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Dot’s email address", text: $address).textFieldStyle(.plain)
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        .disableAutocorrection(true)
                    Button("Save address") { if dot.setMailbox(address) { editing = false } }
                        .buttonStyle(SettingsActionButtonStyle(prominent: true))
                        .disabled(DotStore.emailAddress(address) == nil)
                    if editing { Button("Cancel") { editing = false }.buttonStyle(SettingsActionButtonStyle()) }
                }
            }
        }.padding(inSettings && editing ? 14 : 0)
    }

    private var mailboxActions: some View {
        HStack(spacing: 8) {
            Button(dot.mailbox == nil ? "Set up" : "Change") {
                address = dot.mailbox ?? ""
                editing = true
            }.buttonStyle(SettingsActionButtonStyle())
            if dot.mailbox != nil {
                Button("Forget") { if dot.setMailbox(nil) { address = "" } }
                    .buttonStyle(SettingsActionButtonStyle(destructive: true))
            }
        }
    }
}

/// Sharing is a user-operated draft handoff. Neither the model nor a schedule
/// gets a send capability, the clipboard or an account address book.
@MainActor struct DotShareSheet: View {
    @Environment(\.dotTint) private var dotTint
    let dot: DotStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Email \(dot.name)").font(.title2.weight(.semibold))
                Spacer()
                DotIcon("xmark", "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            DotMailboxEditor(dot: dot)
            Text("Send plain text from the address registered with Dot Cloud. Review the recipient in Mail before sending. AI replies share the message with the cloud model.").foregroundStyle(DotStyle.muted)
            TextEditor(text: $text).font(.system(size: 14)).scrollContentBackground(.hidden).padding(9)
                .background(DotStyle.field, in: RoundedRectangle(cornerRadius: 12))
            if text.utf8.count > 3600 { Text("Shorten your message to 3,600 bytes.").foregroundStyle(.orange) }
            if let error { Text(error).foregroundStyle(dotTint) }
            HStack {
                Spacer()
                Button("Open email draft") { handoff() }
                    .buttonStyle(SettingsActionButtonStyle(prominent: true))
                    .disabled(dot.mailbox == nil || text.utf8.count > 3600 || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(21).frame(width: 470, height: 420).background(DotStyle.bubble).tint(dotTint).buttonStyle(SettingsActionButtonStyle())
    }
    private func handoff() {
        guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: [text]) else {
            error = "Set up a mail app to create drafts."; return
        }
        guard let mailbox = dot.mailbox else { return }
        service.recipients = [mailbox]
        service.subject = "[Dot]"
        service.perform(withItems: [text])
        dismiss()
    }
}
