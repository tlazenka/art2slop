import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct RootView: View {
    @ObservedObject var appManager: AppManager
    private let flicManager: FlicManager
    @ObservedObject private var imports: TelevisionImportCoordinator

    @State private var isPresentingSettings = false
    @State private var isSelectingVideos = false
    @State private var isShowingImportReport = false
    @State private var transcribingFile: String?

    private let onSignOut: () -> Void

    init(appManager: AppManager, flicManager: FlicManager, onSignOut: @escaping () -> Void) {
        self.appManager = appManager
        self.flicManager = flicManager
        self.imports = appManager.imports
        self.onSignOut = onSignOut
    }

    var body: some View {
        TelevisionNavigationView(
            cloud: appManager.cloud,
            showCloudNotices: !isPresentingSettings && !isSelectingVideos && !isShowingImportReport
                && !appManager.isPlaybackPresented && appManager.featurePrompt == nil
        ) {
            HomeView(appManager: appManager)
                .navigationTitle("art2slop")
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            isPresentingSettings = true
                        } label: {
                            Label("Settings", systemImage: "slider.horizontal.3")
                        }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        importMenu.disabled(imports.isImporting)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if imports.progress != nil || transcribingFile != nil {
                        LibraryActivityBar(progress: imports.progress, transcribingFile: transcribingFile)
                    }
                }
        }
        // Files copies each selection into the library: it stays playable
        // offline and in the background, whatever happens to the original.
        .fileImporter(isPresented: $isSelectingVideos, allowedContentTypes: [.movie, .audio], allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls): imports.importFiles(urls)
            case let .failure(error): imports.reportSelectionError(error)
            }
        }
        .sheet(isPresented: $isShowingImportReport) {
            ImportResultsView(imports: imports)
        }
        .task {
            await appManager.refreshLibrary()
        }
        .task {
            guard let queue = await TelevisionContentService.shared.queue() else { return }
            for await path in await queue.activeTranscription() {
                guard !Task.isCancelled else { return }
                transcribingFile = path
            }
            if !Task.isCancelled { transcribingFile = nil }
        }
        .sheet(isPresented: $isPresentingSettings) {
            SettingsView(appManager: appManager, flicManager: flicManager, onSignOut: onSignOut)
        }
        // The presenter belongs to the stable root, outside library destinations.
        // A refresh or autoplay transition cannot remove the playback session.
        .sheet(isPresented: playbackPresentation) {
            HomeView.VideoPlayerView(appManager: appManager)
        }
        .modifier(FeaturePromptPresenter(
            appManager: appManager, inPlayer: false,
            isBlocked: isPresentingSettings || isSelectingVideos || isShowingImportReport,
            onSaveUsername: appManager.cloud.saveUsername
        ))
    }

    private var importMenu: some View {
        Menu("Import") {
            if let report = imports.report {
                Section(report.summary) {
                    Button("Import Results", systemImage: "list.bullet") { isShowingImportReport = true }
                }
            }
            Button("Import Videos & Audio", systemImage: "square.and.arrow.down") {
                isSelectingVideos = true
            }
            Button("Process Shared Files", systemImage: "tray.and.arrow.down") {
                imports.processSharedFiles()
            }
            Button("Refresh Library", systemImage: "arrow.clockwise") {
                appManager.refreshTelevisionEpisodes()
            }
        }
        .accessibilityValue(imports.report?.summary ?? "")
        .help(imports.report?.summary ?? "Import")
    }

    private var playbackPresentation: Binding<Bool> {
        Binding(
            get: { appManager.isPlaybackPresented },
            set: { isPresented in
                if !isPresented { appManager.stopPlayback() }
            }
        )
    }
}

@MainActor
private struct LibraryActivityBar: View {
    let progress: TelevisionImportProgress?
    let transcribingFile: String?

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            VStack(spacing: 2) {
                if let progress {
                    if progress.total > 1 {
                        Text("Importing \(progress.current) of \(progress.total)…")
                    } else {
                        Text("Importing…")
                    }
                }
                if let transcribingFile {
                    Text("Transcribing \(transcribingFile)…")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .privacySensitive()
                }
            }
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tv.library.activity")
    }
}

@MainActor
private struct ImportResultsView: View {
    @ObservedObject var imports: TelevisionImportCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let report = imports.report, report.hasResults {
                    List {
                        results("Failed", report.failures)
                        results("Skipped · existing files kept", report.skipped)
                        results("Added", report.imported)
                    }
                    .textSelection(.enabled)
                } else {
                    ContentUnavailableView("No pending shared files", systemImage: "tray")
                }
            }
            .navigationTitle("Import Results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear Results", role: .destructive) {
                        imports.dismissReport()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func results(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            Section("\(title) (\(items.count))") {
                // Two different sources can have the same filename.
                ForEach(items.indices, id: \.self) { index in
                    Text(verbatim: items[index])
                }
            }
        }
    }
}

/// The app's one navigation container, so every screen pushes the same way.
@MainActor
struct TelevisionNavigationView<Content: View>: View {
    let cloud: TelevisionCloud
    let showCloudNotices: Bool
    private let content: Content

    init(cloud: TelevisionCloud, showCloudNotices: Bool, @ViewBuilder content: () -> Content) {
        self.cloud = cloud
        self.showCloudNotices = showCloudNotices
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content.modifier(CloudToolbar(cloud: cloud))
        }
        .modifier(CloudNotices(cloud: cloud, isActive: showCloudNotices))
    }
}
