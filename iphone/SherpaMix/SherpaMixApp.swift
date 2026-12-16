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

enum Tab: String { case pods, music, books, notes, settings }

struct RootView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var player: Player
    @AppStorage("tab") private var tab: Tab = .pods
    @State private var showPlayer = false
    private let poll = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            switch tab {
            case .pods: ListScreen { showPlayer = true }
            case .music: LibraryScreen(kind: "music") { showPlayer = true }
            case .books: LibraryScreen(kind: "book") { showPlayer = true }
            case .notes: NotesScreen { showPlayer = true }
            case .settings: SettingsView()
            }
            if tab != .settings { MiniPlayer { showPlayer = true } }
            TabBar(tab: $tab)
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.light)
        .onAppear { if !Prefs.configured { tab = .settings } }
        // Rows read the saved play spot directly, so redraw them when the player closes.
        .sheet(isPresented: $showPlayer, onDismiss: { store.objectWillChange.send() }) { PlayerView() }
        .onReceive(poll) { _ in Task { await store.sync() } }
        // A video deleted on the server (say, with its folder) leaves the player too.
        // Checked a moment later: moving a video between the lists changes them one at a time.
        .onReceive(store.$todo.combineLatest(store.$listened)) { _, _ in
            DispatchQueue.main.async {
                guard let id = player.current?.id, !(store.todo + store.listened).contains(where: { $0.id == id }) else { return }
                player.stop(ifPlaying: id)
                showPlayer = false
            }
        }
        // Same for a music or audiobook file deleted on the server.
        .onReceive(store.$library) { library in
            player.update(library)
            guard let id = player.track?.id, !library.contains(where: { $0.tracks.contains { $0.id == id } }) else { return }
            player.stop(ifPlayingTrack: id)
            showPlayer = false
        }
        .onReceive(player.$track) { store.playingTrack = $0?.id }
        #if DEBUG
        .task {
            // Screenshot helpers: `-demo player` opens the first video in the player, paused.
            // `-demo books` / `-demo music` opens that tab; `-demo bookplayer` the first book file in the player.
            let demo = UserDefaults.standard.string(forKey: "demo")
            if demo == "books" || demo == "bookplayer" { tab = .books }
            if demo == "music" { tab = .music }
            try? await Task.sleep(for: .seconds(3))
            if demo == "player", let item = store.todo.first(where: { Files.hasAudio($0.id) }) {
                player.open(item)
                showPlayer = true
            }
            if demo == "bookplayer", let book = store.library("book").first, let track = book.tracks.first(where: Files.hasTrack) {
                player.open(track, in: book)
                showPlayer = true
            }
        }
        #endif
    }
}

struct TabBar: View {
    @Binding var tab: Tab
    private let libraryKind: [Tab: String] = [.music: "music", .books: "book"]

    var body: some View {
        HStack(spacing: 0) {
            item("Pods", .pods)
            item("Music", .music)
            item("Books", .books)
            item("Notes", .notes)
            item("Settings", .settings)
        }
        .frame(height: 50)
        .background(Color.white.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func item(_ label: String, _ value: Tab) -> some View {
        Button {
            // Tapping the open tab again goes back to its top, like the back button.
            if tab == value, let kind = libraryKind[value] {
                UserDefaults.standard.set(0, forKey: "openFolder.\(kind)")
            }
            tab = value
        } label: {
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
