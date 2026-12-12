# 维音移动版

这是两个离线优先的原生应用，不是桌面端的远程控制器。Mac、iOS、Android 曲库分别保存在各自设备，导入一次后，原文件移动、连接断开或应用重启都不影响已复制的歌曲。初次打开无须授予整个设备的音乐权限。

| 平台 | 源码与底层 | 最低版本 |
| --- | --- | --- |
| iOS/iPadOS | `Sources/VSoundiOS`，SwiftUI + AVFoundation/MediaPlayer；复用桌面 `Track`、`LibraryScanner`、FLAC 标签与 `PlaybackQueue` | iOS/iPadOS 16 |
| Android | `android`，原生界面 + 系统 MediaPlayer、MediaSession 与媒体播放前台服务，无第三方运行时依赖 | Android 8.0 |

## 怎么使用

1. 打开曲库，选择「导入」或「文件夹」，在系统文件选择器选择音乐。若文件来自网盘的文件提供器，系统可能先需下载其内容；应用本身不登录网盘，也不上传文件。
2. 点歌曲立即播放。使用搜索、收藏和队列管理歌曲；歌曲菜单可将它放到下一首。底部小播放器可打开封面、进度、上一首/下一首、循环和随机控制。
3. 播放时可切换到别的 App，并使用系统播放控件；来电或音频焦点有变化时遵从系统，断开耳机时暂停。重启只恢复本地曲库、队列和进度，不自动出声。

移动版目前没有桌面版的直接网盘 OAuth、歌词联网、十段 EQ、响度增强或全局快捷键。音频格式以设备系统解码器为准，跨设备建议选 MP3、AAC、FLAC 或 WAV。锁屏可显示正在播放的标题和歌手，这是提供系统媒体控制所需的本机信息；没有上传、分析或遥测。Android 不声明联网或广泛文件权限，也不参与自动备份；iOS 导入目录不纳入 iCloud 设备备份。复制歌曲会占用设备空间，卸载会移除应用中的副本，不改原件。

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
gradle -p android :app:testDebugUnitTest
```

调试 APK 位于 `android/app/build/outputs/apk/debug/app-debug.apk`。可在 Android Studio 模拟器运行，或在自己启用调试的手机上安装。没有 Play Store 发布或正式签名。

## 本机验证

所有移动验证使用本地合成的 WAV，不需要个人曲库。

- macOS：原有 `VSound` Release 构建、SwiftPM 60 项测试通过。
- iOS：iPhone 模拟器空曲库启动、复制后离线解码、去重、真实播放进度、队列恢复、系统音频会话与 Now Playing 状态通过。未验证实体 iPhone 的锁屏按钮、来电和蓝牙摘戴行为。
- Android：真实系统文件选择器导入两首歌，退到桌面继续播放，熄屏时系统媒体暂停、继续和下一首可用，删除源文件并重启 App 后仍能播放本地副本。队列单元测试通过；未在实体 Android 手机验证厂商省电策略。

两端均只做本机构建，没有签名发布。

## 系统实现参考

- [Apple：配置应用的媒体播放](https://developer.apple.com/documentation/avfoundation/configuring-your-app-for-media-playback)
- [Apple：播放音频会话](https://developer.apple.com/documentation/AVFAudio/AVAudioSession/Category-swift.struct/playback)
- [Android：媒体播放前台服务类型](https://developer.android.com/about/versions/14/changes/fgs-types-required)
- [Android：使用存储访问框架访问文档](https://developer.android.com/training/data-storage/shared/documents-files)
