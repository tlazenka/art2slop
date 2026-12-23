import SwiftUI

@MainActor
struct CloudToolbar: ViewModifier {
    let cloud: TelevisionCloud

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                CloudButton(cloud: cloud)
            }
        }
    }
}

/// Keep the offline slash legible over the ribbon on both light and dark toolbars.
struct ScalaSyncIcon: View {
    let isEnabled: Bool

    var body: some View {
        Image("Scala")
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: 24, height: 24)
            .overlay {
                if !isEnabled {
                    ZStack {
                        Capsule().frame(width: 4, height: 30).blendMode(.destinationOut)
                        Capsule().fill(.primary).frame(width: 2, height: 28)
                    }
                    .rotationEffect(.degrees(-45))
                }
            }
            .compositingGroup()
            .accessibilityHidden(true)
    }
}

/// The icon represents the user's preference, so even a pending connection
/// can be switched off. Signing out is a separate choice in Settings.
@MainActor
struct CloudButton: View {
    let cloud: TelevisionCloud
    @State private var askingToConnect = false
    @State private var confirmingDisconnect = false

    private var actionTitle: LocalizedStringKey {
        cloud.isEnabled ? "Disconnect from server" : "Connect to server"
    }

    var body: some View {
        HStack {
            if let problem = cloud.problem {
                ServerIssueButton(cloud: cloud, problem: problem)
            }
            connectionButton
        }
    }

    private var connectionButton: some View {
        Button {
            if !cloud.hasServer {
                cloud.connect() // Shows the configuration message without opening a session.
            } else if !cloud.isEnabled {
                askingToConnect = true
            } else if cloud.isUploading {
                confirmingDisconnect = true
            } else {
                cloud.disconnect()
            }
        } label: {
            Label {
                Text(actionTitle)
            } icon: {
                ScalaSyncIcon(isEnabled: cloud.isEnabled)
            }
        }
        .labelStyle(.iconOnly)
        .help(actionTitle)
        .disabled(cloud.isSigningOut)
        .accessibilityLabel(actionTitle)
        .accessibilityValue(cloud.status)
        .accessibilityIdentifier("tv.cloud.toggle")
        .alert("Connect to the server at \(cloud.serverName)?", isPresented: $askingToConnect) {
            Button("Connect", action: cloud.connect)
            Button("Stay offline", role: .cancel) {}
        } message: {
            Text("This server will sync your username, follows, activity including searches, show details and transcripts. Follows and viewing history help recommend shows to you and others. Users with matching files can download your transcripts. Audio and video stay on this device. You can switch back to offline at any time.")
        }
        .alert("Stop uploads?", isPresented: $confirmingDisconnect) {
            Button("Work offline", role: .destructive, action: cloud.disconnect)
            Button("Keep uploading", role: .cancel) {}
        } message: {
            Text("Disconnecting from the server stops current uploads and keeps your sign-in and local data. Reconnect to sync again.")
        }
    }
}

/// Leave the Scala toggle available even when sync needs attention. Display
/// details on demand so a background retry cannot interrupt playback.
@MainActor
private struct ServerIssueButton: View {
    let cloud: TelevisionCloud
    let problem: String
    @State private var showingDetails = false

    var body: some View {
        Button("Server problem", systemImage: "exclamationmark.circle") {
            showingDetails = true
        }
        .labelStyle(.iconOnly)
        .help("Server problem")
        .accessibilityValue(problem)
        .accessibilityIdentifier("tv.cloud.problem")
        .alert("Server problem", isPresented: $showingDetails) {
            if cloud.isEnabled {
                Button("Retry sync", action: cloud.retry)
                    .disabled(cloud.isUploading || cloud.conflict != nil)
            }
            Button("Dismiss", role: .cancel) {
                if cloud.problem == problem { cloud.problem = nil }
            }
        } message: {
            Text(verbatim: problem)
        }
    }
}

/// Only the frontmost navigation stack presents a pending conflict. The
/// proposal stays with the sync coordinator until the user makes a decision.
@MainActor
struct CloudNotices: ViewModifier {
    let cloud: TelevisionCloud
    let isActive: Bool

    private var activeReview: Binding<CloudProfileReview?> {
        Binding(
            get: { isActive ? cloud.conflict : nil },
            set: { _ in } // Dismissing a presentation never resolves the conflict.
        )
    }

    func body(content: Content) -> some View {
        content.sheet(item: activeReview) { review in
            ProfileReviewSheet(review: review, problem: cloud.problem) { decision in
                cloud.resolveConflict(decision, reviewID: review.id)
            }
            .interactiveDismissDisabled()
        }
    }
}

@MainActor
private struct ProfileReviewSheet: View {
    let review: CloudProfileReview
    let problem: String?
    let decide: (CloudProfileReview.Decision) -> Void

    var body: some View {
        NavigationStack {
            Form {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                }
                profile("On this device", review.local)
                profile("Suggested merge", review.proposed)
                Section {
                    Button("Replace local profile", role: .destructive) { decide(.replaceLocal) }
                    Button("Keep both profiles") { decide(.keepBoth) }
                    Button("Work offline") { decide(.workOffline) }
                } footer: {
                    Text("Replacing the local profile applies the suggested username and follows to this device. You can also keep the profiles separate or work offline without changing either profile.")
                }
            }
            .navigationTitle("Review profile changes")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func profile(_ title: LocalizedStringKey, _ profile: CloudProfile) -> some View {
        Section(title) {
            LabeledContent("Username", value: profile.username ?? "No username")
            if profile.follows.isEmpty {
                LabeledContent("Following", value: "None")
            } else {
                DisclosureGroup("Following (\(profile.follows.count))") {
                    ForEach(profile.follows, id: \.self) { name in
                        Text(verbatim: name)
                    }
                }
            }
        }
    }
}

@MainActor
struct FollowShowButton: View {
    let appManager: AppManager
    let seriesName: String

    var body: some View {
        let name = seriesName.trimmingCharacters(in: .whitespacesAndNewlines)
        Toggle(isOn: Binding(
            get: { appManager.cloud.user.follows.contains(name) },
            set: { appManager.setFollowing($0, for: name) }
        )) {
            Label("Follow", systemImage: "star")
        }
        .toggleStyle(.button)
        .disabled(appManager.cloud.isSigningOut)
        .accessibilityLabel("Follow \(name)")
    }
}
