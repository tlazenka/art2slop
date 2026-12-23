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
                LabeledContent("Volume blaster") {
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
                    if flicManager.flicButtonState.isScanning {
                        ProgressView(flicManager.flicButtonState.description)
                        if flicManager.isSimulated {
                            Button("Discover mock Puck", action: flicManager.completeMockScan)
                        }
                        Button("Cancel Puck scan", action: flicManager.cancelScan)
                    } else {
                        Text(flicManager.flicButtonState.description)
                        if flicManager.isSimulated && !flicManager.flicButtonState.isReady {
                            Button("Set up Puck") { isSettingUpButton = true }
                        }
                        Button(flicManager.isSimulated ? "Start mock Puck scan" : "Scan for Puck", action: flicManager.startScan)
                    }
                    if flicManager.isSimulated && flicManager.flicButtonState.isReady {
                        Button("Simulate a Puck click", action: flicManager.simulateClick)
                        Button("Disconnect mock Puck", action: flicManager.disconnectMockButton)
                    }
                } header: {
                    Text(flicManager.isSimulated ? "Puck (Mock)" : "Puck Status")
                } footer: {
                    if flicManager.isSimulated {
                        Text("This Puck is simulated. No hardware is needed.")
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
            if let problem = cloud.problem {
                Text(verbatim: problem).foregroundStyle(.secondary)
                Button("Dismiss server message") { cloud.problem = nil }
            }
            if let username = cloud.user.username {
                LabeledContent("Username", value: username)
            } else {
                Button("Choose a username") { isAddingUsername = true }
            }
            if !cloud.user.follows.isEmpty {
                DisclosureGroup("Following (\(cloud.user.follows.count))") {
                    ForEach(cloud.user.follows, id: \.self) { name in
                        LabeledContent(name) {
                            FollowShowButton(appManager: appManager, seriesName: name)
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
        NavigationStack {
            Form {
                Section {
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
                }
                if let prompt { FeaturePromptReason(prompt: prompt) }
                Section {
                    Button("Sign out and clear local data", role: .destructive, action: onConfirm)
                }
            }
            .navigationTitle(prompt?.title ?? "Sign out on this device?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }
}
