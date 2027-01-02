import AppKit
import MusicCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            general.tabItem { Label("通用", systemImage: "gearshape") }.tag("general")
            PlaybackSettings().tabItem { Label("播放与设备", systemImage: "hifispeaker") }.tag("playback")
            LyricsSettings().tabItem { Label("歌词", systemImage: "text.alignleft") }.tag("lyrics")
            OnlineSettingsView().tabItem { Label("在线音源", systemImage: "dot.radiowaves.left.and.right") }.tag("online")
            shortcuts.tabItem { Label("快捷键", systemImage: "keyboard") }.tag("shortcuts")
            CloudSettingsView().tabItem { Label("网盘", systemImage: "icloud") }.tag("cloud")
            UpdateSettings().tabItem { Label("更新", systemImage: "arrow.down.circle") }.tag("updates")
        }.frame(width: 680, height: 560)
    }
    private var general: some View {
        @Bindable var model = model
        @Bindable var appearance = Theme.shared
        return Form {
            Section("界面外观") {
                Picker("外观", selection: $appearance.light) {
                    Label("浅色", systemImage: "sun.max").tag(true)
                    Label("深色", systemImage: "moon").tag(false)
                }.pickerStyle(.segmented).fixedSize()
                Picker("主题色", selection: $appearance.palette) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }.pickerStyle(.menu)
                Text("主题会立即应用到主窗口、播放器和设置页，不影响音乐文件与播放状态。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("音乐曲库") {
                LabeledContent("音乐文件夹", value: "\(model.folders.count) 个 · \(model.tracks.count) 首歌曲")
                HStack {
                    Button("添加文件夹…", action: model.chooseFolders).disabled(model.isImporting)
                    Button("重新扫描", action: model.refreshLibrary).disabled(model.folders.isEmpty || model.isImporting)
                }
                Text("曲库只建立索引，不移动、不改名、不删除你的音乐。关闭主窗口后仍可继续播放，退出应用请使用 ⌘Q。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("自动检测音乐文件夹的变化", isOn: $model.preferences.watchesFolders)
                    .onChange(of: model.preferences.watchesFolders) { _, _ in model.configureWatcher(); model.updatePreferences() }
                HStack { Button("新建歌单…", action: model.createPlaylist); Button("导入 M3U 歌单…", action: model.importPlaylist) }
            }
            Section("本地数据") {
                Button("在访达中打开应用数据目录") {
                    let directory = StateStore().directory
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(directory)
                    } catch { model.error = error.localizedDescription }
                }
                LabeledContent("版本", value: "维音 · VSound \(model.appVersion)")
            }
        }.formStyle(.grouped)
    }
    private var shortcuts: some View {
        @Bindable var model = model
        return Form {
            Section {
                Toggle("启用全局快捷键", isOn: $model.hotKeysEnabled).onChange(of: model.hotKeysEnabled) { _, _ in
                    model.registerShortcuts(); model.scheduleSave()
                }
                Text("在其他应用中也能控制播放。点击右侧组合键后直接录制，按 Esc 取消；至少包含 ⌘、⌥ 或 ⌃。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("播放控制") {
                ForEach(HotKeyAction.allCases) { action in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(action.title)
                            Spacer()
                            ShortcutRecorder(label: (model.hotKeys[action.rawValue] ?? action.defaultBinding).label) {
                                model.changeShortcut(action, binding: $0)
                            }.frame(width: 185, height: 28).disabled(!model.hotKeysEnabled)
                        }
                        if let error = model.shortcuts.errors[action.rawValue] {
                            Text(error).font(.system(size: 10)).foregroundStyle(.orange)
                        }
                    }
                }
                Button("恢复默认快捷键", action: model.resetShortcuts)
            }
            Section {
                Text("应用内快捷键：Space 播放 / 暂停，⌘← / ⌘→ 切歌，⌘O 添加文件夹，⌘E 打开均衡器。系统媒体键与耳机控制也可控制当前播放。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

struct OnlineSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var url = ""

    var body: some View {
        @Bindable var model = model
        Form {
            Section("音源脚本") {
                Text("导入 LX Music 兼容的 HTTPS 音源链接。脚本只在打开在线音乐或搜索时加载。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(model.onlineSources) { source in
                    HStack(spacing: 8) {
                        Toggle(isOn: Binding(get: { source.enabled }, set: { _ in model.toggleOnlineSource(source) })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.url?.lastPathComponent ?? source.urlString).lineLimit(1)
                                Text(source.urlString).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Button { model.removeOnlineSource(source) } label: {
                            Image(systemName: "trash").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).help("移除音源")
                    }
                }
                HStack {
                    TextField("https://…/source.js", text: $url)
                        .textFieldStyle(.roundedBorder)
                    Button("添加") {
                        model.addOnlineSource(url); if model.error == nil { url = "" }
                    }.disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Section("播放") {
                Text("在线歌曲使用系统网络播放器边缓冲边播放，不写入本地曲库。当前版本在线播放不经过桌面版十段 EQ 和跨曲淡入。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}
