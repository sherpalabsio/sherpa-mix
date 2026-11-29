import Foundation

/// Downloads audio with a background session, so files keep coming while the app is closed.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    static let shared = Downloader()

    var backgroundCompletion: (() -> Void)?
    var onProgress: ((Int, Int) -> Void)?   // item id, percent
    var onDone: ((Int, Bool) -> Void)?      // item id, saved

    lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "io.sherpalabs.mix.downloads")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func activeIDs() async -> Set<Int> {
        Set(await session.allTasks.compactMap { Int($0.taskDescription ?? "") })
    }

    func start(_ id: Int, request: URLRequest) {
        let task = session.downloadTask(with: request)
        task.taskDescription = String(id)
        task.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = Int(downloadTask.taskDescription ?? "") else { return }
        let ok = (downloadTask.response as? HTTPURLResponse)?.statusCode == 200
        if ok {
            Files.makeDirs()
            let target = Files.audio(id)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.moveItem(at: location, to: target)
        }
        DispatchQueue.main.async { self.onDone?(id, ok && Files.hasAudio(id)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = Int(downloadTask.taskDescription ?? ""), totalBytesExpectedToWrite > 0 else { return }
        let percent = Int(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100)
        DispatchQueue.main.async { self.onProgress?(id, percent) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil, let id = Int(task.taskDescription ?? "") else { return }
        DispatchQueue.main.async { self.onDone?(id, false) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}
