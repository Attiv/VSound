import SwiftUI
import UniformTypeIdentifiers

extension OnlineSearchResult {
    var song: MobileSong {
        MobileSong(id: id, name: platformName, title: title, artist: artist, album: album,
                   duration: duration, artwork: nil, fileSize: 0)
    }
}

struct MobileSource: Codable, Identifiable, Sendable {
    var script: OnlineSourceScript
    var code: String?
    var id: String { script.id }
    var title: String { script.url?.lastPathComponent ?? script.urlString }
    static let defaults = [
        MobileSource(script: OnlineSourceScript(urlString: "https://raw.githubusercontent.com/Lingeng27/lx-music-1010-source/main/1010-mobile.js")),
        MobileSource(script: OnlineSourceScript.defaults[0]),
        MobileSource(script: OnlineSourceScript.defaults[2])
    ]

    func resolve(_ result: OnlineSearchResult) async throws -> URL {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let runtime = LXSourceRuntime(script: script, session: session)
        if let code { try await runtime.load(source: code) }
        let url = try await runtime.resolve(platform: result.platform, musicInfo: result.musicInfo)
        try Task.checkCancellation()
        guard url.scheme?.lowercased() == "https" else { throw OnlineSourceError.invalidURL }
        return url
    }
}

@MainActor final class MobileSources: ObservableObject {
    @Published private(set) var items: [MobileSource]
    private let file: URL

    init(root: URL) {
        file = root.appendingPathComponent("sources.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([MobileSource].self, from: data) {
            items = saved
        } else {
            items = MobileSource.defaults
        }
    }

    func save(_ next: [MobileSource]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        items = next
    }

    func add(_ source: MobileSource) throws {
        guard source.code != nil || source.script.url != nil else { throw OnlineSourceError.invalidScriptURL }
        guard !items.contains(where: { $0.id == source.id }) else { throw OnlineSourceError.scriptFailed("音源已存在") }
        try save([source] + items)
    }
}

struct MobileOnlineView: View {
    @ObservedObject var player: MobilePlayer
    @State private var query = ""
    @State private var submitted = ""
    @State private var results: [OnlineSearchResult] = []
    @State private var searching = false
    @State private var settings = false
    @State private var request: Task<Void, Never>?

    var body: some View {
        List {
            if searching {
                ProgressView("正在搜索…")
            } else if results.isEmpty {
                Section {
                    Text(submitted.isEmpty ? "输入歌名或歌手，按键盘上的搜索键。" : "没有找到歌曲，请检查网络或换个关键词。")
                    if !submitted.isEmpty { Button("重新搜索", action: search) }
                } footer: {
                    Text("搜索会将关键词发送到音乐平台。播放时按顺序尝试已启用的音源。")
                }
            } else {
                Section("搜索结果 · \(results.count)") {
                    ForEach(results) { result in
                        Button {
                            player.startOnline(result, in: results)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(result.title).lineLimit(2).foregroundStyle(.primary)
                                    Text(result.artist + " · " + result.platformName).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if player.current?.id == result.id {
                                    if player.buffering { ProgressView() }
                                    else { Image(systemName: player.playing ? "speaker.wave.2.fill" : "pause.fill").foregroundStyle(.tint) }
                                } else {
                                    Text(MusicFormatting.time(result.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(!player.loaded)
                    }
                }
            }
        }
        .navigationTitle("在线音乐")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索歌名或歌手")
        .onSubmit(of: .search, search)
        .onChange(of: query) { value in
            if value.trimmingCharacters(in: .whitespacesAndNewlines) != submitted {
                request?.cancel(); searching = false; results = []; submitted = ""
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("音源") { settings = true }.frame(minWidth: 44, minHeight: 44)
            }
        }
        .sheet(isPresented: $settings) { SourceSettings(sources: player.sources) }
    }

    private func search() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        request?.cancel()
        submitted = term; searching = true
        request = Task {
            let found = await OnlineMusicSearchClient().search(term)
            guard !Task.isCancelled else { return }
            results = found; searching = false
        }
    }
}

private struct SourceSettings: View {
    @ObservedObject var sources: MobileSources
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var importing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("HTTPS 音源链接", text: $link).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("添加链接") {
                        perform { try sources.add(MobileSource(script: OnlineSourceScript(urlString: link))); link = "" }
                    }.disabled(link.isEmpty)
                    Button("导入 JS 文件") { importing = true }
                } footer: {
                    Text("仅导入可信脚本。播放时脚本将获取歌曲信息并访问网络。新音源优先，左滑可删除。")
                }
                Section("播放音源") {
                    ForEach(sources.items) { source in
                        Toggle(isOn: Binding(get: { source.script.enabled }, set: { enabled in
                            var next = sources.items
                            guard let i = next.firstIndex(where: { $0.id == source.id }) else { return }
                            next[i].script.enabled = enabled
                            perform { try sources.save(next) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(source.title)
                                Text(source.script.url?.host ?? "本地脚本").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.onDelete { indices in
                        var next = sources.items
                        next.remove(atOffsets: indices)
                        perform { try sources.save(next) }
                    }
                }
            }
            .navigationTitle("在线音源").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.javaScript]) { result in
                perform {
                    let url = try result.get()
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let limit = OnlineSourceScript.byteLimit
                    guard let data = try handle.read(upToCount: limit + 1), data.count <= limit,
                          let code = String(data: data, encoding: .utf8), !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw OnlineSourceError.scriptFailed("请使用不超过 2 MB 的 UTF-8 文件")
                    }
                    try sources.add(MobileSource(script: OnlineSourceScript(urlString: url.lastPathComponent), code: code))
                }
            }
            .alert("音源设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
}
