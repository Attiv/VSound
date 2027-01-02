import AppKit
import MusicCore
import SwiftUI
import UniformTypeIdentifiers

private enum SidebarSelection: Hashable { case nowPlaying, page(LibraryPage), folder(UUID), playlist(UUID) }

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            NavigationSplitView(columnVisibility: $columns) {
                sidebar
                    .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 280)
            } detail: {
                Group {
                    if model.showNowPlaying {
                        NowPlayingView()
                    } else {
                        HStack(spacing: 0) {
                            LibraryContent().frame(maxWidth: .infinity, maxHeight: .infinity)
                            if model.showInspector {
                                Rectangle().fill(Theme.line).frame(width: 1)
                                InspectorView().frame(width: 290)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .searchable(text: $model.search, placement: .toolbar, prompt: "搜索歌曲、歌手、专辑")
                    }
                }
                .background(Theme.canvas)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button(action: model.chooseFolders) { Label("添加文件夹", systemImage: "folder.badge.plus") }
                            .help("添加音乐文件夹 · ⌘O").disabled(model.isImporting)
                        Button { openWindow(id: "equalizer") } label: { Label("均衡器", systemImage: "slider.horizontal.3") }
                            .help("均衡器 · ⌘E")
                        Button { openWindow(id: "cloud") } label: { Label("网盘音乐", systemImage: "icloud.and.arrow.down") }
                            .help("浏览 Google Drive 与 Dropbox 音乐")
                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { model.showInspector.toggle() }
                        } label: { Label(model.showNowPlaying ? "播放队列" : "歌词与队列", systemImage: "sidebar.right") }
                        .help(model.showNowPlaying ? "显示或隐藏播放队列" : "显示或隐藏歌词与队列")
                    }
                }
            }
            .navigationTitle("")
            // Placing the player bar below the split view (instead of a
            // safeAreaInset overlay) keeps the list's scrollable viewport
            // above it, so the last rows are never hidden behind the bar.
            if !model.showNowPlaying { PlayerBar() }
        }
        .frame(minWidth: 980, minHeight: 640)
        .background(Theme.canvas)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .padding(12).background(Theme.accent.opacity(0.04)).allowsHitTesting(false)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    let url: URL? = await withCheckedContinuation { continuation in
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                    }
                    if let url { urls.append(url) }
                }
                model.open(urls)
            }
            return !providers.isEmpty
        }
        .alert("需要留意", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("知道了") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .onChange(of: model.search) { _, _ in
            if model.page == .online { model.searchOnline() }
        }
        .onChange(of: model.page) { _, page in
            if page == .online { model.searchOnline() }
        }
        .onChange(of: model.notice) { _, value in
            guard let value else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                if model.notice == value { model.notice = nil }
            }
        }
    }

    private var librarySelection: SidebarSelection {
        model.selectedPlaylistID.map(SidebarSelection.playlist) ?? model.selectedFolderID.map(SidebarSelection.folder) ?? .page(model.page)
    }

    private var selection: SidebarSelection {
        model.showNowPlaying ? .nowPlaying : librarySelection
    }

    private func sidebarRow(_ title: String, _ symbol: String, _ item: SidebarSelection) -> some View {
        let selected = selection == item
        return Label { Text(title) } icon: {
            Image(systemName: symbol).foregroundStyle(selected ? Theme.sidebar : Theme.muted)
        }
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .foregroundStyle(selected ? Theme.sidebar : Theme.text)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9).fill(Theme.accent).padding(.horizontal, -6)
                }
            }
            .contentShape(Rectangle()).listRowInsets(EdgeInsets()).tag(item)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11).fill(Theme.accent)
                    Image(systemName: "waveform").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.sidebar)
                }.frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("维音").font(.system(size: 21, weight: .semibold))
                    Text("VSOUND").font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(2).foregroundStyle(Theme.muted)
                }
                Spacer()
            }.padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 24)
            List(selection: Binding<SidebarSelection?>(
                get: { selection },
                set: { selection in
                    if model.showNowPlaying, selection == librarySelection {
                        model.showNowPlaying = false
                        return
                    }
                    switch selection {
                    case .nowPlaying: model.showNowPlaying = true
                    case .page(let page): model.navigate(page)
                    case .folder(let id): model.navigate(.songs, folderID: id)
                    case .playlist(let id): model.selectPlaylist(id)
                    case nil: break
                    }
                }
            )) {
                sidebarRow("正在播放", "waveform", .nowPlaying)
                Section(header: Text("资料库").foregroundStyle(Theme.muted)) {
                    ForEach(LibraryPage.allCases) { page in
                        sidebarRow(page.title, page.symbol, .page(page))
                    }
                }
                Section(header: Text("我的歌单").foregroundStyle(Theme.muted)) {
                    ForEach(model.playlists) { playlist in
                        sidebarRow(playlist.name, "music.note.list", .playlist(playlist.id))
                            .dropDestination(for: String.self) { ids, _ in
                                let valid = ids.filter { model.trackLookup[$0] != nil }
                                model.addToPlaylist(valid, playlistID: playlist.id); return !valid.isEmpty
                            }
                            .contextMenu {
                                Button("重命名…") { model.renamePlaylist(playlist.id) }
                                Button("导出 M3U…") { model.selectPlaylist(playlist.id); model.exportPlaylist() }
                                Divider()
                                Button("删除歌单…", role: .destructive) { model.deletePlaylist(playlist.id) }
                            }
                    }
                    Button(action: model.createPlaylist) { Label { Text("新建歌单") } icon: { Image(systemName: "plus").foregroundStyle(Theme.muted) } }.buttonStyle(.plain).padding(.vertical, 5)
                    Button(action: model.importPlaylist) { Label { Text("导入歌单") } icon: { Image(systemName: "square.and.arrow.down").foregroundStyle(Theme.muted) } }.buttonStyle(.plain).padding(.vertical, 5)
                }
                Section(header: Text("音乐文件夹").foregroundStyle(Theme.muted)) {
                    ForEach(model.folders) { folder in
                        let symbol = model.unavailableFolders.contains(folder.id) ? "folder.badge.questionmark" : folder.sourceProvider != nil ? "icloud" : "folder"
                        sidebarRow(folder.name, symbol, .folder(folder.id))
                            .help(folder.url.path)
                            .contextMenu {
                                Button("在访达中显示") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.url.path) }
                                Button("重新扫描") { model.importFolders([folder.url], refreshing: true) }.disabled(model.isImporting)
                                Divider()
                                Button("从曲库移除", role: .destructive) { model.removeFolder(folder) }.disabled(model.isImporting)
                            }
                    }
                    Button(action: model.chooseFolders) { Label { Text("添加文件夹") } icon: { Image(systemName: "plus").foregroundStyle(Theme.muted) } }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).padding(.vertical, 5).disabled(model.isImporting)
                }
                Section(header: Text("在线来源").foregroundStyle(Theme.muted)) {
                    ForEach(CloudProvider.allCases) { provider in
                        Button { model.cloud.browse(provider); openWindow(id: "cloud") } label: {
                            Label { Text(provider.title) } icon: { Image(systemName: "icloud").foregroundStyle(Theme.muted) }
                        }.buttonStyle(.plain).padding(.vertical, 5)
                    }
                }
            }
            .listStyle(.sidebar).scrollContentBackground(.hidden)
            .foregroundStyle(Theme.text)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack {
                    SettingsLink {
                        Label(Theme.shared.palette.title, systemImage: "paintpalette")
                            .font(.system(size: 12)).lineLimit(1)
                    }.buttonStyle(.plain).help("打开设置")
                    Spacer()
                    IconButton(symbol: Theme.shared.light ? "moon" : "sun.max",
                               label: Theme.shared.light ? "切换到深色" : "切换到浅色") {
                        Theme.shared.light.toggle()
                    }
                }
                Text("\(model.tracks.count) 首歌曲 · \(model.folders.count) 个文件夹")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.muted.opacity(0.7))
            }.padding(22)
        }.background(Theme.sidebar)
    }
}

struct LibraryContent: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let tracks = model.visibleTracks
        VStack(alignment: .leading, spacing: 0) {
            heading(tracks)
            if model.page == .online, model.selectedPlaylistID == nil,
               !tracks.isEmpty || model.onlineBusyID != nil || model.onlineSearching {
                onlineBanner
            }
            if model.selectedPlaylistID != nil { PlaylistTracksView(tracks: tracks) }
            else if model.page == .online && tracks.isEmpty {
                if model.onlineSearching {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("正在搜索在线音乐…").font(.system(size: 12)).foregroundStyle(Theme.muted)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(model.search.isEmpty ? "搜索在线音乐" : "没有找到歌曲",
                                           systemImage: "dot.radiowaves.left.and.right",
                                           description: Text(model.onlineStatus ?? "在顶部搜索框输入歌名或歌手。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if model.page != .online && model.tracks.isEmpty && model.openedTracks.isEmpty { WelcomeView() }
            else if tracks.isEmpty {
                ContentUnavailableView(model.search.isEmpty ? "这里还很安静" : "没有找到歌曲",
                                       systemImage: model.search.isEmpty ? model.page.symbol : "magnifyingglass",
                                       description: Text(model.page == .favorites && model.search.isEmpty ? "点亮歌曲旁的爱心，把喜欢的留在这里。" : "试试其他关键词，或添加一个音乐文件夹。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if (model.page == .albums || model.page == .artists), model.selectedGroup == nil, model.selectedFolderID == nil {
                CollectionGrid(tracks: tracks, albums: model.page == .albums)
            } else {
                TrackTable(tracks: tracks)
            }
            if model.lyrics.isFilling {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(model.lyrics.fillMessage ?? "正在补齐歌词…").font(.system(size: 11)).lineLimit(2)
                    Spacer(); Button("停止", action: model.lyrics.cancelFill).buttonStyle(.plain)
                }.padding(12).background(Theme.surface)
            }
            if model.isImporting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在扫描音乐… 已发现 \(model.importCount) 首").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("停止", action: model.cancelImport).buttonStyle(.plain).font(.system(size: 11))
                }.padding(14).background(Theme.surface)
            } else if let notice = model.notice {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                    Text(notice).lineLimit(2)
                    Spacer()
                    Button { model.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("关闭提示")
                }.font(.system(size: 11)).padding(12).background(Theme.surface)
            }
        }
    }

    private var onlineBanner: some View {
        let busyID = model.onlineBusyID
        return HStack(spacing: 9) {
            if busyID != nil {
                ProgressView().controlSize(.small)
                Text(model.onlineBusyText).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accent).lineLimit(1)
                Spacer(minLength: 8)
                Button("取消", action: model.cancelOnlineLoading)
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.muted)
            } else if model.onlineSearching {
                ProgressView().controlSize(.small)
                Text(model.onlineStatus ?? "正在搜索在线音乐…").font(.system(size: 11))
                    .foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 8)
            } else {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 11)).foregroundStyle(Theme.accent)
                Text(onlineSummary).font(.system(size: 11))
                    .foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 8)
                Text("双击歌曲播放").font(.system(size: 10)).foregroundStyle(Theme.muted.opacity(0.8)).lineLimit(1)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(busyID != nil ? Theme.accent.opacity(0.10) : Theme.surface, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9)
            .strokeBorder(busyID != nil ? Theme.accent.opacity(0.35) : Theme.line.opacity(0.6)))
        .padding(.horizontal, 28).padding(.bottom, 12)
    }

    private var onlineSummary: String {
        guard !model.onlineResults.isEmpty else { return "找到 \(model.onlineTracks.count) 首在线歌曲。" }
        let sources = AppModel.platformSummary(model.onlineResults)
        return "找到 \(model.onlineResults.count) 首在线歌曲 · 来自 \(sources)"
    }

    private func heading(_ tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "YOUR SOUND. YOUR SPACE.")
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 7) {
                    if model.selectedGroup != nil {
                        Button { model.selectedGroup = nil } label: { Label("返回\(model.page.title)", systemImage: "chevron.left") }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Text(title(tracks)).font(.system(size: 30, weight: .semibold)).lineLimit(1)
                    Text(tracks.isEmpty ? "好音乐，不必远行。" : "\(tracks.count) 首歌曲 · \(durationDescription(tracks))")
                        .font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 12)
                if model.selectedPlaylistID != nil {
                    Menu {
                        Button("重命名…") { if let id = model.selectedPlaylistID { model.renamePlaylist(id) } }
                        Button("导出 M3U…", action: model.exportPlaylist)
                        Button("为歌单补齐歌词") { model.lyrics.fillMissing(tracks) }.disabled(model.lyrics.isFilling || tracks.isEmpty)
                    } label: { Image(systemName: "ellipsis.circle").font(.system(size: 20)) }
                        .menuStyle(.borderlessButton).fixedSize().help("歌单操作")
                }
                if !tracks.isEmpty, let scope = sortScope {
                    TrackSortMenu(scope: scope)
                }
                if !tracks.isEmpty {
                    Button { if let first = tracks.first { model.play(first, in: tracks) } } label: {
                        Label("播放", systemImage: "play.fill").font(.system(size: 12, weight: .semibold))
                    }.buttonStyle(QuietButtonStyle(prominent: true))
                    Button { model.shufflePlay(tracks) } label: {
                        Image(systemName: "shuffle").frame(height: 14)
                    }.buttonStyle(QuietButtonStyle()).help("随机播放当前列表").accessibilityLabel("随机播放当前列表")
                }
            }
        }.padding(.horizontal, 28).padding(.top, 29).padding(.bottom, 25)
    }

    /// Sorting is offered wherever the track table is shown, except playlists
    /// (manual drag order) and recently played (chronological order).
    private var sortScope: TrackSortScope? {
        guard model.selectedPlaylistID == nil, model.page != .recent, model.page != .online else { return nil }
        if (model.page == .albums || model.page == .artists), model.selectedGroup == nil, model.selectedFolderID == nil { return nil }
        return model.page == .albums && model.selectedGroup != nil ? .album : .library
    }

    private func title(_ tracks: [Track]) -> String {
        if let playlist = model.selectedPlaylist { return playlist.name }
        if let title = model.folderTitle { return title }
        if model.selectedGroup != nil, let first = tracks.first { return model.page == .albums ? first.album : first.artist }
        return model.page.title
    }
    private func durationDescription(_ tracks: [Track]) -> String {
        let seconds = Int(tracks.reduce(0) { $0 + $1.duration })
        if seconds < 60 { return "\(seconds) 秒" }
        let minutes = seconds / 60
        return minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes) 分钟"
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 10)
            ZStack {
                Circle().fill(Theme.accent.opacity(0.035)).frame(width: 258, height: 258)
                Circle().stroke(Theme.accent.opacity(0.08), lineWidth: 1).frame(width: 232, height: 232)
                CoverArt(radius: 24).frame(width: 178, height: 178).rotationEffect(.degrees(-9))
                    .shadow(color: .black.opacity(0.35), radius: 25, y: 18)
                Image(systemName: "music.note").font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Theme.accent).frame(width: 52, height: 52)
                    .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
                    .offset(x: 85, y: 68)
            }.accessibilityHidden(true)
            Text("让喜欢的音乐，留在身边。").font(.system(size: 23, weight: .medium)).padding(.top, 22)
            Text("添加你的音乐文件夹，余下的交给维音。\n支持子文件夹，原始文件始终留在原处。")
                .font(.system(size: 12)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).lineSpacing(6).padding(.top, 12)
            Button(action: model.chooseFolders) { Label("选择音乐文件夹", systemImage: "folder.badge.plus").font(.system(size: 13, weight: .semibold)) }
                .buttonStyle(QuietButtonStyle(prominent: true)).disabled(model.isImporting).padding(.top, 24)
            Text("或将音乐文件、文件夹拖到窗口中，也可以在访达中右键选择“打开方式 → 维音”").font(.system(size: 10)).foregroundStyle(Theme.muted.opacity(0.8)).padding(.top, 12)
            HStack(spacing: 9) {
                ForEach(["FLAC", "ALAC", "WAV", "AIFF", "CAF", "OGG", "Opus", "MP3", "AAC"], id: \.self) { format in
                    Text(format).font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(0.6)
                        .foregroundStyle(Theme.muted).padding(.horizontal, 8).padding(.vertical, 4)
                        .overlay(Capsule().strokeBorder(Theme.line))
                }
            }.padding(.top, 30)
            Spacer(minLength: 24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
