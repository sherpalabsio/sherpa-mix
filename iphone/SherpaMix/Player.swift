import AVFoundation
import MediaPlayer
import UIKit

/// Plays one video, music file or audiobook file at a time, remembers where you stopped,
/// and shows on the lock screen with 10-second skips.
/// Music always starts from the top; videos pick up where you stopped, and so does the file you were last on in a book.
/// Any other file of the book starts from the top.
/// Videos and music stop at the end of the file. An audiobook goes on to its next file, never to another book.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var current: Item?
    @Published private(set) var track: Track?
    @Published private(set) var trackFolder: LibFolder?
    @Published private(set) var isPlaying = false
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    /// How loud past the phone's maximum: 0 is off, then x2, x4, x8. Kept per video and per folder.
    @Published private(set) var boost = 0

    var onFinished: ((Item) -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var lastSaved: Double = 0
    private var positionKey: String?
    private var boostKey: String?
    private let booster = Booster()
    /// When the loaded file was written, to notice a fresh copy of it.
    private var loadedStamp: Date?

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        setUpRemote()
    }

    /// Loads the video, paused. The one already loaded stays as it is, unless its file was downloaded again.
    func open(_ item: Item) {
        guard current?.id != item.id || Self.stamp(Files.audio(item.id)) != loadedStamp else { return }
        load(Files.audio(item.id), key: "pos.\(item.id)", duration: item.durationSeconds, mode: .spokenAudio,
             boostKey: "boost.\(item.id)")
        current = item
        trackFolder = nil
        updateNowPlaying()
    }

    /// Loads a music or audiobook file, paused. The one already loaded stays as it is.
    func open(_ track: Track, in folder: LibFolder) {
        trackFolder = folder
        guard self.track?.id != track.id else { return }
        // Changing to another file of the book starts it from the top.
        if folder.isBook, Bookmarks.get(folder.id) != track.id { Positions.clear(key: "pos.t\(track.id)") }
        load(Files.track(track), key: folder.isBook ? "pos.t\(track.id)" : nil, duration: track.durationSeconds,
             mode: folder.isBook ? .spokenAudio : .default, boostKey: "boost.f\(folder.id)")
        self.track = track
        if folder.isBook {
            Bookmarks.set(folder.id, track.id)
            Bookmarks.lastBook = folder.id
        }
        updateNowPlaying()
    }

    /// Picks up files added to the playing folder since it was opened.
    func update(_ library: [LibFolder]) {
        guard let id = trackFolder?.id, let fresh = library.first(where: { $0.id == id }) else { return }
        trackFolder = fresh
    }

    /// The file before or after this one in its folder.
    func neighbour(_ step: Int) -> Track? {
        guard let track, let tracks = trackFolder?.tracks, let i = tracks.firstIndex(of: track),
              tracks.indices.contains(i + step) else { return nil }
        return tracks[i + step]
    }

    /// Next or previous file in the folder, playing if this one was. Back first goes to the start of this file.
    func jump(_ step: Int) {
        if step < 0 && time > 3 { return seek(to: 0) }
        guard let next = neighbour(step), let folder = trackFolder, Files.hasTrack(next) else { return }
        let wasPlaying = isPlaying
        open(next, in: folder)
        if wasPlaying { toggle() }
    }

    private func load(_ url: URL, key: String?, duration seconds: Int?, mode: AVAudioSession.Mode, boostKey: String) {
        savePosition()
        player.pause()
        isPlaying = false
        current = nil
        track = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: mode)
        loadedStamp = Self.stamp(url)
        let playerItem = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: playerItem)
        self.boostKey = boostKey
        setBoost(UserDefaults.standard.integer(forKey: boostKey))
        Task { [booster] in playerItem.audioMix = await booster.mix(for: playerItem.asset) }
        positionKey = key
        duration = Double(seconds ?? 0)
        time = key.map(Positions.get(key:)) ?? 0
        lastSaved = time
        if time > 0 { player.seek(to: CMTime(seconds: time, preferredTimescale: 600)) }

        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finished() }
        }
    }

    private static func stamp(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    func toggle() {
        guard current != nil || track != nil else { return }
        if isPlaying {
            player.pause()
            savePosition()
        } else {
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
        }
        isPlaying.toggle()
        updateNowPlaying()
    }

    /// Starts playing, if it isn't already.
    func play() {
        if !isPlaying { toggle() }
    }

    /// Next boost level, back to off after the loudest.
    func cycleBoost() {
        setBoost((boost + 1) % Booster.levels.count)
        if let boostKey { UserDefaults.standard.set(boost, forKey: boostKey) }
    }

    private func setBoost(_ level: Int) {
        boost = Booster.levels.indices.contains(level) ? level : 0
        booster.gain = Booster.levels[boost]
    }

    func skip(_ seconds: Double) { seek(to: time + seconds) }

    func seek(to seconds: Double) {
        let target = min(max(0, seconds), max(duration - 1, 0))
        time = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        savePosition()
        updateNowPlaying()
    }

    /// Stops playback when the current video leaves the list.
    func stop(ifPlaying id: Int) {
        guard current?.id == id else { return }
        stop()
    }

    /// Stops playback when the current file is deleted from the server.
    func stop(ifPlayingTrack id: Int) {
        guard track?.id == id else { return }
        stop()
    }

    private func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        current = nil
        track = nil
        trackFolder = nil
        positionKey = nil
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func tick(_ seconds: Double) {
        guard current != nil || track != nil, seconds.isFinite else { return }
        time = seconds
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        if abs(seconds - lastSaved) >= 5 { savePosition() }
    }

    private func savePosition() {
        guard let positionKey else { return }
        Positions.set(key: positionKey, time)
        lastSaved = time
    }

    private func finished() {
        if let key = positionKey { Positions.clear(key: key) }
        positionKey = nil
        if let item = current {
            stop()
            onFinished?(item)
        } else if let folder = trackFolder, folder.isBook, let next = neighbour(1), Files.hasTrack(next) {
            open(next, in: folder)
            toggle()
        } else {
            stop()
        }
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let item = current {
            info[MPMediaItemPropertyTitle] = item.displayTitle
            info[MPMediaItemPropertyArtist] = item.channel ?? item.folder
            if let image = UIImage(contentsOfFile: Files.thumb(item.youtubeId).path) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            }
        } else if let track {
            info[MPMediaItemPropertyTitle] = track.name
            info[MPMediaItemPropertyArtist] = trackFolder?.name
            if let image = Files.coverImage(trackFolder) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            }
        } else {
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setUpRemote() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isPlaying == false { self?.toggle() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { if self?.isPlaying == true { self?.toggle() } }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.toggle() }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skip(10) }
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skip(-10) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: event.positionTime) }
            return .success
        }
    }
}
