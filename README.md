# 维音 · VSound

离线优先的本地音乐播放器。提供 macOS、iOS/iPadOS、Android 和 Windows x64 预览版，各端曲库独立保存。

## Windows x64 预览版

从 [Releases](https://github.com/Attiv/VSound/releases) 中选择 **VSound Windows x64**，下载 `VSound-windows-x64.zip`，解压后运行 `VSound.exe`，无需安装 .NET。支持本地播放、搜索、收藏、队列和进度恢复，功能范围见 [Windows 说明](windows/README.md)。

## macOS 运行

macOS 版采用 SwiftUI 界面、AVAudioEngine 播放引擎，无第三方运行时依赖。

需要 macOS 14 或更新版本、完整 Xcode，以及 XcodeGen（`brew install xcodegen`）。

```bash
zsh scripts/build.sh --run
```

构建后的应用位于 `build/VSound.app`，显示名称为“维音”，可以复制到“应用程序”。也可直接用 Xcode 打开 `VSound.xcodeproj` 运行。未使用开发者证书签名和公证，当前构建用于本机运行。

## 移动端

仓库也提供 iOS/iPadOS 16+（Xcode 的 `VSoundiOS` scheme）和 Android 8.0+（`android/`）原生版本。两端都支持本地导入、收藏、后台媒体控制和在线搜索播放。打开「在线音乐」输入歌名或歌手，点选结果即可播放；在「音源」中可添加 HTTPS 链接或导入可信的 LX Music 兼容脚本。在线队列临时生效，各设备独立保存本地曲库和进度。详见[移动端说明](docs/MOBILE.md)。

## 功能

- 选择或拖入音乐文件夹，递归扫描子目录，建立索引，不移动或修改原始音频。
- 在访达中右键音频文件选择“打开方式 → 维音”，或把文件拖到窗口、Dock 图标，直接开始播放，不需要先导入文件夹。
- Google Drive / Dropbox 官方 OAuth 连接、文件夹浏览和递归下载，连同同名 LRC 加入本地曲库；也可导入桌面网盘客户端已同步的文件夹。
- 在「在线音乐」搜索并流式播放歌曲，在「设置 → 在线音源」管理 LX Music 兼容音源。搜索会向音乐平台发送关键词，播放时音源脚本可获取所选歌曲信息并访问网络。
- 歌曲、专辑、歌手、文件夹、收藏、最近播放视图，支持搜索、播放队列和下一首播放。
- 播放、暂停、拖动进度、音量、顺序播放、单曲循环、列表循环和随机播放；随机一轮内不重复，支持播放历史。
- 系统媒体控制、可录制的全局快捷键、迷你播放器和正在播放视图。
- 真正接入音频链路的十段 EQ：原声、哈曼卡顿风格、流行、人声、摇滚、爵士、古典、电子、深夜，以及可保存的自定义预设。
- 同目录 LRC、内嵌歌词、手动导入、逐行高亮、点击跳转、时间偏移、联网搜索匹配、缓存和导出。
- 记住曲库、队列、播放位置、收藏和音效；重启恢复暂停状态，不自动出声。

支持扫描 MP3、MP2、M4A/M4B/M4R、AAC、FLAC、ALAC、WAV/W64、AIFF/AIFC、CAF、AU/SND、AC3/EAC3、OGG/Opus，最终可播放性取决于系统解码器与文件是否有效。读取内嵌标题、歌手、专辑、音轨号与封面：FLAC 的 Vorbis Comment/PICTURE、MP3 ID3 和 M4A 标签均可识别，缺少内嵌封面时使用同目录 `cover.jpg` 等图片。macOS 14 及以上原生支持 FLAC 与 ALAC；OGG/Opus 等容器需要较新的系统解码器。APE、WMA、DSD 等没有系统解码器的格式暂不支持，建议先转换为 FLAC。文件夹新增内容后使用 `⌘R` 重新扫描。符号链接不会被当成额外音乐导入。

从访达打开的单个文件会作为本次会话的播放队列直接播放，不会写入曲库；需要长期保留时，仍请把它所在的文件夹添加到曲库。

## 快捷键

| 操作 | 应用内 | 默认全局快捷键 |
| --- | --- | --- |
| 播放 / 暂停 | Space | ⌃⌥⌘ Space |
| 上一首 | ⌘← | ⌃⌥⌘← |
| 下一首 | ⌘→ | ⌃⌥⌘→ |
| 添加文件夹 | ⌘O | — |
| 打开音乐文件 | ⇧⌘O | — |
| 重新扫描 | ⌘R | — |
| 均衡器 | ⌘E | — |
| 网盘音乐 | ⇧⌘D | — |
| 迷你播放器 | ⇧⌘M | — |

全局快捷键可在“设置 → 快捷键”修改；冲突会显示提示。关闭窗口后播放继续，通过 Dock 图标重新打开，使用 `⌘Q` 退出。

## 网盘音乐

侧栏“在线来源”、工具栏云图标或 `⇧⌘D` 打开网盘窗口。连接后进入音乐目录，选择“导入当前文件夹”，下载完成即可使用现有 EQ、歌词、播放队列和快捷键离线聆听。相同版本的文件会复用缓存，支持取消后重新导入。

直接连接账号需要维护者为维音配置 Google Desktop OAuth Client ID / Dropbox App key；未配置的构建会显示说明并禁用连接按钮，普通用户无需自行注册开发者应用。一次性配置、权限和发布要求见 [网盘接入说明](docs/CLOUD_STORAGE.md)。

没有应用 ID 时，可以直接选择“添加已同步的网盘文件夹…”，导入 Google Drive、Dropbox、OneDrive 或 iCloud Drive 客户端已同步到本机的音乐目录。应用不主动下载这些客户端的占位文件，请先在对应客户端中选择离线可用。

直接连接仅请求读取和下载权限，令牌保存在 macOS 钥匙串。下载的音乐保存在应用数据目录的 `CloudMusic/` 中；断开账号或从曲库移除目录不会删除缓存。当前不包含边下边播、自动同步、上传或远端删除。

## 音效说明

“哈曼卡顿风格”为自主设计的听感模拟，不是品牌官方预设，不包含或宣称实现 Logic 7、Clari-Fi 等专有算法，也不等同于针对指定耳机测量生成的哈曼曲线校正。

自动增益空间根据正向频段增益预留前级余量，开启提升型预设后音量可能减小。它用于降低 EQ 导致的削波风险，不是响度归一化，也不是硬件音箱仿真。手动关闭自动余量时请注意音量和失真。

## 歌词与隐私

自动联网匹配歌词默认关闭。在歌词面板选择“联网匹配歌词”或在设置中开启后，应用向 [LRCLIB](https://lrclib.net/docs) 发送歌名、歌手、专辑与时长，不上传音乐、文件路径或曲库数据库。手动搜索只发送输入的查询文本。歌词缺失或联网失败不会阻断播放；服务限流时不自动重试。

为兼容早期版本，更名后保留原有沙箱标识与数据目录。应用索引、歌词与封面缓存仍保存在 Application Support/LocalMusic 下，可在设置中打开。沙箱版本的实际路径位于 `~/Library/Containers/app.localmusic.player/Data/Library/Application Support/LocalMusic/`。导入的文件夹通过 security-scoped bookmarks 保留访问权；移走文件夹或撤销权限后可能需要重新选择。

## 开发与验证

```bash
swift test
xcodegen generate
xcodebuild -project VSound.xcodeproj -scheme VSound -configuration Debug -derivedDataPath .build/xcode build
graphify update .
```

`Sources/MusicCore` 包含播放、队列、扫描、歌词、音效、网盘授权与下载缓存和持久化。`Sources/VSound` 包含界面、系统集成与应用状态。测试使用临时目录、合成音频、模拟 HTTP 和本机回环，不读取个人曲库或网盘账号。
