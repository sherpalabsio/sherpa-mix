import AppIntents

/// One store for the whole app, so the Shortcuts action below works without opening the app.
@MainActor
enum Shared {
    static let store = Store()
}

/// "Sync Sherpa Mix" for the Shortcuts app: fetches new videos and starts their downloads,
/// which then finish in the background. Run it from an automation (time of day, joining Wi-Fi,
/// plugging in the charger) to get videos onto the phone without opening the app.
struct SyncIntent: AppIntent {
    static let title: LocalizedStringResource = "Sync Sherpa Mix"
    static let description = IntentDescription("Fetch new videos and start downloading them.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        await Shared.store.sync()
        return .result()
    }
}

struct SherpaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SyncIntent(), phrases: ["Sync \(.applicationName)"],
                    shortTitle: "Sync", systemImageName: "arrow.down.circle")
    }
}
