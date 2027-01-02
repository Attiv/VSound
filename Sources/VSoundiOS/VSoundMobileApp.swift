import SwiftUI
import UniformTypeIdentifiers
import UIKit

@main
struct VSoundMobileApp: App {
    @StateObject private var player = MobilePlayer()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MobileRoot(player: player)
                .task { await player.restore() }
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    Task {
                        await player.restore()
                        await player.importSelections([url])
                    }
                }
                .onChange(of: phase) { phase in
                    if phase == .background { Task { await player.persist() } }
                }
        }
    }
}

private struct MobileRoot: View {
    @ObservedObject var player: MobilePlayer
    @State private var search = ""
    @State private var favoriteOnly = false
    @State private var importer = false
    @State private var folder = false
    @State private var showPlayer = false

    var songs: [MobileSong] {
        player.state.songs.filter { song in
            (!favoriteOnly || player.state.favorites.contains(song.id)) && song.matches(search)
        }
    }

    var body: some View {
        TabView {
            NavigationStack {
                library
                    .navigationTitle("维音")
                    .navigationBarTitleDisplayMode(.large)
                    .searchable(text: $search, prompt: "歌名、歌手或专辑")
                    .toolbar {
                        ToolbarItemGroup(placement: .navigationBarTrailing) {
                            MobileSortMenu(player: player)
                            importMenu
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
            }
            .tabItem { Label("曲库", systemImage: "music.note.list") }

            NavigationStack {
                MobileOnlineView(player: player)
                    .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
            }
            .tabItem { Label("在线音乐", systemImage: "dot.radiowaves.left.and.right") }

            NavigationStack {
                queue
                    .navigationTitle("播放队列")
                    .safeAreaInset(edge: .bottom, spacing: 0) { miniPlayer }
            }
            .tabItem { Label("队列", systemImage: "list.bullet") }
        }
        .tint(Color(red: 0.19, green: 0.57, blue: 0.54))
        .sheet(isPresented: $showPlayer) { NowPlayingView(player: player) }
        .fileImporter(isPresented: $importer, allowedContentTypes: folder ? [.folder] : [.audio],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await player.importSelections(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { player.error = "未能读取所选文件。" }
            }
        }
        .alert("维音", isPresented: Binding(get: { player.error != nil },
                                           set: { if !$0 { player.error = nil } })) {
            Button("好", role: .cancel) { }
        } message: { Text(player.error ?? "") }
    }

    private var importMenu: some View {
        Menu {
            Button { choose() } label: { Label("导入歌曲…", systemImage: "music.note") }
            Button { choose(folder: true) } label: { Label("导入文件夹…", systemImage: "folder") }
        } label: {
            Label("导入", systemImage: "plus.circle").labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("导入")
        .disabled(!player.loaded || player.importing)
    }

    private var library: some View {
        Group {
            if !player.loaded {
                ProgressView("读取本机曲库…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if player.state.songs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        hero
                        EmptyPanel(icon: "folder.badge.plus", title: "把音乐带在身边",
                                   detail: "从“文件”选择歌曲或文件夹。导入后在这台设备离线播放，不需要音乐账号。") {
                            Button("选择音乐文件") { choose() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .accessibilityIdentifier("importSongs")
                            Button("选择文件夹") { choose(folder: true) }
                                .frame(minHeight: 44)
                        }
                        footer
                    }
                    .padding(20)
                }
            } else {
                List {
                    Section {
                        hero.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }.textCase(nil)
                    Section {
                        if songs.isEmpty {
                            EmptyPanel(icon: favoriteOnly && search.isEmpty ? "heart" : "magnifyingglass",
                                       title: favoriteOnly && search.isEmpty ? "还没有收藏" : "没找到匹配的歌曲",
                                       detail: favoriteOnly && search.isEmpty ? "在歌曲菜单里选“收藏”。" : "试试别的歌名、歌手或专辑。") {
                                if !search.isEmpty { Button("清除搜索") { search = "" } }
                            }
                        } else {
                            ForEach(songs) { song in
                                TrackRow(song: song, cover: player.store.paths.cover(song),
                                         current: player.current?.id == song.id, favorite: player.state.favorites.contains(song.id),
                                         start: { player.start(song, in: songs) },
                                         next: { player.addNext(song) }, star: { player.favorite(song) })
                            }
                        }
                    } header: {
                        HStack {
                            Text(favoriteOnly ? "收藏" : "全部歌曲")
                            Spacer()
                            Button {
                                favoriteOnly.toggle()
                            } label: {
                                Label(favoriteOnly ? "查看全部" : "只看收藏",
                                      systemImage: favoriteOnly ? "music.note.list" : "heart")
                                    .font(.subheadline)
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.primary)
                        }
                        .textCase(nil)
                    } footer: { footer }
                }
                .listStyle(.insetGrouped)
            }
        }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 17) {
            VStack(alignment: .leading, spacing: 8) {
                Label("离线曲库", systemImage: "iphone")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.78))
                Text("\(player.state.songs.count) 首歌曲")
                    .font(.title2.weight(.bold)).foregroundStyle(.white)
                if !songs.isEmpty, let first = songs.first {
                    Button { player.start(first, in: songs) } label: {
                        Label("播放", systemImage: "play.fill")
                            .foregroundStyle(Color(red: 0.08, green: 0.23, blue: 0.24))
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 6)
            Image(systemName: "waveform")
                .font(.system(size: 48, weight: .medium))
                .foregroundStyle(.white.opacity(0.54))
                .accessibilityHidden(true)
        }
        .padding(20)
        .background(LinearGradient(colors: [Color(red: 0.10, green: 0.38, blue: 0.35),
                                            Color(red: 0.11, green: 0.20, blue: 0.34)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if player.importing { ProgressView("正在复制到本机…") }
            if let status = player.status {
                Label(status, systemImage: "checkmark.circle")
                    .font(.footnote)
            }
        }
        .padding(.top, 5)
    }

    private var queue: some View {
        List {
            if let current = player.current {
                Section("正在播放") {
                    TrackRow(song: current, cover: player.store.paths.cover(current), current: true,
                             favorite: player.state.favorites.contains(current.id),
                             start: { showPlayer = true }, star: { player.favorite(current) })
                }
            }
            Section("接下来") {
                if player.upcoming.isEmpty {
                    EmptyPanel(icon: "list.bullet", title: "队列空着",
                               detail: "播放曲库中的歌曲，或在歌曲菜单里选“下一首播放”。") { EmptyView() }
                } else {
                    ForEach(player.upcoming) { song in
                        TrackRow(song: song, cover: player.store.paths.cover(song), current: false,
                                 favorite: player.state.favorites.contains(song.id),
                                 start: { player.jump(song) }, star: { player.favorite(song) },
                                 remove: { player.removeUpcoming(song) })
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder private var miniPlayer: some View {
        if let song = player.current {
            HStack(spacing: 8) {
                Button {
                    showPlayer = true
                } label: {
                    HStack(spacing: 10) {
                        SongArt(url: player.store.paths.cover(song), size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(player.buffering ? "正在缓冲…" : song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .frame(minHeight: 46)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开正在播放，\(song.title)")

                PlayerButton(symbol: player.playing ? "pause.fill" : "play.fill",
                             label: player.playing ? "暂停" : "播放", action: player.toggle)
                PlayerButton(symbol: "forward.end.fill", label: "下一首", action: player.next)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private func choose(folder: Bool = false) {
        self.folder = folder
        importer = true
    }
}

private struct MobileSortMenu: View {
    @ObservedObject var player: MobilePlayer

    private var sort: TrackSort { player.sort }

    var body: some View {
        Menu {
            ForEach(TrackSortField.libraryFields) { field in
                Toggle(field.title, isOn: Binding(
                    get: { sort.field == field },
                    set: { _ in select(field: field) }
                ))
            }
            Divider()
            Toggle("升序", isOn: Binding(get: { sort.ascending }, set: { setAscending($0) }))
            Toggle("降序", isOn: Binding(get: { !sort.ascending }, set: { setAscending(!$0) }))
        } label: {
            Label(sort.field.title, systemImage: sort.ascending ? "arrow.up" : "arrow.down")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("排序方式：\(sort.field.title)，\(sort.ascending ? "升序" : "降序")")
        .disabled(player.state.songs.isEmpty)
    }

    private func select(field: TrackSortField) {
        var next = sort
        next.field = field
        player.setSort(next)
    }

    private func setAscending(_ ascending: Bool) {
        var next = sort
        next.ascending = ascending
        player.setSort(next)
    }
}

private struct NowPlayingView: View {
    @ObservedObject var player: MobilePlayer
    @Environment(\.dismiss) private var dismiss
    @State private var scrubPosition: Double?

    var body: some View {
        NavigationStack {
            ScrollView {
                if let song = player.current {
                    VStack(spacing: 20) {
                        SongArt(url: player.store.paths.cover(song), size: nil)
                            .frame(maxWidth: 332)
                            .padding(.horizontal, 16)
                            .accessibilityHidden(true)
                        VStack(spacing: 5) {
                            Text(song.title).font(.title2.bold()).multilineTextAlignment(.center)
                            Text(player.buffering ? "正在缓冲…" : song.artist).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        VStack(spacing: 2) {
                            Slider(value: Binding(get: { scrubPosition ?? player.position },
                                                  set: { value in
                                if scrubPosition == nil { player.seek(value) }
                                else { scrubPosition = value }
                            }), in: 0...max(1, player.duration)) { Text("播放进度") } onEditingChanged: { editing in
                                if editing { scrubPosition = player.position }
                                else if let scrubPosition { player.seek(scrubPosition); self.scrubPosition = nil }
                            }
                            .disabled(player.buffering || player.duration <= 0)
                            HStack {
                                Text(MusicFormatting.time(scrubPosition ?? player.position))
                                Spacer()
                                Text(MusicFormatting.time(player.duration))
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)

                        HStack(spacing: 18) {
                            PlayerButton(symbol: "backward.end.fill", label: "上一首", action: player.previous)
                            Button(action: player.toggle) {
                                Image(systemName: player.playing ? "pause.fill" : "play.fill")
                                    .font(.system(size: 25, weight: .semibold))
                                    .frame(width: 68, height: 68)
                                    .background(.tint, in: Circle())
                                    .foregroundStyle(.white)
                            }
                            .accessibilityLabel(player.playing ? "暂停" : "播放")
                            PlayerButton(symbol: "forward.end.fill", label: "下一首", action: player.next)
                        }

                        HStack(spacing: 8) {
                            PlayerButton(symbol: player.state.queue.isShuffled ? "shuffle.circle.fill" : "shuffle",
                                         label: player.state.queue.isShuffled ? "关闭随机" : "开启随机", action: player.shuffle)
                            PlayerButton(symbol: player.state.queue.repeatMode == .one ? "repeat.1" : "repeat",
                                         label: player.state.queue.repeatMode.title, action: player.repeatMode)
                            if !song.isOnline {
                                PlayerButton(symbol: player.state.favorites.contains(song.id) ? "heart.fill" : "heart",
                                         label: player.state.favorites.contains(song.id) ? "取消收藏" : "收藏",
                                         action: { player.favorite(song) })
                            }
                        }
                    }
                    .frame(maxWidth: 440)
                    .padding(.horizontal, 24).padding(.vertical, 15)
                    .frame(maxWidth: .infinity)
                    .onChange(of: song.id) { _ in scrubPosition = nil }
                }
            }
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { dismiss() } } }
        }
    }
}

private struct TrackRow: View {
    let song: MobileSong
    let cover: URL?
    let current: Bool
    let favorite: Bool
    let start: () -> Void
    var next: (() -> Void)? = nil
    let star: () -> Void
    var remove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 7) {
            Button(action: start) {
                HStack(spacing: 10) {
                    SongArt(url: cover, size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(song.title)
                            .font(.body.weight(current ? .semibold : .regular))
                            .lineLimit(2)
                        Text(song.artist)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if current { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) }
                }
                .contentShape(Rectangle())
                .frame(minHeight: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel([song.title, song.artist, current ? "正在播放" : ""].joined(separator: "，"))

            if !song.isOnline || remove != nil {
            Menu {
                if let next { Button(action: next) { Label("下一首播放", systemImage: "text.insert") } }
                if !song.isOnline { Button(action: star) { Label(favorite ? "取消收藏" : "收藏",
                                             systemImage: favorite ? "heart.slash" : "heart") } }
                if let remove { Button(action: remove) { Label("从队列移除", systemImage: "minus.circle") } }
            } label: {
                Image(systemName: "ellipsis").font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(song.title) 的更多操作")
            }
        }
    }
}

private struct SongArt: View {
    var url: URL?
    var size: CGFloat?
    @State private var image: UIImage?
    var body: some View {
        RoundedRectangle(cornerRadius: size == nil ? 20 : 9)
            .fill(Color(red: 0.15, green: 0.34, blue: 0.38))
            .overlay {
                if let image {
                    GeometryReader { g in
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: g.size.width, height: g.size.height).clipped()
                    }
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: size == nil ? 51 : 19, weight: .medium))
                        .foregroundStyle(.white.opacity(0.83))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size == nil ? 20 : 9))
            .accessibilityHidden(true)
            .task(id: url) {
                guard let url else { image = nil; return }
                let data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
                guard !Task.isCancelled else { return }
                image = data.flatMap { UIImage(data: $0) }
            }
    }
}

private struct EmptyPanel<Actions: View>: View {
    let icon: String
    let title: String
    let detail: String
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
            actions()
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PlayerButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
