import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct RootView: View {
    @ObservedObject var appManager: AppManager
    @ObservedObject var flicManager: FlicManager
    @ObservedObject private var imports: TelevisionImportCoordinator

    @State private var isPresentingSettings = false
    @State private var isSelectingVideos = false
    @State private var isShowingImportReport = false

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
                        Menu {
                            Button {
                                isSelectingVideos = true
                            } label: {
                                Label("Import Videos & Audio", systemImage: "square.and.arrow.down")
                            }
                            .disabled(imports.isImporting)
                            Button {
                                imports.processSharedFiles()
                            } label: {
                                Label("Process Shared Files", systemImage: "tray.and.arrow.down")
                            }
                            .disabled(imports.isImporting)
                            Button { appManager.refreshTelevisionEpisodes() } label: {
                                Label("Refresh Library", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Label("Import", systemImage: "square.and.arrow.down")
                        }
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
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if imports.isImporting {
                    ProgressView("Importing…")
                } else if let report = imports.report {
                    HStack {
                        Button("Import Results") { isShowingImportReport = true }
                        Spacer()
                        Text("\(report.imported.count) added · \(report.skipped.count) skipped · \(report.failures.count) failed")
                            .font(.footnote)
                        Button(action: imports.dismissReport) {
                            Label("Dismiss", systemImage: "xmark")
                        }
                        .labelStyle(.iconOnly)
                    }
                }
                if let error = appManager.libraryError {
                    Text(error).font(.footnote)
                    Button("Retry Library Refresh") { appManager.refreshTelevisionEpisodes() }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, imports.isImporting || imports.report != nil || appManager.libraryError != nil ? 8 : 0)
            .background(.regularMaterial)
        }
        .alert("File Import", isPresented: $isShowingImportReport) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(imports.report?.message ?? "No pending shared files.")
        }
        .task {
            await appManager.refreshLibrary()
        }
        .sheet(isPresented: $isPresentingSettings) {
            SettingsView(appManager: appManager, flicManager: flicManager, onSignOut: onSignOut)
        }
        // The presenter belongs to the stable root, outside library destinations.
        // A refresh or autoplay transition cannot remove the playback session.
        .sheet(isPresented: playbackPresentation) {
            HomeView.VideoPlayerView(appManager: appManager, flicManager: flicManager)
        }
        .modifier(FeaturePromptPresenter(
            appManager: appManager, simulation: flicManager.simulation, inPlayer: false,
            isBlocked: isPresentingSettings || isSelectingVideos || isShowingImportReport,
            onSaveUsername: appManager.cloud.saveUsername
        ))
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
