import SwiftUI
import AVFoundation

@main
struct SofaApp: App {
    @StateObject private var model = AppModel()

    init() {
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.library)
                .preferredColorScheme(.dark)
                .tint(.white)
        }
    }
}

enum Theme {
    static let bg = Color(red: 0.043, green: 0.043, blue: 0.05)
    static let card = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let dim = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.38)
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if model.signedIn {
                MainTabs()
                    .task {
                        Demo.start(model)
                        await model.refresh()
                    }
            } else {
                LoginView()
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .fullScreenCover(item: $model.playing) { req in
            PlayerView(request: req)
                .environmentObject(model)
                .environmentObject(model.library)
        }
        .onChange(of: phase) { p in
            if p == .active && model.signedIn && model.playing == nil { Task { await model.refresh() } }
        }
    }
}

struct MainTabs: View {
    @State private var homePath: [Item] = Demo.path

    var body: some View {
        TabView {
            NavigationStack(path: $homePath) { HomeView() }
                .tabItem { Label("Início", systemImage: "play.tv") }
            NavigationStack { SearchView() }
                .tabItem { Label("Buscar", systemImage: "magnifyingglass") }
            NavigationStack { LibraryView() }
                .tabItem { Label("Biblioteca", systemImage: "rectangle.stack") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Ajustes", systemImage: "gearshape") }
        }
    }
}
