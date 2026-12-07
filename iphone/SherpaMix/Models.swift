import Foundation
import UIKit

struct Item: Codable, Identifiable, Equatable {
    let id: Int
    let youtubeId: String
    var list: String
    var status: String
    var title: String?
    var channel: String?
    var publishedOn: String?
    var durationSeconds: Int?
    var folder: String
    var progress: Int?
    var raising: Bool?
    var onPhoneAt: String?
    var listenedAt: String?
    var pinnedAt: String?
    var hasCaptions: Bool?

    var pinned: Bool { pinnedAt != nil }

    var displayTitle: String { title ?? youtubeId }
    var thumbURL: URL { URL(string: "https://i.ytimg.com/vi/\(youtubeId)/mqdefault.jpg")! }
    var meta: String { [Fmt.day(publishedOn), Fmt.length(durationSeconds)].compactMap { $0 }.joined(separator: " · ") }
}

/// Something to check later, at a second in a video.
struct Note: Codable, Identifiable, Equatable {
    let id: String
    let itemId: Int
    var atSeconds: Int
    var text: String
}

/// An uploaded music or audiobook file.
struct Track: Codable, Identifiable, Equatable {
    let id: Int
    let name: String
    let ext: String
    let sizeBytes: Int?
    let durationSeconds: Int?
}

/// A music folder (album, playlist) or one audiobook, its files in play order.
struct LibFolder: Codable, Identifiable, Equatable {
    let id: Int
    let kind: String   // "music" or "book"
    let name: String
    let tracks: [Track]
    /// Changes when the book's cover does; nil when there is none.
    let cover: Int?

    var isBook: Bool { kind == "book" }
    var seconds: Int { tracks.reduce(0) { $0 + ($1.durationSeconds ?? 0) } }
    var bytes: Int64 { tracks.reduce(0) { $0 + Int64($1.sizeBytes ?? 0) } }
}

/// Disk space used, in bytes.
struct Usage: Codable {
    let videos: Int64
    let music: Int64
    let books: Int64
    let free: Int64?

    var total: Int64 { videos + music + books }
}

struct Folder: Codable {
    let id: Int
    let name: String
}

/// Where a video is on its way to the phone, as shown on its row.
enum RowState: Equatable {
    case onPhone, phoneDownloading(Int), serverDownloading(Int?), serverRaising, onServer, waiting, failed
}

enum Fmt {
    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// "2024-09-03" -> "Sep 3" this year, "Sep 3, 2021" before.
    static func day(_ text: String?) -> String? {
        guard let text, let date = iso.date(from: String(text.prefix(10))) else { return nil }
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    static func length(_ seconds: Int?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let minutes = max(1, Int((Double(seconds) / 60).rounded()))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The server's "2024-11-28 10:00:00" (UTC) as a date.
    static func serverTime(_ text: String?) -> Date? {
        guard let text else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: text)
    }
}

/// Files kept on the phone: audio, thumbnails and the last copy of the lists.
enum Files {
    static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let audioDir = docs.appendingPathComponent("audio", isDirectory: true)
    static let thumbDir = docs.appendingPathComponent("thumbs", isDirectory: true)
    static let libraryDir = docs.appendingPathComponent("library", isDirectory: true)
    static let coverDir = docs.appendingPathComponent("covers", isDirectory: true)
    static let captionsDir = docs.appendingPathComponent("captions", isDirectory: true)
    static let cache = docs.appendingPathComponent("lists.json")

    static func audio(_ id: Int) -> URL { audioDir.appendingPathComponent("\(id).m4a") }
    static func thumb(_ youtubeId: String) -> URL { thumbDir.appendingPathComponent("\(youtubeId).jpg") }
    static func captions(_ youtubeId: String) -> URL { captionsDir.appendingPathComponent("\(youtubeId).json") }
    static func hasAudio(_ id: Int) -> Bool { FileManager.default.fileExists(atPath: audio(id).path) }
    static func track(_ track: Track) -> URL { libraryDir.appendingPathComponent("\(track.id)\(track.ext)") }
    static func hasTrack(_ track: Track) -> Bool { FileManager.default.fileExists(atPath: self.track(track).path) }
    static func cover(_ folder: LibFolder) -> URL? {
        folder.cover.map { coverDir.appendingPathComponent("\(folder.id)-\($0).jpg") }
    }
    static func coverImage(_ folder: LibFolder?) -> UIImage? {
        folder.flatMap(cover).flatMap { UIImage(contentsOfFile: $0.path) }
    }

    static func makeDirs() {
        for dir in [audioDir, thumbDir, libraryDir, coverDir, captionsDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// What's said in a video, line by line, timed to its audio.
struct Captions {
    struct Line { let start: Double, end: Double, text: String }
    let lines: [Line]

    init?(youtubeId: String) {
        guard let data = try? Data(contentsOf: Files.captions(youtubeId)),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else { return nil }
        lines = rows.compactMap { row in
            guard row.count == 3, let start = row[0] as? Double, let end = row[1] as? Double,
                  let text = row[2] as? String else { return nil }
            return Line(start: start, end: end, text: text)
        }
    }

    /// The line being said at this second, if any.
    func line(at time: Double) -> String? {
        guard let line = lines.last(where: { $0.start <= time }), line.end > time else { return nil }
        return line.text
    }
}

/// Where you stopped in each video ("pos.12") and audiobook file ("pos.t12").
enum Positions {
    static func get(_ id: Int) -> Double { get(key: "pos.\(id)") }
    static func clear(_ id: Int) { UserDefaults.standard.removeObject(forKey: "pos.\(id)") }
    static func get(track id: Int) -> Double { get(key: "pos.t\(id)") }

    static func get(key: String) -> Double { UserDefaults.standard.double(forKey: key) }
    static func set(key: String, _ seconds: Double) { UserDefaults.standard.set(seconds, forKey: key) }
    static func clear(key: String) { UserDefaults.standard.removeObject(forKey: key) }
}

/// The audiobook file you were last on, per book.
enum Bookmarks {
    static func get(_ folderId: Int) -> Int? { UserDefaults.standard.object(forKey: "book.\(folderId)") as? Int }
    static func set(_ folderId: Int, _ trackId: Int) { UserDefaults.standard.set(trackId, forKey: "book.\(folderId)") }

    /// The book you listened to last.
    static var lastBook: Int? {
        get { UserDefaults.standard.object(forKey: "lastBook") as? Int }
        set { UserDefaults.standard.set(newValue, forKey: "lastBook") }
    }
}
