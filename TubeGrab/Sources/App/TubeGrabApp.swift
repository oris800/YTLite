import SwiftUI

enum AppTab: Hashable { case home, downloads, library, settings }

final class AppRouter: ObservableObject {
    @Published var tab: AppTab = .home
    /// Text (URL) handed to the Home screen from a deep link or the share sheet shortcut.
    @Published var pendingInput: String?

    func handle(_ url: URL) {
        AppLog.log("open url: \(url.absoluteString)")
        pendingInput = url.absoluteString
        tab = .home
    }
}

@main
struct TubeGrabApp: App {
    @StateObject private var router = AppRouter()
    @StateObject private var settings = AppSettings.shared
    @StateObject private var downloads = DownloadManager.shared
    @StateObject private var library = LibraryStore.shared
    @StateObject private var log = AppLog.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(router)
                .environmentObject(settings)
                .environmentObject(downloads)
                .environmentObject(library)
                .environmentObject(log)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "he_IL"))
                .onOpenURL { router.handle($0) }
                .task {
                    _ = await settings.refreshConfigIfNeeded()
                }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { library.reload() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var downloads: DownloadManager

    var body: some View {
        TabView(selection: $router.tab) {
            HomeView()
                .tabItem { Label("הורדה", systemImage: "arrow.down.circle.fill") }
                .tag(AppTab.home)
            DownloadsView()
                .tabItem { Label("בתהליך", systemImage: "arrow.down.square") }
                .badge(downloads.activeCount)
                .tag(AppTab.downloads)
            LibraryView()
                .tabItem { Label("הספרייה", systemImage: "play.rectangle.on.rectangle") }
                .tag(AppTab.library)
            SettingsView()
                .tabItem { Label("הגדרות", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }
}
