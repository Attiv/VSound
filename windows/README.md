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
- 扫描 MP3、FLAC、WAV、M4A、M4B、AAC、WMA、AIFF、OGG 和 Opus。实际播放和标签读取取决于本机媒体组件与解码器，部分格式可能需要额外的系统扩展。暂不提供均衡器和歌词。

## 在线音乐

1. 点「在线音乐 → 添加音源」或「设置 → LX 在线音源」。粘贴你有权使用的 LX 脚本 HTTPS 地址，或导入本地 UTF-8 `.js` 文件（最多 2 MB）。确认后立即运行并保存该版本。可在列表中启用、停用或移除；更新时移除旧版再导入。
2. 回到「在线音乐」，输入歌名或歌手后按回车。默认查询网易云、QQ 音乐、酷我和酷狗的歌曲信息。可在设置中指定搜索平台。平台接口限流或改变时，仍会显示其他平台的结果。
3. 双击搜索结果，按回车或点「播放」，由已启用的音源按添加顺序返回音频地址，直接在维音内播放。失败时尝试下一音源，再尝试队列内其他平台同名、同歌手、时长相近的歌曲。在线歌曲可切歌、随机和循环，退出后不恢复、不支持收藏。

Windows 不预装第三方脚本。脚本可以联网、接收所选歌曲信息，内容随设置明文保存在本地曲库和备份里。请只导入可信、不含私人凭据的脚本。支持 LX 的 `inited`、`request`、`musicUrl`（请求 320k）、定时器及 HTTPS GET/POST；脚本下载和接口请求不跟随重定向，音频地址须为 HTTPS。依赖其他接口的脚本不一定兼容。

不使用脚本时，在「我的在线音源」中粘贴自己有权使用的 HTTPS 音频或歌单地址，也可以导入包含 HTTPS 链接的本地 UTF-8 M3U/M3U8 歌单（最多 2 MB、2,000 项）。双击结果在维音播放。直接输入的链接和动态解析出的地址仅在本次运行中使用。

## 网盘音乐

- **已同步到电脑**：在 OneDrive、Google Drive 或 Dropbox 客户端中将目录设为离线可用，等待同步完成，然后选择「添加同步文件夹」。无需注册应用。
- **连接账号**：在「设置 → 网盘授权」填写 Google 桌面应用 Client ID 或 Dropbox App key，点击「保存配置并进入网盘」。如需 Google Client Secret，请在连接前输入。应用和权限配置见[网盘说明](https://github.com/Attiv/VSound/blob/main/docs/CLOUD_STORAGE.md)，回调地址为 `http://127.0.0.1:53682/oauth/callback`。本包不含预注册的网盘应用 ID。
- 通过系统浏览器授权只读访问后，进入目录，选择单首「导入」或「导入当前目录」（不含子目录）。音频缓存在 `%LOCALAPPDATA%\VSound\CloudMusic`，会占用本机磁盘空间。移除索引、退出或断开连接不会删除已下载的文件。
- 应用只持久化公开 ID，令牌仅保留在内存。切换账号或授权过期时请重新连接。Windows 版不使用 macOS 钥匙串或后台刷新令牌。

## 设置

按 `Ctrl+,` 或点击侧栏「设置」，可切换系统、浅色和深色外观，选择是否恢复播放进度、指定在线搜索平台、配置网盘、打开本地数据目录和清空最近播放记录。

## 快捷键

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
