import Foundation
import MusicCore

private let onlineSourcesDefaultsKey = "vsound.online.sources"

extension AppModel {
    func searchOnline() {
        guard page == .online else { return }
        let raw = search
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        onlineQuery = raw
        guard !query.isEmpty else {
            onlineSearchTask?.cancel(); onlineSearchTask = nil
            onlineSearchGeneration += 1
            onlineResultQuery = nil
            replaceOnlineResults(with: [])
            onlineSearching = false; onlineStatus = nil
            return
        }
        // Returning to the online page with the same query keeps the results
        // that are already on screen instead of searching again.
        if query == onlineResultQuery { return }
        onlineSearchTask?.cancel()
        onlineSearchGeneration += 1
        let generation = onlineSearchGeneration
        onlineResultQuery = query
        onlineTracks = []; onlineResults = []
        onlineSearching = true
        onlineStatus = "正在搜索网易云、QQ音乐、酷我、酷狗…"
        onlineSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let results = await OnlineMusicSearchClient().search(query)
            guard let self, !Task.isCancelled, self.onlineSearchGeneration == generation else { return }
            self.replaceOnlineResults(with: results)
            self.onlineSearching = false
            self.onlineStatus = results.isEmpty ? "没有找到在线歌曲。" : nil
        }
    }

    private func replaceOnlineResults(with results: [OnlineSearchResult]) {
        let tracks = results.map(Self.onlineTrack(from:))
        let referenced = referencedTrackIDs
        var info = onlineInfo.filter { referenced.contains($0.key) }
        for (track, result) in zip(tracks, results) { info[track.id] = result }
        onlineInfo = info
        onlineTracks = tracks
        onlineResults = results
    }

    static func platformSummary(_ results: [OnlineSearchResult]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for result in results {
            if counts[result.platformName] == nil { order.append(result.platformName) }
            counts[result.platformName, default: 0] += 1
        }
        return order.map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: " · ")
    }

    /// Resolves an online track and keeps `onlineLoadingID` set until AVPlayer
    /// is actually ready. When a platform cannot resolve or stream the song,
    /// the same song is looked up on other platforms and switched to
    /// automatically instead of failing silently.
    func loadOnline(_ result: OnlineSearchResult, track: Track,
                    retrying failed: (result: OnlineSearchResult, scriptID: String)? = nil) {
        guard onlineLoadingID != track.id else { return }
        onlineLoadTask?.cancel()
        player.stop()
        if failed == nil { onlineRetryCount = 0 }
        onlineScriptID = nil
        let scripts = onlineSources.filter(\.enabled)
        guard !scripts.isEmpty else {
            onlineLoadTask = nil; onlineLoadingID = nil; onlineStatus = nil
            onlineActiveInfo.removeAll()
            error = "请先在「设置 → 在线音源」中启用音源。"
            return
        }
        onlineLoadingID = track.id
        onlineActiveInfo = [track.id: failed?.result ?? result]
        onlineStatus = "正在连接音源…"
        onlineLoadTask = Task { [weak self] in
            guard let self else { return }
            var failures: [String] = []
            var tried = Set<String>()
            var queue: [OnlineSearchResult] = [result]
            if let failed, failed.result.id != result.id { queue.insert(failed.result, at: 0) }
            var index = 0
            var lookedForAlternatives = false
            while true {
                guard !Task.isCancelled, self.queue.currentID == track.id else { return }
                if index >= queue.count {
                    if lookedForAlternatives { break }
                    lookedForAlternatives = true
                    self.onlineStatus = "\(result.platformName) 暂不可用，正在寻找其他音源…"
                    let alternatives = await self.alternativeOnlineResults(for: result, excluding: tried)
                    guard !Task.isCancelled, self.queue.currentID == track.id else { return }
                    queue.append(contentsOf: alternatives)
                    if index >= queue.count { break }
                    continue
                }
                let candidate = queue[index]; index += 1
                guard tried.insert(candidate.id).inserted else { continue }
                self.onlineActiveInfo[track.id] = candidate
                if candidate.id != result.id {
                    self.onlineStatus = "正在尝试 \(candidate.platformName) 音源…"
                }
                do {
                    let available = candidate.id == failed?.result.id ? scripts.filter { $0.id != failed?.scriptID } : scripts
                    let script = try await Self.firstPlayableSource(in: available) { script in
                        let url = try await self.resolveOnlineURL(candidate, using: script)
                        try Task.checkCancellation()
                        guard self.queue.currentID == track.id else { throw CancellationError() }
                        self.onlineStatus = "正在连接 \(candidate.platformName) 音频流…"
                        do {
                            try await self.player.loadRemoteAndWait(track, from: url)
                        } catch {
                            try Task.checkCancellation()
                            guard self.queue.currentID == track.id else { throw CancellationError() }
                            self.player.stop()
                            throw error
                        }
                    }
                    guard !Task.isCancelled, self.queue.currentID == track.id else { return }
                    self.onlineScriptID = script.id
                    self.onlineLoadingID = nil
                    self.onlineStatus = nil
                    if candidate.id != result.id {
                        self.notice = "「\(result.title)」的\(result.platformName)音源无法播放，已自动切换到\(candidate.platformName)。"
                    }
                    self.didStartCurrent(); self.syncUpcoming()
                    return
                } catch is CancellationError {
                    return
                } catch {
                    failures.append("\(candidate.platformName)：\(error.localizedDescription)")
                }
            }
            guard !Task.isCancelled, self.queue.currentID == track.id else { return }
            self.onlineLoadingID = nil
            self.onlineStatus = nil
            self.onlineActiveInfo.removeValue(forKey: track.id)
            let detail = failures.prefix(3).joined(separator: "\n")
            self.error = "在线音源无法播放「\(result.title)」" + (detail.isEmpty ? "。" : "：\n\(detail)")
            self.player.stop()
        }
    }

    /// Retries the current track with another source after a stream that had
    /// already started fails underneath AVPlayer.
    func handleRemoteFailure(trackID: String, message: String) {
        guard onlineLoadingID != trackID, let track = currentTrack, track.id == trackID,
              let original = onlineInfo[trackID], let scriptID = onlineScriptID else { return }
        // A stream can report ready and then fail again before making progress.
        guard onlineRetryCount < 2 else {
            onlineScriptID = nil
            onlineActiveInfo.removeValue(forKey: trackID)
            error = "在线播放中断：\(message)"
            player.stop()
            return
        }
        onlineRetryCount += 1
        let failed = onlineActiveInfo[trackID] ?? original
        loadOnline(original, track: track, retrying: (failed, scriptID))
    }

    static func firstPlayableSource(in scripts: [OnlineSourceScript],
                                    attempt: (OnlineSourceScript) async throws -> Void) async throws -> OnlineSourceScript {
        var lastError: Error = OnlineSourceError.noHandler
        for script in scripts {
            try Task.checkCancellation()
            do {
                try await attempt(script)
                try Task.checkCancellation()
                return script
            } catch is CancellationError {
                throw CancellationError()
            } catch OnlineSourceError.noHandler {
                continue
            } catch {
                lastError = error
            }
        }
        try Task.checkCancellation()
        throw lastError
    }

    private func resolveOnlineURL(_ result: OnlineSearchResult, using script: OnlineSourceScript) async throws -> URL {
        let runtime = onlineRuntimes[script.id] ?? LXSourceRuntime(script: script)
        onlineRuntimes[script.id] = runtime
        if await runtime.sourceIDs.isEmpty {
            try Task.checkCancellation()
            onlineStatus = "正在加载音源脚本…"
            try await runtime.load()
        }
        guard await runtime.sourceIDs.contains(result.platform) else { throw OnlineSourceError.noHandler }
        let name = await runtime.name
        try Task.checkCancellation()
        onlineStatus = "正在通过 \(name) 解析 \(result.platformName)…"
        return try await runtime.resolve(platform: result.platform, musicInfo: result.musicInfo)
    }

    private func alternativeOnlineResults(for result: OnlineSearchResult, excluding tried: Set<String>) async -> [OnlineSearchResult] {
        var pool = Array(onlineInfo.values)
        var ranked = OnlineSourceFallback.rankAlternatives(in: pool, for: result, excluding: tried)
        if !ranked.isEmpty { return Array(ranked.prefix(5)) }
        let client = OnlineMusicSearchClient()
        for query in OnlineSourceFallback.searchQueries(for: result) {
            if Task.isCancelled { break }
            let found = await client.search(query)
            if Task.isCancelled { break }
            pool.append(contentsOf: found)
            ranked = OnlineSourceFallback.rankAlternatives(in: pool, for: result, excluding: tried)
            if !ranked.isEmpty { break }
        }
        return Array(ranked.prefix(5))
    }

    func cancelOnlineLoading() {
        onlineLoadTask?.cancel(); onlineLoadTask = nil
        guard onlineLoadingID != nil || player.isBuffering else { return }
        onlineLoadingID = nil
        onlineStatus = nil
        onlineActiveInfo.removeAll(); onlineScriptID = nil
        player.stop()
        notice = "已取消获取音频地址。"
    }

    func addOnlineSource(_ rawURL: String) {
        let source = OnlineSourceScript(urlString: rawURL)
        guard source.url != nil else { error = OnlineSourceError.invalidScriptURL.localizedDescription; return }
        guard !onlineSources.contains(where: { $0.urlString == source.urlString }) else { notice = "这个音源已经添加。"; return }
        onlineSources.append(source); onlineRuntimes.removeValue(forKey: source.id); saveOnlineSources()
        notice = "已添加在线音源。"
    }

    func removeOnlineSource(_ source: OnlineSourceScript) {
        onlineSources.removeAll { $0.id == source.id }; onlineRuntimes.removeValue(forKey: source.id); saveOnlineSources()
    }

    func toggleOnlineSource(_ source: OnlineSourceScript) {
        guard let index = onlineSources.firstIndex(where: { $0.id == source.id }) else { return }
        onlineSources[index].enabled.toggle(); saveOnlineSources()
    }

    static func loadOnlineSources(from defaults: UserDefaults = .standard) -> [OnlineSourceScript] {
        guard let data = defaults.data(forKey: onlineSourcesDefaultsKey),
              let saved = try? JSONDecoder().decode([OnlineSourceScript].self, from: data) else { return OnlineSourceScript.defaults }
        return saved
    }

    private func saveOnlineSources() {
        if let data = try? JSONEncoder().encode(onlineSources) { UserDefaults.standard.set(data, forKey: onlineSourcesDefaultsKey) }
    }
}
