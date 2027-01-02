import Foundation
@preconcurrency import JavaScriptCore

public struct OnlineSourceScript: Codable, Equatable, Identifiable, Sendable {
    static let byteLimit = 2 * 1024 * 1024
    public var urlString: String
    public var enabled: Bool
    public var id: String { urlString }

    public init(urlString: String, enabled: Bool = true) {
        self.urlString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        self.enabled = enabled
    }

    public var url: URL? {
        guard let url = URL(string: urlString), url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    public static let defaults = [
        OnlineSourceScript(urlString: "https://gcore.jsdelivr.net/gh/liuyunss/LX-source@master/juhe.js"),
        OnlineSourceScript(urlString: "https://raw.githubusercontent.com/Lingeng27/lx-music-1010-source/main/1010.js"),
        OnlineSourceScript(urlString: "https://raw.githubusercontent.com/dialen2/lx-music-source/main/lx-source.js")
    ]
}

private extension URLSession {
    // Only scripts and metadata pass through this limit. AVPlayer streams audio separately.
    func onlineData(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await bytes(for: request)
        let limit = OnlineSourceScript.byteLimit
        guard let http = response as? HTTPURLResponse, response.expectedContentLength <= limit else {
            bytes.task.cancel()
            throw OnlineSourceError.requestFailed
        }
        var data = Data(capacity: max(0, Int(response.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < limit else {
                bytes.task.cancel()
                throw OnlineSourceError.requestFailed
            }
            data.append(byte)
        }
        return (data, http)
    }
}

public enum OnlineSourceError: LocalizedError {
    case invalidScriptURL
    case downloadFailed
    case scriptFailed(String)
    case noHandler
    case invalidURL
    case requestFailed

    public var errorDescription: String? {
        switch self {
        case .invalidScriptURL: "音源链接必须是 HTTPS 地址。"
        case .downloadFailed: "音源脚本下载失败。"
        case .scriptFailed(let message): "音源脚本无法加载：\(message)"
        case .noHandler: "音源没有提供歌曲直链接口。"
        case .invalidURL: "音源返回了无效的音频地址。"
        case .requestFailed: "音源接口请求失败。"
        }
    }
}

/// JavaScriptCore invokes its host callbacks synchronously on the calling executor.
@globalActor public actor LXScriptActor {
    public static let shared = LXScriptActor()
}

@LXScriptActor public final class LXSourceRuntime {
    public let script: OnlineSourceScript
    public private(set) var name: String
    public private(set) var sourceIDs: Set<String> = []

    private let session: URLSession
    private var context: JSContext?
    private var handlers: [String: JSValue] = [:]
    private var timers: [Int: Task<Void, Never>] = [:]
    private var calls: [UUID: CheckedContinuation<String, Error>] = [:]
    private var nextTimerID = 1

    public nonisolated init(script: OnlineSourceScript, session: URLSession = .shared) {
        self.script = script
        self.session = session
        name = script.url?.lastPathComponent ?? "未命名音源"
    }

    deinit { timers.values.forEach { $0.cancel() } }

    public func load() async throws {
        if context != nil { return }
        guard let url = script.url else { throw OnlineSourceError.invalidScriptURL }
        let (data, http) = try await session.onlineData(for: URLRequest(url: url))
        try Task.checkCancellation()
        if context != nil { return }
        guard (200..<300).contains(http.statusCode), http.url?.scheme?.lowercased() == "https",
              let source = String(data: data, encoding: .utf8), !source.isEmpty else {
            throw OnlineSourceError.downloadFailed
        }

        try load(source: source)
    }

    public func load(source: String) throws {
        guard !source.isEmpty, source.utf8.count <= OnlineSourceScript.byteLimit, let context = JSContext() else {
            throw OnlineSourceError.downloadFailed
        }
        timers.values.forEach { $0.cancel() }
        timers.removeAll()
        handlers.removeAll()
        sourceIDs.removeAll()
        self.context = context
        var loaded = false
        defer {
            if !loaded {
                timers.values.forEach { $0.cancel() }
                timers.removeAll()
                handlers.removeAll()
                sourceIDs.removeAll()
                self.context = nil
            }
        }
        installHost(in: context)
        #if os(iOS)
        context.evaluateScript("globalThis.lx.env = 'mobile'")
        #endif
        context.evaluateScript(source)
        if let exception = context.exception {
            throw OnlineSourceError.scriptFailed(exception.toString() ?? "JavaScript exception")
        }
        guard handlers["request"] != nil else { throw OnlineSourceError.noHandler }
        loaded = true
        if let meta = context.objectForKeyedSubscript("__vsound_meta")?.toObject() as? [String: Any],
           let value = meta["name"] as? String, !value.isEmpty { name = value }
    }

    public func resolve(platform: String, musicInfo: [String: Any], quality: String = "320k") async throws -> URL {
        if context == nil { try await load() }
        guard sourceIDs.contains(platform), let handler = handlers["request"], let context else {
            throw OnlineSourceError.noHandler
        }
        let payload: [String: Any] = [
            "source": platform,
            "action": "musicUrl",
            "info": ["musicInfo": musicInfo, "type": quality]
        ]
        let string = try await call(handler: handler, payload: payload, context: context)
        guard let url = URL(string: string), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else {
            throw OnlineSourceError.invalidURL
        }
        return url
    }

    private func installHost(in context: JSContext) {
        let on: @convention(block) (String, JSValue) -> Void = { [weak self] event, handler in
            self?.handlers[event] = handler
        }
        let send: @convention(block) (String, JSValue) -> Void = { [weak self] event, payload in
            guard let self else { return }
            if event == "inited", let object = payload.toObject() as? [String: Any] {
                if let meta = object["meta"] as? [String: Any], let value = meta["name"] as? String, !value.isEmpty { self.name = value }
                if let sources = object["sources"] as? [String: Any] { self.sourceIDs = Set(sources.keys) }
            }
        }
        let request: @convention(block) (String, JSValue, JSValue) -> Void = { [weak self] url, options, callback in
            guard let self else { return }
            self.request(url: url, options: options, callback: callback)
        }
        let setTimeout: @convention(block) (JSValue, Double) -> Int = { [weak self] callback, delay in
            self?.schedule(callback: callback, delay: delay, repeats: false) ?? 0
        }
        let setInterval: @convention(block) (JSValue, Double) -> Int = { [weak self] callback, delay in
            self?.schedule(callback: callback, delay: delay, repeats: true) ?? 0
        }
        let clearTimer: @convention(block) (Int) -> Void = { [weak self] id in
            self?.timers.removeValue(forKey: id)?.cancel()
        }
        let log: @convention(block) (JSValue) -> Void = { _ in }

        context.setObject(on, forKeyedSubscript: "__vsound_on" as NSString)
        context.setObject(send, forKeyedSubscript: "__vsound_send" as NSString)
        context.setObject(request, forKeyedSubscript: "__vsound_request" as NSString)
        context.setObject(setTimeout, forKeyedSubscript: "__vsound_setTimeout" as NSString)
        context.setObject(setInterval, forKeyedSubscript: "__vsound_setInterval" as NSString)
        context.setObject(clearTimer, forKeyedSubscript: "__vsound_clearTimer" as NSString)
        context.setObject(["log": log, "info": log, "warn": log, "error": log, "debug": log], forKeyedSubscript: "__vsound_console" as NSString)
        context.evaluateScript("""
        globalThis.__vsound_meta = {};
        globalThis.console = globalThis.__vsound_console;
        globalThis.setTimeout = globalThis.__vsound_setTimeout;
        globalThis.setInterval = globalThis.__vsound_setInterval;
        globalThis.clearTimeout = globalThis.__vsound_clearTimer;
        globalThis.clearInterval = globalThis.__vsound_clearTimer;
        globalThis.lx = {
          EVENT_NAMES: { request: 'request', inited: 'inited' },
          on: function(name, handler) { return globalThis.__vsound_on(name, handler); },
          send: function(name, payload) {
            if (name === 'inited' && payload && payload.meta) globalThis.__vsound_meta = payload.meta;
            return globalThis.__vsound_send(name, payload);
          },
          request: globalThis.__vsound_request
        };
        globalThis.__vsound_call = function(handler, payload, resolve, reject) {
          try { Promise.resolve(handler(payload)).then(resolve, reject); }
          catch (error) { reject(error); }
        };
        """)
    }

    private func schedule(callback: JSValue, delay: Double, repeats: Bool) -> Int {
        let id = nextTimerID; nextTimerID += 1
        let delay = delay.isFinite ? max(0.01, min(86_400, delay / 1000)) : 0.01
        timers[id] = Task { [weak self] in
            repeat {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.timers[id] != nil else { return }
                callback.call(withArguments: [])
            } while repeats && !Task.isCancelled
            self?.timers.removeValue(forKey: id)
        }
        return id
    }

    private func request(url: String, options: JSValue, callback: JSValue) {
        guard let context else { return }
        guard let target = URL(string: url), ["https", "http"].contains(target.scheme?.lowercased() ?? ""), target.host != nil else {
            let null = JSValue(nullIn: context)!
            callback.call(withArguments: [JSValue(object: "Invalid URL", in: context) as Any, null as Any])
            return
        }
        #if os(iOS)
        guard target.scheme?.lowercased() == "https", target.user == nil, target.password == nil else {
            callback.call(withArguments: ["HTTPS required", NSNull()]); return
        }
        #endif
        var request = URLRequest(url: target, timeoutInterval: 20)
        if let values = options.toObject() as? [String: Any] {
            request.httpMethod = values["method"] as? String ?? "GET"
            if let headers = values["headers"] as? [String: String] {
                for (key, value) in headers where key.utf8.count < 128 && value.utf8.count < 4096 { request.setValue(value, forHTTPHeaderField: key) }
            }
            if let body = values["body"] as? String { request.httpBody = Data(body.utf8) }
            if let timeout = values["timeout"] as? Double, timeout > 0 { request.timeoutInterval = min(60, timeout / 1000) }
        }
        Task { [weak self, session] in
            do {
                let (data, http) = try await session.onlineData(for: request)
                guard self?.context === context else { return }
                let body: Any = (try? JSONSerialization.jsonObject(with: data)) ?? String(decoding: data, as: UTF8.self)
                var headers: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    headers[String(describing: key).lowercased()] = String(describing: value)
                }
                let result: [String: Any] = ["statusCode": http.statusCode, "headers": headers, "body": body]
                callback.call(withArguments: [NSNull(), result, body])
            } catch {
                guard self?.context === context else { return }
                callback.call(withArguments: [error.localizedDescription, NSNull(), NSNull()])
            }
        }
    }

    private func call(handler: JSValue, payload: [String: Any], context: JSContext) async throws -> String {
        let id = UUID()
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(22)) } catch { return }
            self?.fail(id, error: OnlineSourceError.requestFailed)
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                calls[id] = continuation
                let success: @convention(block) (JSValue) -> Void = { [weak self] value in
                    self?.calls.removeValue(forKey: id)?.resume(returning: value.toString() ?? "")
                }
                let failure: @convention(block) (JSValue) -> Void = { [weak self] value in
                    self?.fail(id, error: OnlineSourceError.scriptFailed(value.toString() ?? "request failed"))
                }
                context.objectForKeyedSubscript("__vsound_call")?.call(withArguments: [handler, payload, success, failure])
            }
        } onCancel: {
            Task { await self.fail(id, error: CancellationError()) }
        }
    }

    private func fail(_ id: UUID, error: Error) {
        calls.removeValue(forKey: id)?.resume(throwing: error)
    }
}

public struct OnlineSearchResult: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var platform: String
    public var platformName: String
    public var sourceID: String
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double
    public var id: String { "\(platform):\(sourceID)" }

    public init(platform: String, platformName: String, sourceID: String, title: String, artist: String,
                album: String = "未知专辑", duration: Double = 0) {
        self.platform = platform; self.platformName = platformName
        self.sourceID = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = Self.clean(title)
        self.artist = Self.clean(artist, fallback: "未知歌手")
        self.album = Self.clean(album, fallback: "未知专辑")
        self.duration = duration.isFinite ? max(0, duration) : 0
    }

    private static func clean(_ text: String, fallback: String = "") -> String {
        let value = MusicFormatting.decodeEntities(text.replacingOccurrences(of: #"\u0026"#, with: "&")
            .replacingOccurrences(of: #"\&"#, with: "&")
            .replacingOccurrences(of: "<em>", with: "").replacingOccurrences(of: "</em>", with: ""))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == "null" ? fallback : value
    }

    public var musicInfo: [String: Any] {
        var info: [String: Any] = ["id": sourceID, "songmid": sourceID, "name": title, "title": title,
                                   "songName": title, "artist": artist, "singer": artist, "album": album,
                                   "duration": duration, "interval": MusicFormatting.time(duration)]
        switch platform {
        case "tx": info["mid"] = sourceID
        case "kg": info["hash"] = sourceID; info["FileHash"] = sourceID
        case "kw": info["rid"] = sourceID; info["musicId"] = sourceID
        default: info["songId"] = sourceID
        }
        return info
    }
}

public actor OnlineMusicSearchClient {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func search(_ query: String) async -> [OnlineSearchResult] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return await withTaskGroup(of: [OnlineSearchResult].self, returning: [OnlineSearchResult].self) { group in
            for platform in ["wy", "tx", "kw", "kg"] { group.addTask { await self.search(platform: platform, query: query) } }
            var result: [OnlineSearchResult] = []
            for await values in group { result += values }
            var seen = Set<String>()
            return result.filter {
                !$0.sourceID.isEmpty && $0.sourceID != "null" && !$0.title.isEmpty && seen.insert($0.id).inserted
            }.sorted { ($0.platformName, $0.title, $0.artist) < ($1.platformName, $1.title, $1.artist) }
        }
    }

    private func search(platform: String, query: String) async -> [OnlineSearchResult] {
        guard let url = makeURL(platform: platform, query: query) else { return [] }
        do {
            let (data, response) = try await session.onlineData(for: URLRequest(url: url, timeoutInterval: 9))
            guard response.statusCode == 200,
                  let object = try JSONSerialization.jsonObject(with: data, options: platform == "kw" ? [.json5Allowed] : []) as? [String: Any] else { return [] }
            return parse(platform: platform, object: object)
        } catch { return [] }
    }

    private func makeURL(platform: String, query: String) -> URL? {
        var components: URLComponents?
        switch platform {
        case "wy": components = URLComponents(string: "https://music.163.com/api/cloudsearch/pc")
        case "tx": components = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp")
        case "kw": components = URLComponents(string: "https://search.kuwo.cn/r.s")
        case "kg": components = URLComponents(string: "https://songsearch.kugou.com/song_search_v2")
        default: return nil
        }
        if platform == "wy" { components?.queryItems = [.init(name: "s", value: query), .init(name: "type", value: "1"), .init(name: "offset", value: "0"), .init(name: "limit", value: "12")] }
        if platform == "tx" { components?.queryItems = [.init(name: "format", value: "json"), .init(name: "p", value: "1"), .init(name: "n", value: "12"), .init(name: "w", value: query)] }
        if platform == "kw" { components?.queryItems = [.init(name: "client", value: "kt"), .init(name: "all", value: query), .init(name: "pn", value: "0"), .init(name: "rn", value: "12"), .init(name: "ft", value: "music"), .init(name: "itemset", value: "web_2013"), .init(name: "rformat", value: "json"), .init(name: "encoding", value: "utf8")] }
        if platform == "kg" { components?.queryItems = [.init(name: "keyword", value: query), .init(name: "page", value: "1"), .init(name: "pagesize", value: "12")] }
        return components?.url
    }

    private func parse(platform: String, object: [String: Any]) -> [OnlineSearchResult] {
        switch platform {
        case "wy":
            let songs = ((object["result"] as? [String: Any])?["songs"] as? [[String: Any]]) ?? []
            return songs.compactMap { song in
                guard let id = (song["id"] as? NSNumber)?.stringValue ?? (song["id"] as? String),
                      let title = song["name"] as? String else { return nil }
                let artists = (song["ar"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ") ?? "未知歌手"
                let album = (song["al"] as? [String: Any])?["name"] as? String ?? "未知专辑"
                return OnlineSearchResult(platform: "wy", platformName: "网易云", sourceID: id, title: title, artist: artists, album: album, duration: (song["dt"] as? Double ?? 0) / 1000)
            }
        case "tx":
            let songs = (((object["data"] as? [String: Any])?["song"] as? [String: Any])?["list"] as? [[String: Any]]) ?? []
            return songs.compactMap { song in
                guard let id = song["songmid"] as? String, let title = song["songname"] as? String else { return nil }
                let artists = (song["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ") ?? "未知歌手"
                return OnlineSearchResult(platform: "tx", platformName: "QQ音乐", sourceID: id, title: title, artist: artists, album: song["albumname"] as? String ?? "未知专辑", duration: Double(song["interval"] as? Int ?? 0))
            }
        case "kw":
            let songs = object["abslist"] as? [[String: Any]] ?? []
            return songs.compactMap { song in
                guard let rawID = song["MUSICRID"] as? String, let title = (song["NAME"] as? String) ?? (song["SONGNAME"] as? String) else { return nil }
                let id = rawID.replacingOccurrences(of: "MUSIC_", with: "")
                let duration = song["DURATION"] as? Double ?? Double(song["DURATION"] as? String ?? "") ?? 0
                return OnlineSearchResult(platform: "kw", platformName: "酷我", sourceID: id, title: title, artist: song["ARTIST"] as? String ?? "未知歌手", album: song["ALBUM"] as? String ?? "未知专辑", duration: duration)
            }
        case "kg":
            let songs = (((object["data"] as? [String: Any])?["lists"] as? [[String: Any]]) ?? [])
            return songs.compactMap { song in
                guard let id = (song["FileHash"] as? String) ?? (song["Hash"] as? String), let title = song["SongName"] as? String else { return nil }
                return OnlineSearchResult(platform: "kg", platformName: "酷狗", sourceID: id, title: title, artist: song["SingerName"] as? String ?? "未知歌手", album: song["AlbumName"] as? String ?? "未知专辑", duration: Double(song["Duration"] as? Int ?? 0))
            }
        default: return []
        }
    }
}

/// Ranks other-platform search results that are very likely the same song so
/// playback can fall back automatically when a source cannot resolve or stream.
public enum OnlineSourceFallback {
    public static func matchKey(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        let scalars = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Title without bracketed version notes such as “(Live版)” or “（DJ版）”.
    public static func baseTitleKey(_ text: String) -> String {
        var stripped = ""
        var depth = 0
        for character in text {
            if "([（【{".contains(character) { depth += 1; continue }
            if ")]）】}".contains(character) { if depth > 0 { depth -= 1 }; continue }
            if depth == 0 { stripped.append(character) }
        }
        return matchKey(stripped)
    }

    public static func primaryArtist(_ artist: String) -> String {
        let separators = CharacterSet(charactersIn: ",，/、&;；")
        let first = artist.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return first ?? artist.trimmingCharacters(in: .whitespaces)
    }

    public static func searchQueries(for original: OnlineSearchResult) -> [String] {
        let title = original.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return [] }
        let artist = primaryArtist(original.artist)
        var queries: [String] = []
        if !artist.isEmpty, artist != "未知歌手", artist != title { queries.append("\(title) \(artist)") }
        if !queries.contains(title) { queries.append(title) }
        return queries
    }

    public static func rankAlternatives(in pool: [OnlineSearchResult], for original: OnlineSearchResult,
                                        excluding excluded: Set<String> = []) -> [OnlineSearchResult] {
        let targetFull = matchKey(original.title)
        let targetBase = baseTitleKey(original.title)
        let targetArtist = matchKey(original.artist)
        guard !targetFull.isEmpty else { return [] }
        var seen = excluded
        seen.insert(original.id)
        var ranked: [(score: Int, diff: Double, order: String, result: OnlineSearchResult)] = []
        for item in pool where !seen.contains(item.id) {
            let full = matchKey(item.title)
            let base = baseTitleKey(item.title)
            let artist = matchKey(item.artist)
            let sameArtist = !artist.isEmpty && !targetArtist.isEmpty
                && (artist == targetArtist || artist.contains(targetArtist) || targetArtist.contains(artist))
            let tier: Int
            if full == targetFull { tier = sameArtist ? 0 : 1 }
            else if !base.isEmpty, base == targetBase { tier = sameArtist ? 2 : 3 }
            else { continue }
            let diff = original.duration > 0 && item.duration > 0 ? abs(original.duration - item.duration) : 0
            let samePlatform = item.platform == original.platform ? 1 : 0
            let score = tier * 10 + samePlatform * 2 + (diff > 20 ? 1 : 0)
            ranked.append((score, diff, "\(item.platformName)\u{0}\(item.title)\u{0}\(item.artist)", item))
            seen.insert(item.id)
        }
        return ranked.sorted {
            if $0.score != $1.score { return $0.score < $1.score }
            if $0.diff != $1.diff { return $0.diff < $1.diff }
            return $0.order < $1.order
        }.map(\.result)
    }
}
