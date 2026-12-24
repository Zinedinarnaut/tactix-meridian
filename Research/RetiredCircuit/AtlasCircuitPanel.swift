import SwiftUI

/// A window owns its local test. Opening the popover never starts a worker or
/// sends the selected site's address to the controller.
@MainActor struct AtlasCircuitButton: View {
    let tabID: UUID
    let siteHost: String?
    @StateObject private var model = AtlasCircuitModel()
    @State private var isOpen = false

    var body: some View {
        ChromeButton(icon: "point.3.connected.trianglepath.dotted", label: "Atlas Circuit", active: isOpen) {
            isOpen.toggle()
        }
        .accessibilityValue(model.snapshot == nil ? "Local test off" : "Local test started")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            AtlasCircuitPanel(model: model, siteHost: siteHost)
                .task {
                    while !Task.isCancelled {
                        model.refresh()
                        do { try await Task.sleep(for: .seconds(3)) }
                        catch { return }
                    }
                }
        }
        .onChange(of: tabID) { isOpen = false }
        .onChange(of: siteHost) { isOpen = false }
    }
}

@MainActor struct AtlasCircuitPanel: View {
    @ObservedObject var model: AtlasCircuitModel
    let siteHost: String?

    private var canProbe: Bool {
        guard let running = model.snapshot?.running else { return false }
        // A stopped middle relay is an intentional test of a broken route.
        return running["gateway"] == true && running["entry"] == true && running["exit"] == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                node("This Mac", worker: "gateway", icon: "desktopcomputer")
                node("Entry relay", worker: "entry")
                node("Middle relay", worker: "middle")
                node("Exit relay", worker: "exit")
                node("Test page", icon: "doc.text")
            }
            .padding(.horizontal, 17).padding(.vertical, 10)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                feedback
                Text("Only the test page uses these three relays on this Mac. The test does not anonymize your browsing.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions
            }.padding(16)
        }
        .frame(width: 344)
        .background(AtlasTheme.canvas)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Text("Atlas Circuit").font(.system(size: 15, weight: .semibold))
                Text(model.snapshot.map { "Local test \($0.generation)" } ?? "Local test")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.primary.opacity(0.055), in: Capsule())
                Spacer(minLength: 0)
                if model.isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel("Updating local test")
                }
                if model.snapshot != nil {
                    Button("End test", action: model.stop)
                        .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12))
                        .help("Stop the gateway and all local relays")
                }
            }
            if let siteHost, !siteHost.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "globe").accessibilityHidden(true)
                    Text(verbatim: siteHost).lineLimit(1).truncationMode(.middle).help(siteHost)
                    Spacer(minLength: 0)
                    Text("Outside Atlas Circuit").fixedSize()
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private func node(_ label: String, worker: String? = nil, icon: String? = nil) -> some View {
        let running = worker.flatMap { model.snapshot?.running[$0] }
        let status = worker == nil ? "Local only" : running.map { $0 ? "Running" : "Stopped" } ?? "Off"
        let tint: Color = running == false ? .orange : running == true ? .teal : .secondary
        return HStack(spacing: 11) {
            VStack(spacing: 0) {
                connector(visible: worker != "gateway")
                Group {
                    if let icon {
                        Image(systemName: icon).font(.system(size: 14))
                    } else {
                        Image(systemName: running == false ? "minus.circle.fill" : running == true ? "circle.inset.filled" : "circle")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
                    }
                }.frame(width: 20, height: 21)
                connector(visible: worker != nil)
            }.accessibilityHidden(true)
            Text(label).font(.system(size: 13))
            Spacer(minLength: 4)
            if worker == "middle", running == true, canProbe {
                Button("Stop middle", action: model.pause)
                    .controlSize(.small).disabled(model.isBusy)
                    .help("Stop the middle relay, then send a test to check that the request is blocked")
                    .accessibilityLabel("Stop middle relay")
            }
            Text(status).font(.system(size: 11.5)).foregroundStyle(.secondary)
        }.frame(height: 34)
    }

    private func connector(visible: Bool) -> some View {
        Rectangle().fill(Color.secondary.opacity(visible ? 0.4 : 0)).frame(width: 1.5)
    }

    @ViewBuilder private var feedback: some View {
        if model.snapshot != nil && !canProbe {
            Label("Circuit interrupted. Start a new circuit.", systemImage: "exclamationmark.triangle")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        } else if let error = model.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        } else if let result = model.snapshot?.result {
            let passed = result.status == "passed"
            let blocked = result.status == "blocked"
            HStack(spacing: 7) {
                Image(systemName: passed ? "checkmark.circle.fill" : blocked ? "hand.raised.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(passed ? Color.teal : Color.orange).accessibilityHidden(true)
                Text(passed ? "Delivered" : blocked ? "Blocked as expected" : "Test failed").fontWeight(.medium)
                Spacer(minLength: 0)
                Text("\(result.elapsedMs.formatted(.number.precision(.fractionLength(0...1)))) ms")
                Text("·")
                Text(result.originHits == 1 ? "1 page hit" : "\(result.originHits) page hits")
            }
            .font(.system(size: 11.5)).monospacedDigit()
            .accessibilityElement(children: .combine)
        } else if model.snapshot?.running["middle"] == false {
            Text("Send a test to check that the request is blocked.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if model.snapshot != nil {
                Button(action: model.rebuild) {
                    Label("New circuit", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
                }
                .buttonStyle(SettingsActionButtonStyle())
                .help("Replace the local relays and generate new keys")
                Button(action: model.probe) {
                    Label("Send test", systemImage: "paperplane").frame(maxWidth: .infinity)
                }
                .buttonStyle(SettingsActionButtonStyle(prominent: true))
                .disabled(!canProbe)
            } else {
                Button(action: model.start) {
                    Text("Start test circuit").frame(maxWidth: .infinity)
                }
                .buttonStyle(SettingsActionButtonStyle(prominent: true))
            }
        }.disabled(model.isBusy)
    }
}
