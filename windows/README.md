# 维音 · VSound for Windows

Windows x64 本地音乐播放器预览版。目标为 Windows 10（内部版本 19041 及以上）和 Windows 11。使用 WPF 和 Windows 系统媒体引擎，压缩包内已包含 .NET 运行环境。

## 运行

1. 在 [GitHub Releases](https://github.com/Attiv/VSound/releases) 中打开 Windows x64 预览版，下载 `VSound-windows-x64.zip`，而不是源码压缩包。可用 PowerShell 的 `Get-FileHash .\VSound-windows-x64.zip -Algorithm SHA256` 与同一版本的 `SHA256SUMS.txt` 核对。
2. 解压到可写目录，双击 `VSound.exe`。预览版尚未使用代码签名证书，Windows 可能提示未知发布者。
3. 点击「添加文件」「添加文件夹」，或把文件和文件夹拖入窗口。双击歌曲开始播放。也可以在应用未启动时把音频文件拖到 `VSound.exe` 上打开。

## 功能范围

- 递归扫描子目录，跳过符号链接、目录联接和重复路径。再次添加同一目录可导入新增文件。只记录路径，不复制、改写或删除原音乐文件。
- 支持按歌曲、歌手、专辑和文件名搜索，点击列标题排序，使用爱心收藏。双击歌曲按当前列表顺序创建队列；在「播放队列」中双击可直接跳转。支持下一首播放、随机、顺序、单曲循环和列表循环。
- 进度条可拖动，音量单独调节。正常关闭后恢复曲库、收藏、最近播放、队列、音量和播放位置，重新启动不会自动出声。
- 扫描 MP3、FLAC、WAV、M4A、M4B、AAC、WMA、AIFF、OGG 和 Opus。实际播放和标签读取取决于本机媒体组件与解码器，部分格式可能需要额外的系统扩展。暂不提供其他平台的在线音源、网盘、均衡器和歌词。

| 快捷键 | 操作 |
| --- | --- |
| Ctrl+O / Ctrl+Shift+O | 添加文件 / 添加文件夹 |
| Ctrl+F / Esc | 搜索 / 清空搜索 |
| Enter / 空格 | 播放所选歌曲 / 播放或暂停 |
| Ctrl+← / Ctrl+→ | 上一首 / 下一首 |
| Delete | 在队列中移出队列；在曲库中确认后移除索引，不删除文件 |

曲库保存在 `%LOCALAPPDATA%\VSound\library.json`，包含本地文件路径。保存时上一份文件保留为 `library.json.bak`。若读取失败，本次运行不覆盖原文件；恢复前请先关闭程序并备份这两个文件。反馈问题时请勿直接公开曲库文件。

## 开发和发布

在仓库根目录使用 .NET 10 SDK。核心逻辑检查不依赖 Windows；启动界面和实际播放需在 Windows 上验证。

```powershell
dotnet run --project windows/Tests -c Release
dotnet publish windows/VSound -c Release -r win-x64 --self-contained true -o artifacts/windows
.\artifacts\windows\VSound.exe
```

在 GitHub Actions 中手动运行 `Windows Release`（仅 `main`）。工作流验证 Windows 系统能打开和解码合成 WAV、MP3，再启动解压后的程序检查导入、搜索、窗口尺寸和退出保存。仅当运行器没有声卡且明确报告音频输出不可用时，跳过播放进度、暂停和恢复检查。通过后创建独立预发布版及 SHA-256 校验文件，不替换 macOS 的正式版。该检查不能代替实体设备试听。
