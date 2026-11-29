import Foundation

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
    var onPhoneAt: String?
    var listenedAt: String?
    var pinnedAt: String?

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

struct Folder: Codable {
    let id: Int
    let name: String
}

/// Where a video is on its way to the phone, as shown on its row.
enum RowState: Equatable {
    case onPhone, phoneDownloading(Int), serverDownloading(Int?), onServer, waiting, failed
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
    static let cache = docs.appendingPathComponent("lists.json")

    static func audio(_ id: Int) -> URL { audioDir.appendingPathComponent("\(id).m4a") }
    static func thumb(_ youtubeId: String) -> URL { thumbDir.appendingPathComponent("\(youtubeId).jpg") }
    static func hasAudio(_ id: Int) -> Bool { FileManager.default.fileExists(atPath: audio(id).path) }

    static func makeDirs() {
        for dir in [audioDir, thumbDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// Where you stopped in each video.
enum Positions {
    static func get(_ id: Int) -> Double { UserDefaults.standard.double(forKey: "pos.\(id)") }
    static func set(_ id: Int, _ seconds: Double) { UserDefaults.standard.set(seconds, forKey: "pos.\(id)") }
    static func clear(_ id: Int) { UserDefaults.standard.removeObject(forKey: "pos.\(id)") }
}
