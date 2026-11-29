import BackgroundTasks
import SwiftUI

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// iOS wakes the app when background downloads finish; hand the callback to the downloader.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        Downloader.shared.backgroundCompletion = completionHandler
        _ = Downloader.shared.session
    }
}

@main
struct SherpaMixApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    @StateObject private var store = Store()
    @StateObject private var player = Player()

    nonisolated static let refreshTask = "io.sherpalabs.mix.refresh"

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(player)
                .onAppear {
                    player.onFinished = { [store] item in store.markListened(item) }
                }
        }
        .onChange(of: phase) {
            if phase == .active { Task { await store.sync() } }
            if phase == .background { Self.scheduleRefresh() }
        }
        .backgroundTask(.appRefresh(Self.refreshTask)) {
            await store.sync()
            Self.scheduleRefresh()
        }
    }

    /// Ask iOS to wake the app now and then, to pick up new videos while it's closed.
    nonisolated static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

enum Tab { case todo, listened, notes, settings }

struct RootView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @State private var tab: Tab = Prefs.configured ? .todo : .settings
    @State private var showPlayer = false
    private let poll = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            switch tab {
            case .todo: ListScreen(listened: false) { showPlayer = true }
            case .listened: ListScreen(listened: true) { showPlayer = true }
            case .notes: NotesScreen { showPlayer = true }
            case .settings: SettingsView()
            }
            if tab != .settings { MiniPlayer { showPlayer = true } }
            TabBar(tab: $tab)
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.light)
        .sheet(isPresented: $showPlayer) { PlayerView() }
        .onReceive(poll) { _ in Task { await store.sync() } }
        // A video deleted on the server (say, with its folder) leaves the player too.
        .onReceive(store.$todo.combineLatest(store.$listened)) { todo, listened in
            guard let id = player.current?.id, !(todo + listened).contains(where: { $0.id == id }) else { return }
            player.stop(ifPlaying: id)
            showPlayer = false
        }
        #if DEBUG
        .task {
            // Screenshot helper: `-demo player` opens the first video in the player.
            guard UserDefaults.standard.string(forKey: "demo") == "player" else { return }
            try? await Task.sleep(for: .seconds(3))
            if let item = store.todo.first(where: { Files.hasAudio($0.id) }) {
                player.play(item)
                showPlayer = true
            }
        }
        #endif
    }
}

struct TabBar: View {
    @Binding var tab: Tab

    var body: some View {
        HStack(spacing: 0) {
            item("To listen", .todo)
            item("Listened", .listened)
            item("Notes", .notes)
            item("Settings", .settings)
        }
        .frame(height: 50)
        .background(Color.white.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func item(_ label: String, _ value: Tab) -> some View {
        Button { tab = value } label: {
            VStack(spacing: 6) {
                Text(label.uppercased())
                    .font(Theme.text(9, tab == value ? .bold : .semibold))
                    .tracking(1.5)
                    .foregroundStyle(tab == value ? Theme.ink : Theme.grey)
                Rectangle().fill(Theme.ink).frame(width: 26, height: 3).opacity(tab == value ? 1 : 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
