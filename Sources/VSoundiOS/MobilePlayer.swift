import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

// Audio route negotiation can block. Serialize it off the UI thread, including on iOS 16.
private actor MobileAudioSession {
    func setActive(_ active: Bool) throws {
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        if active && session.category != .playback {
            try session.setCategory(.playback, mode: .default)
        }
        try session.setActive(active, options: active ? [] : .notifyOthersOnDeactivation)
    }
}

@MainActor
final class MobilePlayer: ObservableObject {
    @Published private(set) var state = MobileSnapshot()
    @Published private(set) var position: Double = 0
    @Published private(set) var playing = false
    @Published private(set) var importing = false
    @Published private(set) var loaded = false
    @Published var status: String?
    @Published var error: String?

    @Published private(set) var buffering = false
    let sources: MobileSources
    private var resolving: Task<Void, Never>?
    private var remainingSources: ArraySlice<MobileSource> = []
    private var bufferTimeout: Task<Void, Never>?
    private var transport: NSKeyValueObservation?
    private var online: [String: OnlineSearchResult] = [:]
    private var localResume: (PlaybackQueue, Double)?
    private var streamingDuration: Double?
    let store: MobileLibrary
    private let player = AVPlayer()
    private let makeItem: (URL) -> AVPlayerItem
    private var songsByID: [String: MobileSong] = [:]
    private var changes: Task<Void, Never>?
    private var restoreTask: Task<MobileSnapshot, Error>?
    private var lastPositionSave = Date()
    private var audioObservations: [NSObjectProtocol] = []
    private var time: Any?
    private var ready: NSKeyValueObservation?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var artworkByID: (String, MPMediaItemArtwork)?
    private var writable = true
    private var resumeAfterInterruption = false
    private let integratesWithSystem: Bool
    private let audioSession = MobileAudioSession()
    private var sessionChange: Task<Void, Never>?

    init(store: MobileLibrary = MobileLibrary(), integratesWithSystem: Bool = true,
         makeItem: @escaping (URL) -> AVPlayerItem = { AVPlayerItem(url: $0) }) {
        self.store = store
        self.makeItem = makeItem
        sources = MobileSources(root: store.paths.root)
        self.integratesWithSystem = integratesWithSystem
        player.actionAtItemEnd = .pause
        transport = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateBuffering() }
        }
        time = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.3, preferredTimescale: 600),
                                              queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, time.seconds.isFinite, self.player.currentItem != nil else { return }
                let actual = self.player.currentTime().seconds
                // Use the currently attached item, not an old item's enqueued callback.
                if actual.isFinite { self.position = max(0, actual) }
                if self.playing, self.localResume == nil, Date().timeIntervalSince(self.lastPositionSave) >= 10 {
                    self.lastPositionSave = Date()
                    self.scheduleSave()
                }
            }
        }
        let center = NotificationCenter.default
        audioObservations.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) {
            [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            Task { @MainActor in
                guard let self, self.playing, item === self.player.currentItem else { return }
                self.handleEnd()
            }
        })
        audioObservations.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) {
            [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            Task { @MainActor in self?.playbackFailed(item) }
        })
        if integratesWithSystem {
            registerCommands()
            audioObservations.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                                        queue: .main) { [weak self] note in
                let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
                Task { @MainActor in
                    guard let self, let kind, let type = AVAudioSession.InterruptionType(rawValue: kind) else { return }
                    if type == .began {
                        self.resumeAfterInterruption = self.playing
                        self.pause(yieldSession: false)
                    } else {
                        if self.resumeAfterInterruption,
                           AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) { self.play() }
                        self.resumeAfterInterruption = false
                    }
                }
            })
            audioObservations.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                                        queue: .main) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                Task { @MainActor in self?.pause() }
            })
        }
    }

    deinit {
        sessionChange?.cancel()
        resolving?.cancel()
        bufferTimeout?.cancel()
        if let time { player.removeTimeObserver(time) }
        audioObservations.forEach(NotificationCenter.default.removeObserver)
        for (command, token) in commandTargets { command.removeTarget(token) }
        changes?.cancel()
    }

    var current: MobileSong? { state.queue.currentID.flatMap { songsByID[$0] } }
    var duration: Double { streamingDuration ?? current?.duration ?? 0 }
    var upcoming: [MobileSong] { state.queue.upcomingIDs.compactMap { songsByID[$0] } }
    var sort: TrackSort { state.librarySort ?? .libraryDefault }

    func song(_ id: String) -> MobileSong? { songsByID[id] }

    func restore() async {
        guard !loaded else { return }
        let loading = restoreTask ?? Task { [store] in try await store.read() }
        restoreTask = loading
        let result = await loading.result
        // Launch and an "Open in…" event can arrive at the same time.
        guard !loaded else { return }
        restoreTask = nil
        switch result {
        case .success(let saved):
            state = saved
            indexSongs()
            if let current { load(current, at: state.position, start: false) }
        case .failure:
            writable = false
            self.error = "本机曲库索引暂时无法读取。原文件没有被改动。"
        }
        loaded = true
    }

    func importSelections(_ urls: [URL]) async {
        guard loaded, !importing, writable, !urls.isEmpty else { return }
        importing = true
        defer { importing = false }
        let result = await store.importFiles(urls, existing: Set(songsByID.keys))
        if !result.songs.isEmpty {
            state.songs.append(contentsOf: result.songs)
            indexSongs()
            await persist()
        }
        var summary = ["导入 \(result.songs.count) 首"]
        if result.duplicates > 0 { summary.append("重复 \(result.duplicates) 首") }
        if result.failures > 0 { summary.append("无法读取 \(result.failures) 项") }
        status = summary.joined(separator: " · ")
    }

    func startOnline(_ result: OnlineSearchResult, in results: [OnlineSearchResult]) {
        guard loaded else { return }
        if localResume == nil {
            localResume = (state.queue, position)
            scheduleSave()
        }
        online = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        indexSongs()
        state.queue.start(result.id, in: results.map(\.id))
        load(result.song, start: true)
    }

    func start(_ song: MobileSong, in songs: [MobileSong]) {
        if localResume != nil {
            localResume = nil
            online = [:]
            indexSongs()
        }
        state.queue.start(song.id, in: songs.map(\.id))
        load(song, start: true)
        scheduleSave()
    }

    func setSort(_ sort: TrackSort) {
        guard self.sort != sort else { return }
        var next = state
        next.librarySort = sort
        next.songs = sort.sorted(next.songs)
        state = next
        scheduleSave()
    }

    func toggle() { playing ? pause() : play() }

    func play() {
        if playing { return }
        if current == nil {
            guard let first = state.songs.first else { return }
            start(first, in: state.songs)
            return
        }
        if player.currentItem == nil, let current, online[current.id] != nil {
            load(current, at: position, start: true)
            return
        }
        if player.currentItem == nil, let current {
            load(current, at: position, start: false)
        }
        guard player.currentItem != nil else { return }
        if duration > 0, position >= duration - 0.08 { seek(0) }
        playing = true
        if integratesWithSystem { setSessionActive(true) } else { player.play() }
        updateBuffering()
        publishNowPlaying()
        scheduleSave()
    }

    private func setSessionActive(_ active: Bool) {
        sessionChange?.cancel()
        sessionChange = Task { [weak self, audioSession] in
            do {
                try await audioSession.setActive(active)
                guard active, !Task.isCancelled, let self, self.playing else { return }
                self.player.play()
                self.publishNowPlaying()
            } catch {
                guard active, !Task.isCancelled, let self else { return }
                self.pause()
                self.error = "无法开启音频输出。请检查系统音频或稍后重试。"
            }
        }
    }

    func pause(yieldSession: Bool = true) {
        sessionChange?.cancel()
        if buffering { detachItem() }
        player.pause()
        playing = false
        if yieldSession {
            resumeAfterInterruption = false
            if integratesWithSystem { setSessionActive(false) }
        }
        publishNowPlaying()
        scheduleSave()
    }

    func seek(_ raw: Double) {
        guard raw.isFinite, !buffering, player.currentItem != nil || current?.isOnline == true else { return }
        let value = min(max(raw, 0), duration)
        position = value
        if player.currentItem != nil {
            player.seek(to: CMTime(seconds: value, preferredTimescale: 600),
                        toleranceBefore: CMTime(seconds: 0.18, preferredTimescale: 600),
                        toleranceAfter: CMTime(seconds: 0.18, preferredTimescale: 600))
        }
        publishNowPlaying()
        scheduleSave()
    }

    func next() {
        guard let id = state.queue.next(), let song = songsByID[id] else { return }
        load(song, start: playing)
        scheduleSave()
    }

    func previous() {
        if position > 3.5 { seek(0); return }
        guard let id = state.queue.previous(), let song = songsByID[id] else { return }
        load(song, start: playing)
        scheduleSave()
    }

    func jump(_ song: MobileSong) {
        guard state.queue.trackIDs.contains(song.id) else { return }
        if song.id == state.queue.currentID { toggle(); return }
        state.queue.start(song.id, in: state.queue.trackIDs)
        load(song, start: true)
        scheduleSave()
    }

    func addNext(_ song: MobileSong) {
        state.queue.playNext(song.id)
        publishNowPlaying()
        scheduleSave()
    }

    func removeUpcoming(_ song: MobileSong) {
        state.queue.removeUpcoming(song.id)
        publishNowPlaying()
        scheduleSave()
    }

    func shuffle() { state.queue.toggleShuffle(); publishNowPlaying(); scheduleSave() }
    func repeatMode() { state.queue.repeatMode.cycle(); publishNowPlaying(); scheduleSave() }

    func favorite(_ song: MobileSong) {
        guard !song.isOnline else { return }
        if !state.favorites.insert(song.id).inserted { state.favorites.remove(song.id) }
        scheduleSave()
    }

    func persist() async {
        guard writable else { return }
        var snapshot = state
        snapshot.position = position.isFinite ? max(0, position) : 0
        if let localResume {
            snapshot.queue = localResume.0
            snapshot.position = localResume.1
        }
        do { try await store.save(snapshot) }
        catch { self.error = "无法保存曲库。请检查设备可用空间后重试。" }
    }

    private func scheduleSave() {
        guard loaded else { return }
        changes?.cancel()
        changes = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 230_000_000)
            if !Task.isCancelled { await self?.persist() }
        }
    }

    private func indexSongs() {
        songsByID = Dictionary(state.songs.map { ($0.id, $0) }, uniquingKeysWith: { old, _ in old })
        for result in online.values { songsByID[result.id] = result.song }
        state.songs = sort.sorted(state.songs)
    }

    private func detachItem() {
        if playing { sessionChange?.cancel() }
        resolving?.cancel(); resolving = nil; buffering = false
        bufferTimeout?.cancel(); bufferTimeout = nil
        player.pause()
        ready = nil
        player.replaceCurrentItem(with: nil)
    }

    private func load(_ song: MobileSong, at startPosition: Double = 0, start: Bool) {
        detachItem()
        playing = false
        remainingSources = []
        position = max(0, startPosition)
        streamingDuration = nil
        error = nil
        if let result = online[song.id] {
            guard start else { publishNowPlaying(); return }
            remainingSources = sources.items.filter(\.script.enabled)[...]
            resolveNext(result)
            return
        }
        guard let url = store.paths.audio(song), FileManager.default.isReadableFile(atPath: url.path) else {
            player.replaceCurrentItem(with: nil)
            error = "设备上的文件已经不可读取，请从“文件”重新导入。"
            publishNowPlaying()
            return
        }
        position = min(max(0, startPosition), song.duration)
        attach(url, start: start)
    }

    private func resolveNext(_ result: OnlineSearchResult) {
        guard let source = remainingSources.popFirst() else {
            pause()
            error = sources.items.contains(where: \.script.enabled)
                ? "这首歌暂时无法播放，请检查网络或在「在线音乐 → 音源」中更换音源。"
                : "请先在「在线音乐 → 音源」中启用一个音源。"
            return
        }
        playing = true
        buffering = true
        publishNowPlaying()
        resolving = Task { [weak self] in
            let url = try? await source.resolve(result)
            guard let self, !Task.isCancelled, self.current?.id == result.id else { return }
            self.resolving = nil
            guard let url else { self.resolveNext(result); return }
            self.playing = false
            self.attach(url, start: true)
        }
    }

    private func updateBuffering() {
        guard let item = player.currentItem, current?.isOnline == true else { return }
        let waiting = playing && player.timeControlStatus != .playing
        if waiting != buffering { buffering = waiting; publishNowPlaying() }
        guard waiting else { bufferTimeout?.cancel(); bufferTimeout = nil; return }
        guard bufferTimeout == nil else { return }
        bufferTimeout = Task { [weak self, weak item] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            if let item { self?.playbackFailed(item) }
        }
    }

    private func playbackFailed(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        detachItem()
        if let id = state.queue.currentID, let result = online[id] {
            if playing { resolveNext(result) }
        } else {
            pause()
            error = "系统无法解码这首歌。请换用 MP3、AAC、FLAC 或 WAV 文件。"
        }
    }

    private func attach(_ url: URL, start: Bool) {
        let item = makeItem(url)
        player.replaceCurrentItem(with: item)
        if position > 0 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        ready = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
            guard let item, item.status != .unknown else { return }
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                if item.status == .readyToPlay {
                    if !url.isFileURL, item.duration.seconds.isFinite, item.duration.seconds > 0 {
                        self.streamingDuration = item.duration.seconds
                        self.publishNowPlaying()
                    }
                    return
                }
                self.playbackFailed(item)
            }
        }
        if start { play() } else { publishNowPlaying() }
    }

    private func handleEnd() {
        if let id = state.queue.next(automatic: true), let song = songsByID[id] { load(song, start: true) }
        else { pause(); seek(0) }
        scheduleSave()
    }

    private func publishNowPlaying() {
        guard integratesWithSystem else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = current != nil
        center.pauseCommand.isEnabled = current != nil
        center.togglePlayPauseCommand.isEnabled = current != nil
        center.nextTrackCommand.isEnabled = !upcoming.isEmpty || (current != nil && state.queue.repeatMode == .all)
        center.previousTrackCommand.isEnabled = current != nil
        center.changePlaybackPositionCommand.isEnabled = !buffering && duration > 0
        guard let song = current, player.currentItem != nil || song.isOnline else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        if artworkByID?.0 != song.id {
            artworkByID = nil
            if let url = store.paths.cover(song), let image = UIImage(contentsOfFile: url.path) {
                artworkByID = (song.id, MPMediaItemArtwork(boundsSize: image.size) { _ in image })
            }
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title, MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album, MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing && !buffering ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let art = artworkByID?.1 { info[MPMediaItemPropertyArtwork] = art }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func registerCommands() {
        let n = MPRemoteCommandCenter.shared()
        func track(_ command: MPRemoteCommand, _ callback: @escaping @MainActor (MobilePlayer) -> Void) {
            commandTargets.append((command, command.addTarget { [weak self] _ in
                Task { @MainActor in if let self { callback(self) } }
                return .success
            }))
        }
        track(n.playCommand, { $0.play() })
        track(n.pauseCommand, { $0.pause() })
        track(n.togglePlayPauseCommand, { $0.toggle() })
        track(n.nextTrackCommand, { $0.next() })
        track(n.previousTrackCommand, { $0.previous() })
        commandTargets.append((n.changePlaybackPositionCommand, n.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let position = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(position) }
            return .success
        }))
        publishNowPlaying()
    }
}
