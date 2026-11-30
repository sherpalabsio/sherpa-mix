import Foundation

/// Downloads audio with a background session, so files keep coming while the app is closed.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloader()

    var backgroundCompletion: (() -> Void)?
    var onProgress: ((String, Int) -> Void)?   // key, percent
    var onDone: ((String, Bool) -> Void)?      // key, saved

    lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "io.sherpalabs.mix.downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    /// A video's key is its id ("12"); a music or audiobook file's is "t" and its file name ("t12.mp3").
    static func key(_ item: Item) -> String { String(item.id) }
    static func key(_ track: Track) -> String { "t\(track.id)\(track.ext)" }

    private static func target(_ key: String) -> URL? {
        if key.hasPrefix("t") { return Files.libraryDir.appendingPathComponent(String(key.dropFirst())) }
        return Int(key).map(Files.audio)
    }

    func activeKeys() async -> Set<String> {
        Set(await session.allTasks.compactMap(\.taskDescription))
    }

    func start(_ key: String, request: URLRequest) {
        let task = session.downloadTask(with: request)
        task.taskDescription = key
        task.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = downloadTask.taskDescription, let target = Self.target(key) else { return }
        var saved = false
        if (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 {
            Files.makeDirs()
            try? FileManager.default.removeItem(at: target)
            saved = (try? FileManager.default.moveItem(at: location, to: target)) != nil
        }
        DispatchQueue.main.async { self.onDone?(key, saved) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let percent = Int(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100)
        DispatchQueue.main.async { self.onProgress?(key, percent) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil, let key = task.taskDescription else { return }
        DispatchQueue.main.async { self.onDone?(key, false) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}
