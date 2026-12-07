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
    @Published private(set) var library: [LibFolder] = []
    /// Music and audiobook folders kept on this phone. The rest stay on the server only.
    @Published private(set) var onPhone: Set<Int> = Set(UserDefaults.standard.array(forKey: "libraryOnPhone") as? [Int] ?? [])
    @Published private(set) var trackProgress: [Int: Int] = [:]
    @Published private(set) var serverUsage: Usage?
    @Published var error: String?
    /// The file in the player, never removed from under it.
    var playingTrack: Int?

    private struct Cache: Codable { var todo: [Item], listened: [Item], folders: [String], notes: [Note]?, library: [LibFolder]? }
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
            library = cache.library ?? []
        }
        Downloader.shared.onProgress = { [weak self] key, percent in self?.progress(key, percent) }
        Downloader.shared.onDone = { [weak self] key, saved in self?.downloadDone(key, saved: saved) }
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
        case "downloading": return item.raising == true ? .serverRaising : .serverDownloading(item.progress)
        case "failed": return .failed
        case "ready": return .onServer
        default: return .waiting
        }
    }

    func library(_ kind: String) -> [LibFolder] {
        library.filter { $0.kind == kind }
    }

    func trackState(_ track: Track) -> RowState {
        if Files.hasTrack(track) { return .onPhone }
        if let percent = trackProgress[track.id] { return .phoneDownloading(percent) }
        return .onServer
    }

    /// The mark on a folder: none when all its files are here, the download so far, or a cloud.
    func folderState(_ folder: LibFolder) -> RowState {
        guard onPhone.contains(folder.id) else { return .onServer }
        let here = folder.tracks.filter(Files.hasTrack).count
        guard here < folder.tracks.count else { return .onPhone }
        let done = folder.tracks.reduce(0) { $0 + (Files.hasTrack($1) ? 100 : trackProgress[$1.id] ?? 0) }
        return .phoneDownloading(done / max(folder.tracks.count, 1))
    }

    /// Bytes on this phone: videos, music, books.
    var stored: Usage {
        func size(_ dir: URL) -> [String: Int64] {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return Dictionary(uniqueKeysWithValues: files.map {
                ($0.lastPathComponent, Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
            })
        }
        let library = size(Files.libraryDir)
        func kind(_ k: String) -> Int64 {
            self.library(k).flatMap(\.tracks).reduce(0) { $0 + (library["\($1.id)\($1.ext)"] ?? 0) }
        }
        let videos = size(Files.audioDir).values.reduce(0, +)
        return Usage(videos: videos, music: kind("music"), books: kind("book"), free: nil)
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
            async let b: [LibFolder] = API.get("/library")
            let (newFolders, newTodo, newListened, newNotes, newLibrary) = try await (f, t, l, n, b)
            // A change made while this was loading isn't on the server yet; the next round picks it up.
            guard pending.count == unsent else { return }
            folders = newFolders.map(\.name)
            todo = newTodo
            listened = newListened
            notes = newNotes
            library = newLibrary
            error = nil
            save()
        } catch {
            self.error = (error as? APIError)?.message ?? "Can't reach the server."
        }
        serverUsage = try? await API.get("/usage")
        await startDownloads()
        await fetchThumbs()
        await fetchCaptions()
        await fetchCovers()
        removeOldAudio()
        removeOldTracks()
        await reportOnPhone()
    }

    private func save() {
        try? JSONEncoder().encode(Cache(todo: todo, listened: listened, folders: folders, notes: notes, library: library))
            .write(to: Files.cache)
    }

    private func startDownloads() async {
        let running = await Downloader.shared.activeKeys()
        for item in todo where item.status == "ready" && !Files.hasAudio(item.id) && !running.contains(Downloader.key(item)) {
            guard var req = try? API.request("/items/\(item.id)/audio") else { continue }
            req.allowsCellularAccess = Prefs.mobileData
            Downloader.shared.start(Downloader.key(item), request: req)
        }
        // Whole files only: music and audiobooks never play from the server.
        for folder in library where onPhone.contains(folder.id) {
            for track in folder.tracks where !Files.hasTrack(track) && !running.contains(Downloader.key(track)) {
                guard var req = try? API.request("/library/tracks/\(track.id)/audio") else { continue }
                req.allowsCellularAccess = Prefs.mobileData
                Downloader.shared.start(Downloader.key(track), request: req)
            }
        }
    }

    private func progress(_ key: String, _ percent: Int) {
        if let id = trackId(key) { trackProgress[id] = percent } else if let id = Int(key) { phoneProgress[id] = percent }
    }

    private func downloadDone(_ key: String, saved: Bool) {
        if let id = trackId(key) {
            trackProgress[id] = nil
            objectWillChange.send()
            return
        }
        guard let id = Int(key) else { return }
        phoneProgress[id] = nil
        guard saved else { return }
        objectWillChange.send()
        Task { await reportOnPhone() }
    }

    /// "t12.mp3" -> 12
    private func trackId(_ key: String) -> Int? {
        guard key.hasPrefix("t") else { return nil }
        return Int(key.dropFirst().prefix { $0.isNumber })
    }

    /// Music and audiobook files go when their folder is no longer kept on the phone, or is gone.
    private func removeOldTracks() {
        let kept = Set(library.filter { onPhone.contains($0.id) }.flatMap(\.tracks).map { "\($0.id)\($0.ext)" })
        let files = (try? FileManager.default.contentsOfDirectory(at: Files.libraryDir, includingPropertiesForKeys: nil)) ?? []
        for file in files where !kept.contains(file.lastPathComponent) {
            if let playing = playingTrack, file.deletingPathExtension().lastPathComponent == String(playing) { continue }
            try? FileManager.default.removeItem(at: file)
        }
        objectWillChange.send()
    }

    func setOnPhone(_ folder: LibFolder, _ on: Bool) {
        if on { onPhone.insert(folder.id) } else { onPhone.remove(folder.id) }
        UserDefaults.standard.set(Array(onPhone), forKey: "libraryOnPhone")
        if on {
            Task { await startDownloads() }
        } else {
            Task {
                // Stop what's still coming, then free the space.
                let keys = Set(folder.tracks.map(Downloader.key))
                for task in await Downloader.shared.session.allTasks where keys.contains(task.taskDescription ?? "") { task.cancel() }
                removeOldTracks()
            }
        }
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

    /// Captions are small, so every video's are kept, like thumbnails.
    private func fetchCaptions() async {
        for item in todo + listened where item.hasCaptions == true
            && !FileManager.default.fileExists(atPath: Files.captions(item.youtubeId).path) {
            if let data = try? await API.send("/items/\(item.id)/captions") {
                Files.makeDirs()
                try? data.write(to: Files.captions(item.youtubeId))
            }
        }
    }

    /// Book covers: fetched when new or changed; old ones go.
    private func fetchCovers() async {
        var fetched = false
        for folder in library {
            guard let file = Files.cover(folder), !FileManager.default.fileExists(atPath: file.path),
                  let data = try? await API.send("/library/folders/\(folder.id)/cover") else { continue }
            try? data.write(to: file)
            fetched = true
        }
        let keep = Set(library.compactMap { Files.cover($0)?.lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(at: Files.coverDir, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        if fetched { objectWillChange.send() }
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

    /// Thumbnails and captions go when their video is gone from both lists.
    private func removeOldThumbs() {
        let known = Set((todo + listened).map(\.youtubeId))
        let files = [Files.thumbDir, Files.captionsDir].flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? []
        }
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

    func isListened(_ item: Item) -> Bool {
        listened.contains { $0.id == item.id }
    }

    func markTodo(_ item: Item) {
        guard let index = listened.firstIndex(where: { $0.id == item.id }) else { return }
        var moved = listened.remove(at: index)
        moved.list = "todo"
        moved.listenedAt = nil
        todo.append(moved)
        queue("/items/\(item.id)/todo")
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
