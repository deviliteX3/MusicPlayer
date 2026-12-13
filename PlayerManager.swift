import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Combine

@MainActor
final class PlayerManager: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published private(set) var rate: Float = 1
    @Published private(set) var artwork: UIImage?
    @Published private(set) var sleepEndsAt: Date?

    var isScrubbing = false
    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    private let player = AVPlayer()
    private var original: [Track] = []
    private var sleepTimer: Timer?
    private var artworkTask: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()

    init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)

        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.isPlaying = (status != .paused)
                self?.updateNowPlaying()
            }.store(in: &bag)

        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            let s = t.seconds
            Task { @MainActor in
                guard let self, !self.isScrubbing else { return }
                self.currentTime = s.isFinite ? s : 0
            }
        }

        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.trackEnded() }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self, let raw, AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                if AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) { self.resume() }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                guard let raw, AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
                self?.pause() // headphones unplugged
            }
        }
        configureRemote()
    }

    // MARK: Playback control

    func play(_ tracks: [Track], startAt track: Track? = nil, shuffled: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        if let s = shuffled { shuffle = s }
        original = tracks
        let start = track ?? (shuffle ? tracks.randomElement()! : tracks[0])
        rebuildQueue(keeping: start)
        load()
    }

    func resume() {
        guard current != nil else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.playImmediately(atRate: rate)
    }
    func pause() { player.pause() }
    func toggle() { isPlaying ? pause() : resume() }

    func next() { advance(auto: false) }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 || (index == 0 && repeatMode != .all) { seek(to: 0); return }
        index = index == 0 ? queue.count - 1 : index - 1
        load()
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i; load()
    }

    func seek(to seconds: Double) {
        let t = max(0, duration > 0 ? min(seconds, duration) : seconds)
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = t
        updateNowPlaying()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []; original = []; index = 0
        currentTime = 0; duration = 0; artwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Modes

    func toggleShuffle() {
        shuffle.toggle()
        if let cur = current { rebuildQueue(keeping: cur) }
    }

    func cycleRepeat() {
        repeatMode = repeatMode == .off ? .all : (repeatMode == .all ? .one : .off)
    }

    func setRate(_ r: Float) {
        rate = r
        if isPlaying { player.rate = r }
        updateNowPlaying()
    }

    func setSleepTimer(minutes: Int?) {
        sleepTimer?.invalidate(); sleepTimer = nil; sleepEndsAt = nil
        guard let m = minutes else { return }
        let secs = Double(m) * 60
        sleepEndsAt = Date().addingTimeInterval(secs)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.pause(); self?.sleepEndsAt = nil }
        }
    }

    // MARK: Queue editing

    func playNext(_ t: Track) {
        guard !queue.isEmpty else { play([t]); return }
        queue.insert(t, at: index + 1); original.append(t)
    }

    func addToQueue(_ t: Track) {
        guard !queue.isEmpty else { play([t]); return }
        queue.append(t); original.append(t)
    }

    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i), i != index else { return }
        let t = queue.remove(at: i)
        if let k = original.firstIndex(where: { $0.id == t.id }) { original.remove(at: k) }
        if i < index { index -= 1 }
    }

    /// Call when a track is deleted from the library.
    func purge(_ id: UUID) {
        if current?.id == id { stop(); return }
        let cur = current
        queue.removeAll { $0.id == id }
        original.removeAll { $0.id == id }
        if let cur { index = queue.firstIndex { $0.id == cur.id } ?? 0 }
    }

    // MARK: Internals

    private func rebuildQueue(keeping start: Track) {
        if shuffle {
            queue = [start] + original.filter { $0.id != start.id }.shuffled()
            index = 0
        } else {
            queue = original
            index = original.firstIndex { $0.id == start.id } ?? 0
        }
    }

    private func load() {
        guard let t = current else { return }
        let item = AVPlayerItem(url: t.url)
        item.audioTimePitchAlgorithm = .spectral
        player.replaceCurrentItem(with: item)
        currentTime = 0
        duration = t.duration
        artwork = nil
        artworkTask?.cancel()
        artworkTask = Task {
            let img = await Media.artwork(for: t.url)
            guard !Task.isCancelled else { return }
            self.artwork = img
            self.updateNowPlaying()
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.playImmediately(atRate: rate)
        updateNowPlaying()
    }

    private func trackEnded() {
        if repeatMode == .one { seek(to: 0); player.playImmediately(atRate: rate); return }
        advance(auto: true)
    }

    private func advance(auto: Bool) {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            index += 1; load()
        } else if repeatMode == .all {
            if shuffle, let first = queue.first { queue = [first] + queue.dropFirst().shuffled() }
            index = 0; load()
        } else if auto {
            player.pause(); seek(to: 0)       // end of queue: stop at the beginning
        } else {
            seek(to: 0)
        }
    }

    // MARK: Lock screen / Control Center

    private nonisolated static func makeArtwork(_ img: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }

    private func updateNowPlaying() {
        guard let t = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate)
        ]
        if let img = artwork { info[MPMediaItemPropertyArtwork] = Self.makeArtwork(img) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let p = e.positionTime
            Task { @MainActor in self?.seek(to: p) }
            return .success
        }
    }
}
