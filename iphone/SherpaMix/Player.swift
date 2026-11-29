import AVFoundation
import MediaPlayer
import UIKit

/// Plays one video's audio at a time, remembers where you stopped,
/// and shows on the lock screen with 10-second skips.
@MainActor
final class Player: ObservableObject {
    @Published private(set) var current: Item?
    @Published private(set) var isPlaying = false
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0

    var onFinished: ((Item) -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var lastSaved: Double = 0

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        setUpRemote()
    }

    func play(_ item: Item) {
        if current?.id == item.id {
            if !isPlaying { toggle() }
            return
        }
        savePosition()
        let playerItem = AVPlayerItem(url: Files.audio(item.id))
        player.replaceCurrentItem(with: playerItem)
        current = item
        duration = Double(item.durationSeconds ?? 0)
        time = Positions.get(item.id)
        if time > 0 { player.seek(to: CMTime(seconds: time, preferredTimescale: 600)) }

        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finished() }
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func toggle() {
        guard current != nil else { return }
        if isPlaying { player.pause(); savePosition() } else { player.play() }
        isPlaying.toggle()
        updateNowPlaying()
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
        player.pause()
        player.replaceCurrentItem(with: nil)
        current = nil
        isPlaying = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func tick(_ seconds: Double) {
        guard current != nil, seconds.isFinite else { return }
        time = seconds
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        if abs(seconds - lastSaved) >= 5 { savePosition() }
    }

    private func savePosition() {
        guard let id = current?.id else { return }
        Positions.set(id, time)
        lastSaved = time
    }

    private func finished() {
        guard let item = current else { return }
        Positions.clear(item.id)
        stop(ifPlaying: item.id)
        onFinished?(item)
    }

    private func updateNowPlaying() {
        guard let item = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.displayTitle,
            MPMediaItemPropertyArtist: item.channel ?? item.folder,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let image = UIImage(contentsOfFile: Files.thumb(item.youtubeId).path) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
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
