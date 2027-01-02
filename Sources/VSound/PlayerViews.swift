import MusicCore
import SwiftUI

struct PlayerBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let busy = model.currentTrack != nil && model.onlineBusyID == model.currentTrack?.id
        HStack(spacing: 25) {
            Button { model.showNowPlaying = true } label: {
                HStack(spacing: 12) {
                    CoverArt(track: model.currentTrack, radius: 8).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.currentTrack?.title ?? "还未播放").font(.system(size: 12, weight: .medium)).lineLimit(1)
                        HStack(spacing: 5) {
                            if busy { ProgressView().controlSize(.mini) }
                            Text(busy ? model.onlineBusyText : model.currentTrack?.artist ?? "好音乐，慢慢听。")
                                .font(.system(size: 10)).foregroundStyle(busy ? Theme.accent : Theme.muted).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).frame(width: 225).disabled(model.currentTrack == nil).help("展开正在播放")
            VStack(spacing: 8) {
                PlaybackControls()
                PlaybackScrubber()
            }.frame(maxWidth: .infinity)
            HStack(spacing: 7) {
                VolumeControl().frame(width: 125)
                Rectangle().fill(Theme.line).frame(width: 1, height: 24).padding(.horizontal, 5)
                IconButton(symbol: "slider.horizontal.3", label: "均衡器", active: model.equalizer.enabled) { openWindow(id: "equalizer") }
                IconButton(symbol: "list.bullet", label: "播放队列", active: model.showInspector && model.inspectorTab == "queue") {
                    model.inspectorTab = "queue"; model.showInspector = true
                }
                IconButton(symbol: "pip", label: "迷你播放器") { openWindow(id: "mini") }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 17)
        .background(Theme.sidebar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct PlaybackControls: View {
    @Environment(AppModel.self) private var model
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 10 : 17) {
            if !compact { IconButton(symbol: "shuffle", label: model.queue.isShuffled ? "关闭随机播放" : "开启随机播放", active: model.queue.isShuffled, size: 13, action: model.toggleShuffle) }
            IconButton(symbol: "backward.end.fill", label: "上一首", size: compact ? 14 : 17, action: model.previous)
                .disabled(model.currentTrack == nil)
            Button(action: model.togglePlayback) {
                Image(systemName: model.player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: compact ? 14 : 17, weight: .semibold))
                    .offset(x: model.player.isPlaying ? 0 : 1)
                    .foregroundStyle(Theme.sidebar)
                    .frame(width: compact ? 34 : 40, height: compact ? 34 : 40)
                    .background(Theme.accent, in: Circle())
            }.buttonStyle(.plain).disabled(!model.hasPlayableTracks || model.onlineLoadingID != nil)
                .help(model.player.isPlaying ? "暂停 · Space" : "播放 · Space")
                .accessibilityLabel(model.player.isPlaying ? "暂停" : "播放")
            IconButton(symbol: "forward.end.fill", label: "下一首", size: compact ? 14 : 17) { model.next() }
                .disabled(model.currentTrack == nil)
            if !compact {
                IconButton(symbol: model.queue.repeatMode == .one ? "repeat.1" : "repeat",
                           label: model.queue.repeatMode.title + "，点击切换", active: model.queue.repeatMode != .off,
                           size: 14, action: model.cycleRepeat)
            }
        }
    }
}

struct PlaybackScrubber: View {
    @Environment(AppModel.self) private var model
    @State private var isEditing = false
    @State private var draft = 0.0
    var body: some View {
        HStack(spacing: 9) {
            Text(MusicFormatting.time(isEditing ? draft : model.player.position)).frame(width: 37, alignment: .trailing)
            Slider(value: Binding(get: { isEditing ? draft : model.player.position }, set: {
                draft = $0
                if !isEditing { model.seek($0) }
            }),
                   in: 0...max(1, model.player.duration), onEditingChanged: { editing in
                if editing { draft = model.player.position; isEditing = true }
                else { model.seek(draft); isEditing = false }
            }).controlSize(.mini).disabled(model.player.loadedID == nil).accessibilityLabel("播放进度")
            Text(MusicFormatting.time(model.player.duration)).frame(width: 37, alignment: .leading)
        }.font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.muted)
    }
}

struct VolumeControl: View {
    @Environment(AppModel.self) private var model
    @State private var previousVolume: Float = 0.7
    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", label: "静音 / 恢复音量", size: 12) {
                if model.volume > 0 { previousVolume = model.volume; model.setVolume(0) }
                else { model.setVolume(previousVolume > 0 ? previousVolume : 0.7) }
            }
            Slider(value: Binding(get: { Double(model.volume) }, set: { model.setVolume(Float($0)) }), in: 0...1)
                .controlSize(.mini).accessibilityLabel("音量").help("音量 \(Int(model.volume * 100))%")
        }
    }
}

struct MiniPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 13) {
                CoverArt(track: model.currentTrack, radius: 9).frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.currentTrack?.title ?? "维音").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(model.currentTrack?.artist ?? "选择一首喜欢的歌").font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
                PlaybackControls(compact: true)
            }
            PlaybackScrubber()
        }.padding(18).frame(width: 420).background(Theme.canvas)
        .contextMenu { Button("打开曲库") { model.showNowPlaying = false; openWindow(id: "main") } }
    }
}

struct NowPlayingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 900 || geometry.size.height < 650
            let gap: CGFloat = compact ? 14 : 24
            HStack(spacing: gap) {
                VStack(alignment: .leading, spacing: gap) {
                    HStack {
                        Text("正在播放").font(.system(size: 25, weight: .bold))
                        Spacer()
                        IconButton(symbol: "pip", label: "迷你播放器") { openWindow(id: "mini") }
                        IconButton(symbol: "chevron.down", label: "返回曲库") { model.showNowPlaying = false }
                    }
                    if let track = model.currentTrack {
                        stage(track, gap: gap)
                        if geometry.size.height >= 680, model.queue.repeatMode != .one,
                           let id = model.queue.upcomingIDs.first, let next = model.track(for: id) {
                            Button { model.next() } label: {
                                HStack(spacing: 14) {
                                    CoverArt(track: next, radius: 7).frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text("下一首").font(.caption).foregroundStyle(Theme.muted)
                                        Text(next.title + " · " + next.artist).font(.headline).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(MusicFormatting.time(next.duration)).monospacedDigit().foregroundStyle(Theme.muted)
                                    Image(systemName: "forward.end.fill").foregroundStyle(Theme.accent)
                                }.padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain).help("播放下一首")
                        }
                    } else {
                        ContentUnavailableView {
                            Label("还未播放", systemImage: "music.note")
                        } description: {
                            Text("从曲库选一首歌，或在线搜索歌曲。")
                        } actions: {
                            Button("所有歌曲") { model.navigate(.songs) }
                            Button("在线音乐") { model.navigate(.online) }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.showInspector {
                    QueuePane(immersive: true)
                        .frame(width: min(360, max(220, geometry.size.width * 0.29)))
                        .frame(maxHeight: .infinity)
                        .background(Theme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
                }
            }.padding(gap)
        }
    }

    private func trackSourceDescription(_ track: Track) -> String {
        if track.url.isFileURL { return "本地文件 · " + track.fileType }
        if let name = model.onlinePlatformLabel(for: track.id) { return "在线音乐 · " + name }
        return "在线音乐"
    }

    private func stage(_ track: Track, gap: CGFloat) -> some View {
        VStack(spacing: gap) {
            GeometryReader { area in
                let side = max(0, min(area.size.width * 0.47, area.size.height - 124, 440))
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        CoverArt(track: track, radius: 16)
                            .frame(width: side, height: side)
                            .shadow(color: .black.opacity(Theme.shared.light ? 0.12 : 0.32), radius: 16, y: 9)
                            .padding(.bottom, 10)
                        Text(track.title).font(.system(size: side < 240 ? 19 : 24, weight: .bold))
                            .lineLimit(2).help(track.title)
                        Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 14)).lineLimit(1).foregroundStyle(Theme.muted)
                        Text(trackSourceDescription(track))
                            .font(.caption).foregroundStyle(Theme.muted)
                    }.frame(width: side, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        Eyebrow(text: "LYRICS").padding(.leading, 24).padding(.top, 8)
                        if model.onlineBusyID == track.id {
                            VStack(spacing: 12) {
                                ProgressView().controlSize(.small)
                                Text(model.onlineBusyText).font(.system(size: 11)).foregroundStyle(Theme.muted)
                                    .multilineTextAlignment(.center).lineLimit(2)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            LyricsPane(immersive: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            PlaybackScrubber()
            HStack(spacing: 6) {
                let favorite = model.favorites.contains(track.id)
                IconButton(symbol: favorite ? "heart.fill" : "heart", label: favorite ? "取消收藏" : "收藏当前歌曲",
                           active: favorite) { model.toggleFavorite(track) }
                    .frame(maxWidth: 104, alignment: .leading)
                PlaybackControls().frame(maxWidth: .infinity)
                VolumeControl().frame(width: 104)
            }
        }.padding(gap)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }
}
