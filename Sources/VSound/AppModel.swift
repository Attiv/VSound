import AppKit
import Foundation
import MusicCore
import Observation
import UniformTypeIdentifiers

enum LibraryPage: String, CaseIterable, Identifiable {
    case songs, albums, artists, favorites, recent, online
    var id: String { rawValue }
    var title: String {
        switch self { case .songs: "所有歌曲"; case .albums: "专辑"; case .artists: "歌手"; case .favorites: "我的收藏"; case .recent: "最近播放"; case .online: "在线音乐" }
    }
    var symbol: String {
        switch self { case .songs: "music.note.list"; case .albums: "square.stack"; case .artists: "person.2"; case .favorites: "heart"; case .recent: "clock"; case .online: "dot.radiowaves.left.and.right" }
    }
}

@MainActor @Observable
final class AppModel {
    static let openedFolderID = UUID()
    var tracks: [Track] = []
    var onlineTracks: [Track] = []
    /// Files opened from Finder or dropped onto the app that are not part of a
    /// scanned folder. They play for this session but are not written to the
    /// library, so a later launch never shows an unreadable ghost entry.
    var openedTracks: [Track] = []
    var folders: [LibraryFolder] = []
    var favorites: Set<String> = []
    var recentIDs: [String] = []
    var queue = PlaybackQueue()
    var equalizer = EQSettings()
    var customPresets: [SavedEQPreset] = []
    var volume: Float = 0.7
    var onlineLyrics = false
    var lyricsOffsets: [String: Double] = [:]
    var hotKeys: [String: HotKeyBinding] = [:]
    var hotKeysEnabled = true
    var playlists: [MusicPlaylist] = []
    var preferences = PlayerPreferences()
    var loudnessRecords: [String: LoudnessRecord] = [:]
    var selectedPlaylistID: UUID?
    var isAnalyzing = false
    var analysisProgress = 0
    var analysisStatus: String?
    var isCheckingUpdates = false
    var updateStatus: String?
    var availableUpdate: ReleaseUpdate?
    let outputs = OutputDevices()
    let desktopLyrics = DesktopLyricsController()
    @ObservationIgnored var watcher: LibraryWatcher?
    @ObservationIgnored var needsRescan = false
    @ObservationIgnored var analysisTask: Task<Void, Never>?
    @ObservationIgnored var updateTask: Task<Void, Never>?
    @ObservationIgnored var preparedQueue: PlaybackQueue?
    @ObservationIgnored var profileUID: String?
    var page: LibraryPage = .songs
    var selectedFolderID: UUID?
    var selectedGroup: String?
    var search = ""
    var showInspector = true
    var settingsTab = "general"
    var inspectorTab = "lyrics"
    var showNowPlaying = false
    var isImporting = false
    var importCount = 0
    var notice: String?
    var error: String?
    var onlineResults: [OnlineSearchResult] = []
    var onlineSources: [OnlineSourceScript] = []
    var onlineStatus: String?
    var onlineLoadingID: String?
    var onlineSearching = false
    /// Text in the online search box, kept when browsing other pages so
    /// coming back restores both the query and its results.
    var onlineQuery = ""
    /// Current search results and tracks still used by a saved view or queue.
    var onlineInfo: [String: OnlineSearchResult] = [:]
    /// The result that is actually resolving or playing for a track id. It
    /// differs from `onlineInfo` when playback automatically switched sources.
    var onlineActiveInfo: [String: OnlineSearchResult] = [:]
    var unavailableFolders: Set<UUID> = []
    let player = AudioPlayer()
    let lyrics: LyricsModel
    let cloud: CloudModel
    let shortcuts = HotKeyManager()
    @ObservationIgnored private let store: StateStore
    @ObservationIgnored private let scanner: LibraryScanner
    @ObservationIgnored private let diskQueue = DispatchQueue(label: "app.vsound.persistence", qos: .utility)
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var saveTimer: Timer?
    @ObservationIgnored private var scopedURLs: [UUID: URL] = [:]
    @ObservationIgnored private var openedScopedURLs: [String: URL] = [:]
    @ObservationIgnored var onlineRuntimes: [String: LXSourceRuntime] = [:]
    @ObservationIgnored var onlineSearchTask: Task<Void, Never>?
    @ObservationIgnored var onlineLoadTask: Task<Void, Never>?
    @ObservationIgnored var onlineSearchGeneration = 0
    @ObservationIgnored var onlineResultQuery: String?
    @ObservationIgnored var onlineScriptID: String?
    @ObservationIgnored var onlineRetryCount = 0
    @ObservationIgnored private var canSave = true
    @ObservationIgnored private var remote: RemoteControl?

    init(store: StateStore = StateStore()) {
        self.store = store
        scanner = LibraryScanner(artworkDirectory: store.artworkDirectory)
        lyrics = LyricsModel(client: LyricsClient(directory: store.lyricsDirectory))
        cloud = CloudModel(directory: store.cloudMusicDirectory)
        onlineSources = Self.loadOnlineSources()
        do {
            let state = try store.load()
            tracks = state.tracks; folders = state.folders; favorites = state.favorites
            recentIDs = state.recentIDs; queue = state.queue
            equalizer = state.equalizer; equalizer.normalize(); customPresets = state.customPresets
            volume = state.volume.isFinite ? min(1, max(0, state.volume)) : 0.7
            onlineLyrics = state.onlineLyrics; lyricsOffsets = state.lyricsOffsets
            hotKeys = state.hotKeys; hotKeysEnabled = state.hotKeysEnabled
            playlists = state.playlists ?? []; preferences = state.preferences ?? PlayerPreferences()
            loudnessRecords = state.loudnessRecords ?? [:]
            for result in state.onlineResults ?? [] {
                onlineInfo[Self.onlineTrackID(for: result)] = result
            }
            lyrics.sources = preferences.lyricSources
            restoreFolderAccess()
            queue.retain(Set(tracks.map(\.id)).union(openedTracks.map(\.id)).union(onlineInfo.keys))
            if let track = currentTrack, FileManager.default.fileExists(atPath: track.url.path) {
                try? player.load(track, at: state.position, autoplay: false, gain: loudnessGain(track))
                showNowPlaying = true
                lyrics.load(track, online: onlineLyrics)
            }
        } catch {
            do {
                let backup = try store.preserveUnreadableState()
                self.error = "曲库记录无法读取，已保留备份：\(backup.lastPathComponent)。音乐文件未受影响。"
            } catch {
                canSave = false
                self.error = "曲库记录无法读取，暂时停止保存以保护原始记录。请检查应用数据目录。"
            }
        }
        player.apply(equalizer)
        player.setVolume(volume)
        player.onEnded = { [weak self] in self?.next(automatic: true) }
        player.onAdvanced = { [weak self] id in
            guard let self, let prepared = self.preparedQueue, prepared.currentID == id else { return }
            self.queue = prepared; self.didStartCurrent(); self.syncUpcoming()
        }
        player.onStateChanged = { [weak self] in
            self?.remote?.update()
            self?.scheduleSave()
        }
        player.onRemoteFailure = { [weak self] id, message in
            self?.handleRemoteFailure(trackID: id, message: message)
        }
        shortcuts.onAction = { [weak self] action in
            switch action { case .playPause: self?.togglePlayback(); case .previous: self?.previous(); case .next: self?.next() }
        }
        registerShortcuts()
        remote = RemoteControl(model: self)
        saveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.isPlaying else { return }
                self.scheduleSave(); self.remote?.update()
            }
        }
        AppDelegate.attach(self)
        cloud.onImport = { [weak self] result in
            guard let self else { throw CancellationError() }
            try await self.importCloudFolder(result)
        }
        configureEnhancements()
    }

    deinit { saveTimer?.invalidate() }

    var currentTrack: Track? { queue.currentID.flatMap(track(for:)) }
    func track(for id: String) -> Track? {
        tracks.first { $0.id == id } ?? openedTracks.first { $0.id == id }
            ?? onlineTracks.first { $0.id == id } ?? onlineInfo[id].map(Self.onlineTrack(from:))
    }
    /// Resolves every library, session-opened and known online track by id.
    var trackLookup: [String: Track] {
        var lookup = Dictionary((tracks + openedTracks + onlineTracks).map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        for (id, result) in onlineInfo where lookup[id] == nil {
            lookup[id] = Self.onlineTrack(from: result)
        }
        return lookup
    }
    var hasPlayableTracks: Bool { !tracks.isEmpty || !openedTracks.isEmpty || !onlineTracks.isEmpty }

    /// The online track that is currently resolving or buffering, if any.
    var onlineBusyID: String? {
        if let id = onlineLoadingID { return id }
        return player.isBuffering ? player.loadedID : nil
    }
    var onlineBusyText: String {
        if onlineLoadingID != nil, let status = onlineStatus { return status }
        if player.isBuffering { return "正在缓冲…" }
        return onlineStatus ?? "正在连接音源…"
    }
    func onlinePlatformLabel(for id: String) -> String? {
        Self.onlinePlatformLabel(original: onlineInfo[id], active: onlineActiveInfo[id])
    }
    static func onlinePlatformLabel(original: OnlineSearchResult?, active: OnlineSearchResult?) -> String? {
        guard let info = active ?? original else { return nil }
        if let original, info.id != original.id {
            return "\(info.platformName) · 换源"
        }
        return info.platformName
    }

    var referencedTrackIDs: Set<String> {
        favorites.union(recentIDs).union(queue.trackIDs).union(playlists.flatMap(\.trackIDs))
    }

    var currentPresetName: String {
        EQPreset.builtIn.first { $0.id == equalizer.presetID }?.name
            ?? customPresets.first { $0.id == equalizer.presetID }?.name ?? "自定义"
    }
    var folderTitle: String? { folders.first { $0.id == selectedFolderID }?.name }
    var visibleTracks: [Track] {
        if page == .online { return onlineTracks }
        var result: [Track]
        if let playlist = selectedPlaylist {
            let lookup = trackLookup
            result = playlist.trackIDs.compactMap { lookup[$0] }
        } else if let selectedFolderID, let folder = folders.first(where: { $0.id == selectedFolderID }) {
            result = tracks.filter { Self.isInside($0.url, folder: folder.url) }
        } else if page == .favorites {
            let lookup = trackLookup
            result = favorites.compactMap { lookup[$0] }
        } else if page == .recent {
            let lookup = trackLookup
            result = recentIDs.compactMap { lookup[$0] }
        } else {
            result = tracks
            if page == .songs, selectedFolderID == nil, selectedPlaylistID == nil {
                let known = Set(tracks.map(\.id))
                result += openedTracks.filter { !known.contains($0.id) }
            }
        }
        if let selectedGroup {
            result = result.filter { page == .albums ? $0.albumID == selectedGroup : $0.artist == selectedGroup }
        }
        if !search.isEmpty { result = result.filter { $0.matches(search) } }
        if page != .recent, selectedPlaylistID == nil {
            let sort = page == .albums && selectedGroup != nil ? albumSort : librarySort
            result = sort.sorted(result)
        }
        return result
    }

    var librarySort: TrackSort { preferences.librarySort ?? .libraryDefault }
    var albumSort: TrackSort { preferences.albumSort ?? .albumDefault }
    func setSort(_ sort: TrackSort, album: Bool) {
        if album { preferences.albumSort = sort } else { preferences.librarySort = sort }
        scheduleSave()
    }

    func navigate(_ page: LibraryPage, folderID: UUID? = nil) {
        showNowPlaying = false
        let wasOnline = self.page == .online && selectedPlaylistID == nil && selectedFolderID == nil
        if wasOnline, page != .online { onlineQuery = search }
        self.page = page; selectedFolderID = folderID; selectedPlaylistID = nil; selectedGroup = nil
        // Returning to online music restores the query (and results) instead
        // of clearing the search box.
        search = page == .online ? onlineQuery : ""
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.title = "添加音乐文件夹"; panel.prompt = "添加到曲库"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importFolders(panel.urls)
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = "打开音乐文件"; panel.prompt = "播放"
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK else { return }
        openFiles(panel.urls)
    }

    /// Handles Finder “打开方式”, Dock drops, and files dropped onto the window.
    /// Folders keep the existing library-import behaviour; individual audio
    /// files become a session queue so they can start playing immediately.
    func open(_ urls: [URL]) {
        var directories: [URL] = [], files: [URL] = [], unsupported: [String] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { directories.append(url) }
            else if LibraryScanner.isSupported(url) { files.append(url) }
            else { unsupported.append(url.lastPathComponent) }
        }
        if !directories.isEmpty { importFolders(directories) }
        if !files.isEmpty { openFiles(files) }
        if files.isEmpty, directories.isEmpty, !unsupported.isEmpty {
            error = "暂不支持这些文件格式：\n" + unsupported.prefix(6).joined(separator: "\n")
                + "\n\n可尝试转换为 FLAC、ALAC、WAV、AIFF、MP3 或 AAC。"
        } else if !unsupported.isEmpty {
            error = "以下文件格式暂不支持：\n" + unsupported.prefix(6).joined(separator: "\n")
        }
    }

    func openFiles(_ urls: [URL]) {
        var seen = Set<String>()
        let unique = urls.filter { seen.insert($0.standardizedFileURL.absoluteString).inserted }
        guard !unique.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            var resolved: [Track] = [], failures: [String] = []
            for url in unique {
                let id = url.standardizedFileURL.absoluteString
                if let library = self.tracks.first(where: { $0.id == id }) { resolved.append(library); continue }
                if let existing = self.openedTracks.first(where: { $0.id == id }) { resolved.append(existing); continue }
                if self.openedScopedURLs[id] == nil, url.startAccessingSecurityScopedResource() {
                    self.openedScopedURLs[id] = url
                }
                do { resolved.append(try await self.scanner.track(at: url, folderID: Self.openedFolderID)) }
                catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            for track in resolved where !self.tracks.contains(where: { $0.id == track.id }) {
                if let index = self.openedTracks.firstIndex(where: { $0.id == track.id }) { self.openedTracks[index] = track }
                else { self.openedTracks.append(track) }
            }
            guard let first = resolved.first else {
                self.error = "无法播放打开的文件。\n\n" + failures.prefix(6).joined(separator: "\n")
                return
            }
            self.queue.start(first.id, in: resolved.map(\.id))
            self.loadCurrent()
            if failures.isEmpty {
                self.notice = resolved.count == 1 ? "已打开「\(first.title)」。" : "已打开 \(resolved.count) 个文件。"
            } else {
                self.notice = "正在播放 \(resolved.count) 个文件。"
                self.error = "有 \(failures.count) 个文件无法读取：\n\n" + failures.prefix(6).joined(separator: "\n")
            }
            self.remote?.update()
        }
    }

    func importFolders(_ urls: [URL], refreshing: Bool = false) {
        guard !isImporting else { notice = "正在扫描音乐，请等待完成。"; return }
        let directories = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        guard !directories.isEmpty else { error = "请拖入或选择音乐文件夹。"; return }
        isImporting = true; importCount = 0
        importTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isImporting = false; self.importTask = nil; self.configureWatcher()
                if self.needsRescan { self.needsRescan = false; self.refreshLibrary() }
            }
            var added = 0, warnings: [String] = []
            for url in directories {
                if Task.isCancelled { break }
                let existingFolder = self.folders.first { $0.url.standardizedFileURL == url.standardizedFileURL }
                if let existingFolder, !refreshing, !self.unavailableFolders.contains(existingFolder.id) { continue }
                let access = url.startAccessingSecurityScopedResource()
                var keptScope = false
                defer { if access && !keptScope { url.stopAccessingSecurityScopedResource() } }
                do {
                    let folder: LibraryFolder
                    let managed = existingFolder?.sourceProvider != nil && self.isManagedCloudURL(url)
                    let bookmark = managed ? nil : try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
                    folder = LibraryFolder(id: existingFolder?.id ?? UUID(), url: url, bookmark: bookmark,
                                           displayName: existingFolder?.displayName, sourceProvider: existingFolder?.sourceProvider)
                    let result = try await self.indexFolder(folder, progressBase: added)
                    if access {
                        if let old = self.scopedURLs.updateValue(url, forKey: folder.id) { old.stopAccessingSecurityScopedResource() }
                        keptScope = true
                    }
                    self.unavailableFolders.remove(folder.id)
                    added += result.added; warnings.append(contentsOf: result.skipped)
                    self.scheduleSave()
                } catch is CancellationError { break }
                catch { warnings.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
            }
            self.notice = refreshing ? "曲库扫描完成，当前共 \(self.tracks.count) 首歌曲。" : "已添加 \(added) 首歌曲。"
            if !warnings.isEmpty {
                self.error = "有 \(warnings.count) 个项目未能读取，其余音乐已保留。\n\n" + warnings.prefix(6).joined(separator: "\n")
            }
            self.remote?.update()
        }
    }

    func cancelImport() { importTask?.cancel() }
    func refreshLibrary() { importFolders(folders.map(\.url), refreshing: true) }

    private func indexFolder(_ folder: LibraryFolder, progressBase: Int = 0) async throws -> (added: Int, skipped: [String]) {
        let previous = tracks
        let result = try await scanner.scan(folder, existing: tracks) { count in
            await MainActor.run { self.importCount = progressBase + count }
        }
        try Task.checkCancellation()
        if folders.contains(where: { $0.id == folder.id }) {
            // Preserve previous entries when a partial scan cannot read every subfolder.
            if result.skipped.isEmpty { tracks.removeAll { $0.folderID == folder.id } }
            else {
                let scanned = Set(result.tracks.map(\.id))
                tracks.removeAll { $0.folderID == folder.id && scanned.contains($0.id) }
            }
        }
        var seen = Set(tracks.map(\.id))
        let fresh = result.tracks.filter { seen.insert($0.id).inserted }
        tracks.append(contentsOf: fresh)
        // A rescan triggered while playing (files being added, renamed, or briefly
        // unreadable) must not drop the current track and stop the music.
        if let id = player.loadedID, !tracks.contains(where: { $0.id == id }),
           let playing = previous.first(where: { $0.id == id }),
           FileManager.default.fileExists(atPath: playing.url.path) {
            tracks.append(playing)
        }
        if let index = folders.firstIndex(where: { $0.id == folder.id }) { folders[index] = folder }
        else { folders.append(folder) }
        queue.retain(Set(tracks.map(\.id)).union(openedTracks.map(\.id)).union(onlineInfo.keys))
        if queue.currentID == nil, let id = player.loadedID, queue.trackIDs.contains(id) {
            queue.restoreCurrent(id)
        }
        syncUpcoming()
        if queue.currentID == nil, player.loadedID != nil { player.stop(); lyrics.clear() }
        return (fresh.count, result.skipped)
    }

    private func importCloudFolder(_ result: CloudImportResult) async throws {
        guard !isImporting else {
            throw NSError(domain: "VSound", code: 1, userInfo: [NSLocalizedDescriptionKey: "曲库正在扫描，请完成后重新导入；完整下载会复用缓存。"])
        }
        guard isManagedCloudURL(result.directory) else { throw CloudError.cacheDamaged }
        isImporting = true; importCount = 0
        defer { isImporting = false }
        let existing = folders.first { $0.url.standardizedFileURL == result.directory.standardizedFileURL }
        let folder = LibraryFolder(id: existing?.id ?? UUID(), url: result.directory,
                                   displayName: result.displayName, sourceProvider: result.provider.rawValue)
        let scan = try await indexFolder(folder)
        notice = "已将 \(result.displayName) 加入曲库。"
        if !scan.skipped.isEmpty { error = scan.skipped.prefix(5).joined(separator: "\n") }
        scheduleSave(); remote?.update()
    }

    private func isManagedCloudURL(_ url: URL) -> Bool {
        Self.isInside(url.resolvingSymlinksInPath(), folder: store.cloudMusicDirectory.resolvingSymlinksInPath())
    }

    func removeFolder(_ folder: LibraryFolder) {
        guard !isImporting else { return }
        folders.removeAll { $0.id == folder.id }
        tracks = tracks.compactMap { track in
            guard let owner = folders.first(where: { Self.isInside(track.url, folder: $0.url) }) else { return nil }
            var copy = track; copy.folderID = owner.id; return copy
        }
        if let url = scopedURLs.removeValue(forKey: folder.id) { url.stopAccessingSecurityScopedResource() }
        unavailableFolders.remove(folder.id)
        queue.retain(Set(tracks.map(\.id)).union(openedTracks.map(\.id)).union(onlineInfo.keys))
        syncUpcoming(); configureWatcher()
        if queue.currentID == nil { player.stop(); lyrics.clear() }
        if selectedFolderID == folder.id { navigate(.songs) }
        notice = "已从曲库移除文件夹，原始音乐文件保持不变。"
        scheduleSave(); remote?.update()
    }

    func play(_ track: Track, in list: [Track]? = nil) {
        if let cleaning = cloud.cleaningDirectory, Self.isInside(track.url, folder: cleaning) { notice = "这份缓存正在清理，请稍后再播放。"; return }
        queue.start(track.id, in: (list ?? visibleTracks).map(\.id))
        loadCurrent()
    }

    private func loadCurrent() {
        guard let track = currentTrack else { return }
        if let result = onlineInfo[track.id] {
            loadOnline(result, track: track)
            return
        }
        cancelOnlineLoad()
        do {
            try player.load(track, gain: loudnessGain(track))
            didStartCurrent(); syncUpcoming()
        } catch { self.error = "无法播放「\(track.title)」：\(error.localizedDescription)\n请确认文件仍在原位置，或重新授权音乐文件夹。" }
    }

    /// Stops an in-flight online resolve so a local track can take over cleanly.
    private func cancelOnlineLoad() {
        onlineLoadTask?.cancel(); onlineLoadTask = nil
        if onlineLoadingID != nil { onlineLoadingID = nil; onlineStatus = nil }
        if !onlineActiveInfo.isEmpty { onlineActiveInfo.removeAll() }
        onlineScriptID = nil
    }

    func togglePlayback() {
        guard onlineLoadingID == nil else { return }
        if player.isPlaying { player.pause() }
        else if player.loadedID != nil {
            do { try player.play() } catch { self.error = error.localizedDescription }
        } else if currentTrack != nil { loadCurrent() }
        else if let first = visibleTracks.first ?? openedTracks.first { play(first) }
    }

    func next(automatic: Bool = false) {
        advance(automatic: automatic)
    }
    /// Advances the queue. Unplayable files are skipped instead of freezing
    /// playback; only a completely exhausted queue pauses.
    private func advance(automatic: Bool) {
        let limit = max(1, min(30, queue.trackIDs.count))
        var skipped: [String] = []
        for _ in 0..<limit {
            guard queue.next(automatic: automatic) != nil else {
                player.pause(); scheduleSave(); remote?.update()
                if !skipped.isEmpty { error = "以下歌曲无法播放，已跳过：\n" + skipped.prefix(6).joined(separator: "\n") }
                return
            }
            guard let track = currentTrack else { skipped.append("未知曲目"); continue }
            if onlineInfo[track.id] != nil {
                loadCurrent()
                return
            }
            cancelOnlineLoad()
            do {
                try player.load(track, gain: loudnessGain(track))
                didStartCurrent(); syncUpcoming()
                if !skipped.isEmpty { notice = "已跳过 \(skipped.count) 首无法播放的歌曲。" }
                return
            } catch {
                skipped.append("\(track.title)：\(error.localizedDescription)")
            }
        }
        player.pause(); scheduleSave(); remote?.update()
        error = "连续 \(skipped.count) 首歌曲都无法播放：\n" + skipped.prefix(6).joined(separator: "\n")
    }

    func previous() {
        if player.position > 3 { seek(0); return }
        if queue.previous() != nil { loadCurrent() }
    }

    func seek(_ seconds: Double) {
        do { try player.seek(to: seconds) } catch { self.error = error.localizedDescription }
        scheduleSave()
    }
    func setVolume(_ value: Float) { volume = value.isFinite ? min(1, max(0, value)) : 0.7; player.setVolume(volume); saveDeviceProfile(); scheduleSave() }
    func toggleFavorite(_ track: Track) {
        if !favorites.insert(track.id).inserted { favorites.remove(track.id) }
        notice = favorites.contains(track.id) ? "已收藏「\(track.title)」。" : "已取消收藏「\(track.title)」。"
        scheduleSave()
    }
    func toggleShuffle() { queue.toggleShuffle(); syncUpcoming(); scheduleSave(); remote?.update() }
    func cycleRepeat() { queue.repeatMode.cycle(); syncUpcoming(); scheduleSave(); remote?.update() }
    func shufflePlay(_ list: [Track]) {
        guard let first = list.randomElement() else { return }
        if !queue.isShuffled { queue.toggleShuffle() }
        play(first, in: list)
    }
    func enqueue(_ track: Track, next: Bool) {
        if next { queue.playNext(track.id) } else { queue.append(track.id) }
        syncUpcoming()
        notice = next ? "已设为下一首播放。" : "已添加到播放队列。"
        scheduleSave()
    }
    func removeFromQueue(_ id: String) { queue.removeUpcoming(id); syncUpcoming(); scheduleSave() }

    func choosePreset(id: String, gains: [Float]) {
        equalizer.presetID = id; equalizer.gains = gains
        equalizer.enabled = id != "flat"
        updateEQ()
    }
    func setBand(_ index: Int, gain: Float) {
        guard equalizer.gains.indices.contains(index) else { return }
        equalizer.gains[index] = gain; equalizer.presetID = "custom"
        updateEQ()
    }
    func updateEQ() { equalizer.normalize(); player.apply(equalizer); saveDeviceProfile(); scheduleSave() }
    func savePreset(_ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let preset = SavedEQPreset(name: String(clean.prefix(30)), gains: equalizer.gains)
        customPresets.append(preset); equalizer.presetID = preset.id; scheduleSave()
    }
    func deletePreset(_ id: String) {
        customPresets.removeAll { $0.id == id }
        if equalizer.presetID == id { equalizer.presetID = "custom" }
        scheduleSave()
    }
    func setOnlineLyrics(_ enabled: Bool) {
        onlineLyrics = enabled
        if let track = currentTrack { lyrics.load(track, online: enabled) }
        scheduleSave()
    }
    func setLyricsOffset(_ value: Double) {
        guard let id = currentTrack?.id else { return }
        lyricsOffsets[id] = min(30, max(-30, value)); scheduleSave()
    }
    var lyricsOffset: Double { currentTrack.flatMap { lyricsOffsets[$0.id] } ?? 0 }

    func registerShortcuts() {
        if hotKeysEnabled { shortcuts.registerAll(hotKeys) } else { shortcuts.unregisterAll() }
    }
    func changeShortcut(_ action: HotKeyAction, binding: HotKeyBinding) {
        let current = hotKeys[action.rawValue] ?? action.defaultBinding
        if current.keyCode == binding.keyCode, current.modifiers == binding.modifiers {
            shortcuts.errors.removeValue(forKey: action.rawValue)
            return
        }
        if shortcuts.register(action, binding: binding) {
            hotKeys[action.rawValue] = binding; scheduleSave()
            if !hotKeysEnabled { shortcuts.unregisterAll() }
        }
    }
    func resetShortcuts() { hotKeys = [:]; registerShortcuts(); scheduleSave() }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            self?.persist()
        }
    }

    func persist(synchronously: Bool = false) {
        guard canSave else { return }
        var state = LibraryState()
        state.tracks = tracks; state.folders = folders; state.favorites = favorites
        state.recentIDs = recentIDs; state.queue = queue; state.position = player.position
        state.volume = volume; state.equalizer = equalizer; state.customPresets = customPresets
        state.onlineLyrics = onlineLyrics; state.lyricsOffsets = lyricsOffsets
        state.hotKeys = hotKeys; state.hotKeysEnabled = hotKeysEnabled
        state.playlists = playlists; state.preferences = preferences; state.loudnessRecords = loudnessRecords
        state.onlineResults = referencedTrackIDs.compactMap { onlineInfo[$0] }.sorted { $0.id < $1.id }
        let store = store
        let snapshot = state
        if synchronously {
            diskQueue.sync { do { try store.save(snapshot) } catch { NSLog("VSound: %@", error.localizedDescription) } }
        } else {
            diskQueue.async { [weak self] in
                do { try store.save(snapshot) }
                catch {
                    let message = error.localizedDescription
                    Task { @MainActor [weak self] in self?.error = "无法保存曲库记录：\(message)" }
                }
            }
        }
    }

    private func restoreFolderAccess() {
        for index in folders.indices {
            if folders[index].sourceProvider != nil, isManagedCloudURL(folders[index].url) {
                if !FileManager.default.isReadableFile(atPath: folders[index].url.path) { unavailableFolders.insert(folders[index].id) }
                continue
            }
            guard let data = folders[index].bookmark else { unavailableFolders.insert(folders[index].id); continue }
            do {
                var stale = false
                let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                if url.startAccessingSecurityScopedResource() { scopedURLs[folders[index].id] = url }
                folders[index].url = url
                if stale { folders[index].bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil) }
                if !FileManager.default.isReadableFile(atPath: url.path) { unavailableFolders.insert(folders[index].id) }
            } catch { unavailableFolders.insert(folders[index].id) }
        }
    }

    static func isInside(_ file: URL, folder: URL) -> Bool {
        file.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    /// Synthetic URL keeps online tracks in the same id space as local ones
    /// without pretending they are files on disk.
    static func onlineTrack(from result: OnlineSearchResult) -> Track {
        let safeID = result.sourceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? result.sourceID
        let url = URL(string: "https://online.vsound.invalid/\(result.platform)/\(safeID)")!
        return Track(url: url, folderID: openedFolderID, title: result.title, artist: result.artist,
                     album: result.album, duration: result.duration)
    }
    static func onlineTrackID(for result: OnlineSearchResult) -> String { onlineTrack(from: result).id }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var model: AppModel?
    private static var pendingOpenURLs: [URL] = []

    static func attach(_ model: AppModel) {
        self.model = model
        let urls = pendingOpenURLs
        pendingOpenURLs = []
        if !urls.isEmpty { Task { @MainActor in model.open(urls) } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { Self.model?.persist(synchronously: true) }

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.receive(urls)
        showMainWindow()
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        Self.receive([URL(fileURLWithPath: filename)])
        showMainWindow()
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    private static func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let model { model.open(urls) }
        else { pendingOpenURLs.append(contentsOf: urls) }
    }

    private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" || $0.title == "维音" }) {
            window.makeKeyAndOrderFront(nil)
        } else if let window = NSApp.windows.first {
            window.makeKeyAndOrderFront(nil)
        }
    }
}
