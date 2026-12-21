import SwiftUI
import Art2SlopWrapped

@MainActor
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var appManager: AppManager
    @ObservedObject var flicManager: FlicManager
    let onSignOut: () -> Void
    @State private var isSettingUpButton = false
    @State private var isAddingUsername = false
    @State private var preparingSignOut = false
    @State private var confirmation: SignOutConfirmation?

    var body: some View {
        TelevisionNavigationView(
            cloud: appManager.cloud,
            showCloudNotices: !isSettingUpButton && !isAddingUsername && !preparingSignOut && confirmation == nil
        ) {
            Form {
                account
                HStack {
                    Text("Volume blaster")
                    PlaybackVolumeSlider(settings: appManager.volumeSettings)
                }
                Section {
                    if let status = appManager.transcriptStatus, status.total > 0 {
                        LabeledContent("Transcribed", value: "\(status.transcribed) of \(status.total)")
                        if status.waiting > 0 {
                            LabeledContent("Waiting", value: "\(status.waiting)")
                        }
                        if status.skipped > 0 {
                            LabeledContent("No speech", value: "\(status.skipped)")
                        }
                        if status.failed > 0 {
                            LabeledContent("To try again", value: "\(status.failed)")
                        }
                    } else {
                        Text("No transcripts yet")
                    }
                } header: {
                    Text("Transcripts")
                } footer: {
                    Text("Offline, transcription runs on this device. With server sync on, the app checks for a matching transcript first and shares new transcripts with other users who have the same file. Video and audio stay on your device.")
                }
                Section {
                    Text(flicManager.flicButtonState.description)
                    if flicManager.flicButtonState.isScanning {
                        if flicManager.isSimulated {
                            Button("Discover mock button", action: flicManager.completeMockScan)
                        }
                        Button("Cancel scan", action: flicManager.cancelScan)
                    } else {
                        if flicManager.isSimulated && !flicManager.flicButtonState.isReady {
                            Button("Set up Bluetooth button") { isSettingUpButton = true }
                        }
                        Button(flicManager.isSimulated ? "Start mock scan" : "Scan for Flic", action: flicManager.startScan)
                    }
                    if flicManager.isSimulated && flicManager.flicButtonState.isReady {
                        Button("Simulate single click", action: flicManager.simulateClick)
                        Button("Disconnect mock button", action: flicManager.disconnectMockButton)
                    }
                } header: {
                    Text(flicManager.isSimulated ? "Flic (Mock)" : "Flic Status")
                } footer: {
                    if flicManager.isSimulated {
                        Text("No Bluetooth hardware is used. A simulated single click requests replay, just like the original Flic button.")
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $isSettingUpButton) {
            if let simulation = flicManager.simulation {
                ButtonSetupSheet(simulation: simulation)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $isAddingUsername) {
            AccountSetupSheet(onSaveUsername: appManager.cloud.saveUsername)
        }
        .task(id: preparingSignOut) {
            guard preparingSignOut else { return }
            let prompt = await appManager.requestSignOutPrompt()
            guard !Task.isCancelled else { return }
            confirmation = SignOutConfirmation(prompt: prompt)
            preparingSignOut = false
        }
        .sheet(item: $confirmation) { request in
            SignOutSheet(prompt: request.prompt, cloud: appManager.cloud, onConfirm: onSignOut)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .onAppear {
                    if let prompt = request.prompt { appManager.signOutPromptAppeared(prompt) }
                }
        }
        .onDisappear {
            if !isSettingUpButton { flicManager.cancelScan() }
        }
    }

    private var account: some View {
        let cloud = appManager.cloud
        return Section {
            LabeledContent("Server", value: cloud.status)
            if let username = cloud.user.username {
                LabeledContent("Username", value: username)
            } else {
                Button("Choose a username") { isAddingUsername = true }
            }
            if !cloud.user.follows.isEmpty {
                DisclosureGroup("Following (\(cloud.user.follows.count))") {
                    ForEach(cloud.user.follows, id: \.self) { name in
                        HStack {
                            Text(name)
                            Spacer()
                            FollowShowButton(appManager: appManager, seriesName: name)
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
            if cloud.isEnabled {
                Button(cloud.problem == nil ? "Sync now" : "Retry sync", action: cloud.retry)
                    .disabled(cloud.isUploading || cloud.conflict != nil)
            }
            Button("Sign out", role: .destructive) { preparingSignOut = true }
                .disabled(preparingSignOut || cloud.isSigningOut)
        } header: {
            Text("Account")
        } footer: {
            Text("Use the server button in the toolbar to switch sync on or off. Working offline keeps your sign-in for later.")
        }
    }

    /// A missing analytics store must never prevent a local sign-out.
    private struct SignOutConfirmation: Identifiable {
        let id = UUID()
        let prompt: TelevisionFeaturePrompt?
    }
}

@MainActor
private struct SignOutSheet: View {
    @Environment(\.dismiss) private var dismiss
    let prompt: TelevisionFeaturePrompt?
    let cloud: TelevisionCloud
    let onConfirm: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(prompt?.title ?? "Sign out on this device?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(prompt?.message ?? "This permanently clears your local profile, follows, playback history and searches.")
                Text("You’ll start offline with a new profile and default settings. Your videos and audio will stay in the library. Synced data stays on the server.")
                Text("The app will rebuild the library index and transcripts from your files.")
                    .font(.footnote).foregroundStyle(.secondary)
                if cloud.isUploading {
                    Label {
                        Text("Uploads to the server will stop.")
                    } icon: {
                        ScalaSyncIcon(isEnabled: false)
                    }
                }
                if cloud.hasCredential && !cloud.isEnabled {
                    Text("Offline sign-out removes this device’s token locally. It cannot revoke the token on the server.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let prompt { FeaturePromptReason(prompt: prompt) }
            }
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button(role: .destructive, action: onConfirm) {
                    Text("Sign out and clear local data").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("Cancel", role: .cancel) { dismiss() }
            }
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
        }
    }
}
