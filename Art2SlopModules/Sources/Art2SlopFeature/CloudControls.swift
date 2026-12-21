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

/// Only the frontmost navigation stack presents a pending conflict. The
/// proposal stays with the sync coordinator until the user makes a decision.
@MainActor
struct CloudNotices: ViewModifier {
    let cloud: TelevisionCloud
    let isActive: Bool
    @State private var reviewedProposal: CloudProfile?

    func body(content: Content) -> some View {
        content
            .alert("Profiles differ", isPresented: showingConflict(review: false), presenting: cloud.conflict) { proposal in
                Button("Review merge") { reviewedProposal = proposal }
                Button("Keep both") { resolve(proposal, merge: false) }
                Button("Work offline", role: .cancel, action: workOffline)
            } message: { _ in
                Text("Your local and server profiles differ. Review the server’s suggested merge, or keep both profiles separately.")
            }
            .alert("Replace this device’s profile?", isPresented: showingConflict(review: true), presenting: cloud.conflict) { proposal in
                Button("Replace local profile", role: .destructive) { resolve(proposal, merge: true) }
                Button("Keep both") { resolve(proposal, merge: false) }
                Button("Work offline", role: .cancel, action: workOffline)
            } message: { proposal in
                Text("On this device\n\(summary(cloud.user))\n\nSuggested merge\n\(summary(proposal))\n\nReplacing your local profile applies the suggested username and follows. Keep both to preserve separate copies.")
            }
            .safeAreaInset(edge: .bottom) {
                if isActive, let problem = cloud.problem {
                    HStack {
                        Text(problem)
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if cloud.isEnabled {
                            Button("Retry", action: cloud.retry)
                        }
                        Button { cloud.problem = nil } label: {
                            Label("Dismiss server message", systemImage: "xmark.circle.fill")
                        }
                        .labelStyle(.iconOnly)
                    }
                    .padding()
                    .background(.regularMaterial)
                }
            }
    }

    private func showingConflict(review: Bool) -> Binding<Bool> {
        Binding(
            get: { isActive && cloud.conflict != nil && (reviewedProposal == cloud.conflict) == review },
            set: { _ in } // Only an explicit choice resolves a conflict.
        )
    }

    private func resolve(_ proposal: CloudProfile, merge: Bool) {
        defer { reviewedProposal = nil }
        guard cloud.conflict == proposal else { return }
        cloud.resolveConflict(merge: merge)
    }

    private func workOffline() {
        reviewedProposal = nil
        cloud.disconnect()
    }

    private func summary(_ profile: CloudProfile) -> String {
        let names = profile.follows.prefix(3).joined(separator: ", ")
        let remaining = profile.follows.count - 3
        let follows = profile.follows.isEmpty ? "No follows" : names + (remaining > 0 ? " and \(remaining) more" : "")
        return "\(profile.username ?? "No username")\n\(follows)"
    }
}

@MainActor
struct FollowShowButton: View {
    let appManager: AppManager
    let seriesName: String

    var body: some View {
        let following = appManager.cloud.user.follows.contains(seriesName.trimmingCharacters(in: .whitespacesAndNewlines))
        Button {
            appManager.toggleFollow(seriesName)
        } label: {
            Label(following ? "Unfollow" : "Follow", systemImage: following ? "minus.circle" : "plus.circle")
        }
        .accessibilityLabel(following ? "Unfollow \(seriesName)" : "Follow \(seriesName)")
    }
}
