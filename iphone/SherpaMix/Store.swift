import Foundation
import UIKit

/// The lists, kept in step with the server, plus the audio on this phone.
/// Works offline: the last lists are saved to disk, and changes made offline are sent later.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var todo: [Item] = []
    @Published private(set) var listened: [Item] = []
    @Published private(set) var folders: [String] = []
    @Published private(set) var notes: [Note] = []
    @Published private(set) var phoneProgress: [Int: Int] = [:]
    @Published var error: String?

    private struct Cache: Codable { var todo: [Item], listened: [Item], folders: [String], notes: [Note]? }
    private struct Pending: Codable { var path: String, body: [String: String]?, method: String? }

    private var pending: [Pending] {
        get { (try? JSONDecoder().decode([Pending].self, from: UserDefaults.standard.data(forKey: "pending") ?? Data())) ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "pending") }
    }

    private var syncing = false
    private var syncAgain = false
    private var reporting = false

    init() {
        Files.makeDirs()
        if let data = try? Data(contentsOf: Files.cache), let cache = try? JSONDecoder().decode(Cache.self, from: data) {
            todo = cache.todo
            listened = cache.listened
            folders = cache.folders
            notes = cache.notes ?? []
        }
        Downloader.shared.onProgress = { [weak self] id, percent in self?.phoneProgress[id] = percent }
        Downloader.shared.onDone = { [weak self] id, saved in self?.downloadDone(id, saved: saved) }
    }

    // MARK: what the screens read

    /// To listen: pinned first, then oldest published first.
    func todo(in folder: String) -> [Item] {
        pinnedFirst(todo.filter { $0.folder == folder }.sorted {
            ($0.publishedOn ?? "9999", $0.id) < ($1.publishedOn ?? "9999", $1.id)
        })
    }

    /// Listened: pinned first, then most recently listened first.
    func listened(in folder: String) -> [Item] {
        pinnedFirst(listened.filter { $0.folder == folder }.sorted { ($0.listenedAt ?? "") > ($1.listenedAt ?? "") })
    }

    private func pinnedFirst(_ items: [Item]) -> [Item] {
        items.filter(\.pinned) + items.filter { !$0.pinned }
    }

    func state(_ item: Item) -> RowState {
        if Files.hasAudio(item.id) { return .onPhone }
        if let percent = phoneProgress[item.id] { return .phoneDownloading(percent) }
        switch item.status {
        case "downloading": return .serverDownloading(item.progress)
        case "failed": return .failed
        case "ready": return .onServer
        default: return .waiting
        }
    }

    var stored: (count: Int, bytes: Int64) {
        let files = (try? FileManager.default.contentsOfDirectory(at: Files.audioDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let bytes = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return (files.count, bytes)
    }

    // MARK: sync

    func sync() async {
        guard Prefs.configured else { return }
        guard !syncing else { syncAgain = true; return }
        syncing = true
        defer { syncing = false }
        repeat {
            syncAgain = false
            await syncOnce()
        } while syncAgain
    }

    private func syncOnce() async {
        await sendPending()
        let unsent = pending.count
        do {
            async let f: [Folder] = API.get("/folders")
            async let t: [Item] = API.get("/items?list=todo")
            async let l: [Item] = API.get("/items?list=listened")
            async let n: [Note] = API.get("/notes")
            let (newFolders, newTodo, newListened, newNotes) = try await (f, t, l, n)
            // A change made while this was loading isn't on the server yet; the next round picks it up.
            guard pending.count == unsent else { return }
            folders = newFolders.map(\.name)
            todo = newTodo
            listened = newListened
            notes = newNotes
            error = nil
            save()
        } catch {
            self.error = (error as? APIError)?.message ?? "Can't reach the server."
        }
        await startDownloads()
        await fetchThumbs()
        removeOldAudio()
        await reportOnPhone()
    }

    private func save() {
        try? JSONEncoder().encode(Cache(todo: todo, listened: listened, folders: folders, notes: notes)).write(to: Files.cache)
    }

    private func startDownloads() async {
        let running = await Downloader.shared.activeIDs()
        for item in todo where item.status == "ready" && !Files.hasAudio(item.id) && !running.contains(item.id) {
            guard var req = try? API.request("/items/\(item.id)/audio") else { continue }
            req.allowsCellularAccess = Prefs.mobileData
            Downloader.shared.start(item.id, request: req)
        }
    }

    private func downloadDone(_ id: Int, saved: Bool) {
        phoneProgress[id] = nil
        guard saved else { return }
        objectWillChange.send()
        Task { await reportOnPhone() }
    }

    /// Tells the server which files made it, so the Chrome panel shows 📱.
    private func reportOnPhone() async {
        guard !reporting else { return }
        reporting = true
        defer { reporting = false }
        for item in todo where item.onPhoneAt == nil && Files.hasAudio(item.id) {
            guard let data = try? await API.send("/items/\(item.id)/on_phone", method: "POST"),
                  let fresh = try? API.decoder.decode(Item.self, from: data) else { continue }
            replace(fresh)
        }
        save()
    }

    private func fetchThumbs() async {
        for item in todo + listened where !FileManager.default.fileExists(atPath: Files.thumb(item.youtubeId).path) {
            if let (data, _) = try? await URLSession.shared.data(from: item.thumbURL) {
                try? data.write(to: Files.thumb(item.youtubeId))
            }
        }
        objectWillChange.send()
    }

    /// Frees space: audio of listened videos goes after the chosen number of days,
    /// and audio of videos the server no longer has goes right away.
    private func removeOldAudio() {
        let days = Prefs.removeAfterDays
        let known = Set((todo + listened).map(\.id))
        let files = (try? FileManager.default.contentsOfDirectory(at: Files.audioDir, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            guard let id = Int(file.deletingPathExtension().lastPathComponent) else { continue }
            if !known.contains(id) { try? FileManager.default.removeItem(at: file); continue }
            guard days >= 0, let item = listened.first(where: { $0.id == id }) else { continue }
            let when = Fmt.serverTime(item.listenedAt) ?? Date()
            if Date().timeIntervalSince(when) >= Double(days) * 86400 {
                try? FileManager.default.removeItem(at: file)
            }
        }
        removeOldThumbs()
    }

    /// Thumbnails go when their video is gone from both lists.
    private func removeOldThumbs() {
        let known = Set((todo + listened).map(\.youtubeId))
        let files = (try? FileManager.default.contentsOfDirectory(at: Files.thumbDir, includingPropertiesForKeys: nil)) ?? []
        for file in files where !known.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: changes, applied here first and sent to the server when it's reachable

    func markListened(_ item: Item) {
        guard let index = todo.firstIndex(where: { $0.id == item.id }) else { return }
        var moved = todo.remove(at: index)
        moved.list = "listened"
        moved.listenedAt = Fmt.nowServer()
        listened.insert(moved, at: 0)
        Positions.clear(item.id)
        queue("/items/\(item.id)/listened")
        if Prefs.removeAfterDays == 0 { try? FileManager.default.removeItem(at: Files.audio(item.id)) }
    }

    func delete(_ item: Item) {
        todo.removeAll { $0.id == item.id }
        listened.removeAll { $0.id == item.id }
        notes.removeAll { $0.itemId == item.id }
        Positions.clear(item.id)
        try? FileManager.default.removeItem(at: Files.audio(item.id))
        queue("/items/\(item.id)", method: "DELETE")
    }

    func setPinned(_ item: Item, _ pinned: Bool) {
        var changed = item
        changed.pinnedAt = pinned ? Fmt.nowServer() : nil
        replace(changed)
        queue("/items/\(item.id)/\(pinned ? "pin" : "unpin")")
    }

    func move(_ item: Item, to folder: String) {
        var changed = item
        changed.folder = folder
        replace(changed)
        queue("/items/\(item.id)/move", body: ["folder": folder])
    }

    func notes(for itemId: Int) -> [Note] {
        notes.filter { $0.itemId == itemId }.sorted { $0.atSeconds < $1.atSeconds }
    }

    func addNote(_ item: Item, at seconds: Int, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let note = Note(id: UUID().uuidString, itemId: item.id, atSeconds: max(0, seconds), text: text)
        notes.append(note)
        queue("/notes", body: ["id": note.id, "item_id": "\(item.id)", "at_seconds": "\(note.atSeconds)", "text": text])
    }

    func editNote(_ note: Note, at seconds: Int, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let i = notes.firstIndex(where: { $0.id == note.id }) else { return }
        notes[i].atSeconds = max(0, seconds)
        notes[i].text = text
        queue("/notes/\(note.id)", body: ["at_seconds": "\(notes[i].atSeconds)", "text": text])
    }

    func deleteNote(_ note: Note) {
        notes.removeAll { $0.id == note.id }
        queue("/notes/\(note.id)", method: "DELETE")
    }

    private func replace(_ item: Item) {
        if let i = todo.firstIndex(where: { $0.id == item.id }) { todo[i] = item }
        if let i = listened.firstIndex(where: { $0.id == item.id }) { listened[i] = item }
    }

    private func queue(_ path: String, body: [String: String]? = nil, method: String = "POST") {
        pending.append(Pending(path: path, body: body, method: method))
        save()
        Task { await sync() }
    }

    private func sendPending() async {
        while let next = pending.first {
            do {
                _ = try await API.send(next.path, method: next.method ?? "POST", body: next.body)
            } catch let error as APIError where error.message.hasPrefix("Server error 4") {
                // The server refused it for good (say, the video was deleted). Drop it.
            } catch {
                return  // offline: try again on the next sync
            }
            pending.removeFirst()
        }
    }
}

extension Fmt {
    static func nowServer() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }
}
