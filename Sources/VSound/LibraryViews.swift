import AppKit
import MusicCore
import SwiftUI

struct TrackTable: View {
    let tracks: [Track]
    @Environment(AppModel.self) private var model
    @State private var selectedID: String?
    var body: some View {
        // Read observable state here instead of inside the TableColumn
        // closures: otherwise clicking the heart can add the id while the
        // row itself never refreshes its icon.
        let favorites = model.favorites
        let currentID = model.queue.currentID
        let isPlaying = model.player.isPlaying
        let busyID = model.onlineBusyID
        let busyText = model.onlineBusyText
        let onlineInfo = model.onlineInfo
        let activeInfo = model.onlineActiveInfo
        return Table(tracks, selection: $selectedID) {
            TableColumn("歌曲") { track in
                HStack(spacing: 11) {
                    CoverArt(track: track, radius: 6).frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(currentID == track.id ? Theme.accent : Color.primary).lineLimit(1)
                        if busyID == track.id {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(busyText).font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(Theme.accent).lineLimit(1)
                            }
                        } else {
                            HStack(spacing: 5) {
                                Text(track.artist).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1)
                                if let name = AppModel.onlinePlatformLabel(original: onlineInfo[track.id], active: activeInfo[track.id]), !name.isEmpty {
                                    Text(name).font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(Theme.accent.opacity(0.12), in: Capsule())
                                        .fixedSize()
                                }
                            }
                        }
                    }
                    .draggable(track.id)
                    Spacer(minLength: 0)
                    if busyID == track.id {
                        ProgressView().controlSize(.small).accessibilityLabel("正在连接音源")
                    } else if currentID == track.id {
                        Image(systemName: isPlaying ? "waveform" : "pause.fill")
                            .foregroundStyle(Theme.accent).font(.system(size: 11)).accessibilityLabel("当前歌曲")
                    }
                }.frame(height: 52)
            }.width(min: 190, ideal: 280)
            TableColumn("专辑") { track in
                Text(track.album).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            }.width(min: 80, ideal: 130)
            TableColumn("时长") { track in
                Text(MusicFormatting.time(track.duration)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.muted)
            }.width(47)
            TableColumn("") { track in
                let favorite = favorites.contains(track.id)
                Button { model.toggleFavorite(track) } label: {
                    Image(systemName: favorite ? "heart.fill" : "heart")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(favorite ? Theme.accent : Theme.muted.opacity(0.7))
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .help(favorite ? "取消收藏" : "收藏")
                    .accessibilityLabel(favorite ? "取消收藏 \(track.title)" : "收藏 \(track.title)")
            }.width(34)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let track = tracks.first(where: { $0.id == id }) {
                Button("播放") { model.play(track, in: tracks) }
                Button("下一首播放") { model.enqueue(track, next: true) }
                Button("添加到队列") { model.enqueue(track, next: false) }
                Menu("添加到歌单") {
                    ForEach(model.playlists) { playlist in
                        Button(playlist.name) { model.addToPlaylist(tracks.filter { ids.contains($0.id) }.map(\.id), playlistID: playlist.id) }
                    }
                    if !model.playlists.isEmpty { Divider() }
                    Button("新建歌单…", action: model.createPlaylist)
                }
                Divider()
                Button(model.favorites.contains(track.id) ? "取消收藏" : "收藏") { model.toggleFavorite(track) }
                if track.url.isFileURL {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([track.url]) }
                }
            }
        } primaryAction: { ids in
            if let id = ids.first, let track = tracks.first(where: { $0.id == id }) { model.play(track, in: tracks) }
        }
        .onKeyPress(.return) {
            guard let selectedID, let track = tracks.first(where: { $0.id == selectedID }) else { return .ignored }
            model.play(track, in: tracks); return .handled
        }
        .padding(.horizontal, 15)
    }
}

enum TrackSortScope { case library, album }

struct TrackSortMenu: View {
    let scope: TrackSortScope
    @Environment(AppModel.self) private var model

    private var sort: TrackSort { scope == .album ? model.albumSort : model.librarySort }
    private var fields: [TrackSortField] { scope == .album ? TrackSortField.albumFields : TrackSortField.libraryFields }

    var body: some View {
        Menu {
            ForEach(fields) { field in
                Toggle(field.title, isOn: Binding(
                    get: { sort.field == field },
                    set: { _ in select(field: field) }
                ))
            }
            Divider()
            Toggle("升序", isOn: Binding(get: { sort.ascending }, set: { setAscending($0) }))
            Toggle("降序", isOn: Binding(get: { !sort.ascending }, set: { setAscending(!$0) }))
        } label: {
            Label("排序：\(sort.field.title)", systemImage: sort.ascending ? "arrow.up" : "arrow.down")
                .font(.system(size: 12, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(Color.primary)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .help("更改歌曲排列顺序")
        .accessibilityLabel("排序方式：\(sort.field.title)，\(sort.ascending ? "升序" : "降序")")
    }

    private func select(field: TrackSortField) {
        var next = sort
        next.field = field
        if field == .trackNumber { next.ascending = true }
        model.setSort(next, album: scope == .album)
    }

    private func setAscending(_ ascending: Bool) {
        var next = sort
        next.ascending = ascending
        model.setSort(next, album: scope == .album)
    }
}

struct PlaylistTracksView: View {
    let tracks: [Track]
    @Environment(AppModel.self) private var model
    var body: some View {
        if tracks.isEmpty {
            ContentUnavailableView("把喜欢的歌放进来", systemImage: "music.note.list",
                                   description: Text("在所有歌曲中右键添加到歌单，或把歌曲拖到侧栏的歌单。M3U 中未加入曲库的歌曲需要先添加音乐文件夹。"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let busyID = model.onlineBusyID
            let busyText = model.onlineBusyText
            let currentID = model.queue.currentID
            let onlineInfo = model.onlineInfo
            let activeInfo = model.onlineActiveInfo
            List {
                ForEach(tracks) { track in
                    HStack(spacing: 12) {
                        CoverArt(track: track, radius: 5).frame(width: 38, height: 38)
                        Button { model.play(track, in: tracks) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(track.title).font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(currentID == track.id ? Theme.accent : Color.primary).lineLimit(1)
                                HStack(spacing: 5) {
                                    Text(track.artist).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                    if let name = AppModel.onlinePlatformLabel(original: onlineInfo[track.id], active: activeInfo[track.id]), !name.isEmpty {
                                        Text(name).font(.system(size: 8, weight: .semibold))
                                            .foregroundStyle(Theme.accent)
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(Theme.accent.opacity(0.12), in: Capsule())
                                            .fixedSize()
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if busyID == track.id {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(busyText).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.accent).lineLimit(1)
                            }
                        } else {
                            Text(MusicFormatting.time(track.duration)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        Menu {
                            Button("下一首播放") { model.enqueue(track, next: true) }
                            if let index = tracks.firstIndex(where: { $0.id == track.id }) {
                                Button("上移") { model.movePlaylistTracks(IndexSet(integer: index), to: index - 1) }.disabled(index == 0 || !model.search.isEmpty)
                                Button("下移") { model.movePlaylistTracks(IndexSet(integer: index), to: index + 2) }.disabled(index == tracks.count - 1 || !model.search.isEmpty)
                            }
                            Button("从歌单移除", role: .destructive) { model.removeFromPlaylist(track) }
                        } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("歌曲操作：\(track.title)")
                    }.padding(.vertical, 6)
                }.onMove(perform: model.movePlaylistTracks).moveDisabled(!model.search.isEmpty)
            }.listStyle(.inset).scrollContentBackground(.hidden).padding(.horizontal, 15)
        }
    }
}

private struct MusicCollection: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let tracks: [Track]
}

struct CollectionGrid: View {
    let tracks: [Track]
    let albums: Bool
    @Environment(AppModel.self) private var model
    private var groups: [MusicCollection] {
        Dictionary(grouping: tracks, by: { albums ? $0.albumID : $0.artist }).map { key, songs in
            MusicCollection(id: key, title: albums ? songs[0].album : songs[0].artist,
                            subtitle: albums ? songs[0].artist : "\(songs.count) 首歌曲", tracks: songs)
        }.sorted { TrackSort.compareText($0.title, $1.title) == .orderedAscending }
    }
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 210), spacing: 22)], alignment: .leading, spacing: 26) {
                ForEach(groups) { group in
                    Button { model.selectedGroup = group.id } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            CoverArt(track: group.tracks.first, radius: albums ? 12 : 80)
                                .aspectRatio(1, contentMode: .fit).padding(.bottom, 3)
                            Text(group.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text(group.subtitle).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .contextMenu {
                        Button("播放") { if let first = group.tracks.first { model.play(first, in: group.tracks) } }
                        Button("随机播放") { model.shufflePlay(group.tracks) }
                    }
                }
            }.padding(.horizontal, 28).padding(.bottom, 28)
        }
    }
}
