# 维音移动版

iOS 和 Android 都可以离线播放已导入的音乐，也可以直接搜索和播放在线歌曲。Mac、iOS、Android 曲库分别保存在各自设备，原文件移动、连接断开或应用重启都不影响已复制的歌曲。初次打开无须授予整个设备的音乐权限。

| 平台 | 源码与底层 | 最低版本 |
| --- | --- | --- |
| iOS/iPadOS | `Sources/VSoundiOS`，SwiftUI、AVPlayer、JavaScriptCore；与 Mac 共用在线搜索、音源解析和播放队列 | iOS/iPadOS 16 |
| Android | `android`，系统 MediaPlayer、MediaSession、媒体播放前台服务；使用系统 WebView 的 Web Worker 运行音源脚本 | Android 8.0 |

## 在线音乐

1. 打开「在线音乐」，输入歌名或歌手，按搜索键。应用向网易云音乐、QQ 音乐、酷我和酷狗发送关键词，各平台分别返回结果。
2. 点选一首歌开始播放。选歌时的搜索结果组成临时队列，可以切歌、暂停、随机播放或循环。重新搜索不会替换正在播放的队列，直到点选新结果。
3. 如需切换音源，打开「在线音乐 → 音源」。可以启用、停用、删除音源，添加 HTTPS 脚本链接，或导入不超过 2 MB 的 UTF-8 `.js` 文件。新音源排在最前面，重新点歌后按列表顺序尝试已启用的音源。

移动端支持 LX Music 兼容脚本的 `musicUrl` 请求。音源解析失败、播放链接失效或持续缓冲超时，应用会尝试下一个已启用的音源。全部失败时，可换一个平台的搜索结果，或检查网络和音源设置。Android 还需确保系统 WebView 可用。

在线歌曲不会加入本地曲库或收藏。切到在线播放前的本地队列和位置会保留，重启后恢复为暂停。想切回本地播放，直接点选「曲库」中的歌曲。

**联网与隐私：** 搜索和播放使用第三方服务，曲目可用性随平台和音源变化。播放时，音源脚本会收到所选歌曲的平台、编号、歌名、歌手、专辑和时长，可通过 HTTPS 发起网络请求。远程脚本可能更新，请只启用可信音源，播放有权访问的内容。应用不会向脚本提供本地音乐文件、路径或曲库列表。

## 本地曲库

1. 打开曲库，选择「导入」或「文件夹」，在系统文件选择器选择音乐。若文件来自网盘的文件提供器，系统可能先需下载其内容；应用本身不登录网盘，也不上传文件。
2. 点歌曲立即播放。使用搜索、收藏和队列管理歌曲；歌曲菜单可将它放到下一首。底部小播放器可打开封面、进度、上一首/下一首、循环和随机控制。
3. 播放时可切换到别的 App，并使用系统播放控件；来电或音频焦点有变化时遵从系统，断开耳机时暂停。重启只恢复本地曲库、队列和进度，不自动出声。

移动版目前没有桌面版的直接网盘 OAuth、歌词联网、十段 EQ、响度增强或全局快捷键。音频格式以设备系统解码器为准，跨设备建议选 MP3、AAC、FLAC 或 WAV。锁屏可显示正在播放的标题和歌手。Android 声明 `INTERNET` 权限用于在线音乐，不申请广泛文件访问权限，关闭了自动备份；iOS 导入目录不纳入 iCloud 设备备份。复制歌曲会占用设备空间，卸载会移除应用中的副本，不改原件。

## Xcode 运行 iOS

在仓库根目录执行：

```zsh
xcodegen generate
xcodebuild -project VSound.xcodeproj -scheme VSoundiOS -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/ios-mobile \
  CODE_SIGNING_ALLOWED=NO build
```

直接在 Xcode 选 **VSoundiOS** scheme 和可用 iPhone/iPad 模拟器运行。连接真实 iPhone 时用你自己的 Apple 开发团队签名；这里只做本地开发构建，未上传 TestFlight。模拟器单元测试选同一 scheme 执行 `Product → Test`，使用生成的 WAV，不需要个人曲库。

## Android 构建

在 Android Studio 打开 `android/`，使用 JDK 17 和 Android SDK 36。CLI 可使用 Gradle 8.13：

```sh
gradle -p android :app:assembleDebug
gradle -p android :app:testDebugUnitTest :app:lintDebug
```

调试 APK 位于 `android/app/build/outputs/apk/debug/app-debug.apk`。可在 Android Studio 模拟器运行，或在自己启用调试的手机上安装。没有 Play Store 发布或正式签名。

## 本机验证

单元测试使用合成 WAV、内存中的脚本和模拟平台响应，无须个人曲库或第三方账号。在线功能可用以下步骤在模拟器复验：

1. 导入本地歌曲，播放几秒后暂停，记下进度。
2. 搜索 `Mozart`，用默认音源点播，确认播放进度推进。切到后台，尝试系统暂停、继续和下一首。
3. 将返回失效 HTTPS 链接的测试音源放在有效音源前，确认可自动切换。在缓冲时暂停或切歌，确认旧请求不会重新开始播放。停用全部音源后再点歌，应提示启用音源。
4. 重新启动应用，检查恢复的本地歌曲、进度和暂停状态。

两端已在模拟器验证在线搜索、默认音源播放和失效链接切换。实体设备的锁屏、来电、蓝牙和厂商省电策略仍需真机验证。未签名发布。

## 系统实现参考

- [Apple：配置应用的媒体播放](https://developer.apple.com/documentation/avfoundation/configuring-your-app-for-media-playback)
- [Apple：播放音频会话](https://developer.apple.com/documentation/AVFAudio/AVAudioSession/Category-swift.struct/playback)
- [Android：媒体播放前台服务类型](https://developer.android.com/about/versions/14/changes/fgs-types-required)
- [Android：使用存储访问框架访问文档](https://developer.android.com/training/data-storage/shared/documents-files)
