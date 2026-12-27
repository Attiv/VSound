using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Win32;

namespace VSound;

public partial class MainWindow
{
    private readonly Dictionary<string, OnlineSong> streams = [];
    private CancellationTokenSource? scriptImport;
    private CancellationTokenSource? onlineRequest, cloudRequest;
    private CloudDrive? drive;
    private readonly List<CloudEntry> folders = [];

    private void LoadSettings()
    {
        Appearance.SelectedIndex = library.Theme;
        Resume.IsChecked = library.ResumePosition;
        Platform.SelectedIndex = library.SearchPlatform;
        RefreshSources();
        GoogleId.Text = library.GoogleClientId;
        DropboxId.Text = library.DropboxKey;
        var version = typeof(MainWindow).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>();
        VersionLabel.Text = $"维音 · VSound {version?.InformationalVersion.Split('+')[0]}   /   Windows x64";
        ApplySettings();
    }

    private void ApplySettings()
    {
#pragma warning disable WPF0001 // WPF marks programmatic Fluent theme switching as experimental.
        Application.Current.ThemeMode = library.Theme switch
        {
            1 => ThemeMode.Light, 2 => ThemeMode.Dark, _ => ThemeMode.System
        };
#pragma warning restore WPF0001
        OnlineInfo.Text = $"输入歌名或歌手，按回车搜索 · {((ComboBoxItem)Platform.SelectedItem).Content}";
    }

    private void ChangeSettings(object sender, RoutedEventArgs e)
    {
        if (!ready) return;
        library.Theme = Appearance.SelectedIndex;
        library.ResumePosition = Resume.IsChecked == true;
        library.SearchPlatform = Platform.SelectedIndex;
        ApplySettings();
        Save();
    }

    private void ClearRecent(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show(this, "清空最近播放记录？不会删除音乐文件。", "维音", MessageBoxButton.YesNo,
            MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        library.Recent.Clear();
        Save();
        Status.Text = "已清空最近播放";
    }

    private void OpenDataFolder(object sender, RoutedEventArgs e)
    {
        try
        {
            var folder = Directory.CreateDirectory(Path.GetDirectoryName(StateFile)!);
            Process.Start(new ProcessStartInfo(folder.FullName) { UseShellExecute = true });
        }
        catch (Exception error) { Status.Text = error.Message; }
    }

    private void OnlineKey(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || e.IsRepeat) return;
        e.Handled = true;
        if (sender == ScriptUrl) AddSource(AddScript, e);
        else if (sender == SourceUrl) OpenSource(sender, e);
        else SearchOnline(sender, e);
    }

    private void SearchOnline(object sender, RoutedEventArgs e)
    {
        var query = OnlineQuery.Text.Trim();
        if (query.Length == 0) { OnlineInfo.Text = "请先输入歌名或歌手。"; return; }
        if (Uri.TryCreate(query, UriKind.Absolute, out _))
        {
            OnlineInfo.Text = "请把音频地址粘贴到下方的「我的在线音源」。";
            return;
        }
        var platform = library.SearchPlatform;
        LoadOnline(async token =>
        {
            var (songs, failures) = await Online.Search(query, platform, token);
            return (songs, failures == 0 ? "" : $" · {failures} 个平台未响应");
        });
    }

    private void OpenSource(object sender, RoutedEventArgs e)
    {
        string url = SourceUrl.Text.Trim();
        LoadOnline(async token => (await Online.Source(url, token), " · 双击播放"));
    }

    private void OpenPlaylist(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFileDialog { Filter = "在线歌单|*.m3u;*.m3u8", Title = "导入 HTTPS 歌单" };
        if (picker.ShowDialog(this) != true) return;
        LoadOnline(async token =>
        {
            if (new FileInfo(picker.FileName).Length > 2 * 1024 * 1024) throw new InvalidDataException("歌单不能超过 2 MB。");
            return (Online.Playlist(await File.ReadAllTextAsync(picker.FileName, token)), " · 双击播放");
        });
    }

    private async void LoadOnline(Func<CancellationToken, Task<(List<OnlineSong>, string)>> load)
    {
        onlineRequest?.Cancel();
        using var operation = new CancellationTokenSource();
        onlineRequest = operation;
        OnlineInfo.Text = "正在加载…";
        Results.Visibility = OnlineEmpty.Visibility = Visibility.Collapsed;
        Results.ItemsSource = null;
        try
        {
            var (songs, note) = await load(operation.Token);
            if (operation.IsCancellationRequested) return;
            Results.ItemsSource = songs;
            OnlineInfo.Text = (songs.Count == 0 ? "未找到歌曲，请换个关键词" : $"找到 {songs.Count} 首歌曲") + note;
        }
        catch (Exception error) when (!operation.IsCancellationRequested)
        {
            OnlineInfo.Text = error is InvalidDataException ? error.Message : "无法加载，请检查网络、链接或歌单格式。";
        }
        catch (Exception) when (operation.IsCancellationRequested) { }
        finally
        {
            if (onlineRequest == operation)
            {
                onlineRequest = null;
                Results.Visibility = Results.Items.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
                OnlineEmpty.Visibility = Results.Items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            }
        }
    }

    private void ResultAction(object sender, RoutedEventArgs e) => ActivateSong((OnlineSong)((Button)sender).DataContext);

    private void ResultKey(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || Results.SelectedItem is not OnlineSong song || Keyboard.FocusedElement is Button) return;
        e.Handled = true;
        ActivateSong(song);
    }

    private void OpenResult(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left && e.OriginalSource is DependencyObject target &&
            ItemsControl.ContainerFromElement(Results, target) is DataGridRow { Item: OnlineSong song } &&
            Results.CurrentColumn is not DataGridTemplateColumn) ActivateSong(song);
    }

    private void ActivateSong(OnlineSong song)
    {
        if (song.Address == null && !library.Sources.Any(s => s.Enabled))
        {
            ShowSources();
            ScriptStatus.Text = "请先添加或启用音源，再回到「在线音乐」播放。";
            return;
        }
        var order = new List<string>();
        foreach (OnlineSong item in Results.Items)
        {
            string key = item.Key;
            streams[key] = item;
            byPath.TryAdd(key, new(key, item.Title, item.Artist, item.Album.Length > 0 ? item.Album : item.Platform, item.Duration));
            order.Add(key);
        }
        Queue.Start(song.Key, order);
        OpenCurrent();
    }

    private void ShowSources(object? sender = null, RoutedEventArgs? e = null)
    {
        SettingsPage.IsSelected = true;
        ScriptUrl.Focus();
        SourceSettings.BringIntoView();
    }

    private void RefreshSources()
    {
        resolving?.Cancel();
        int enabled = library.Sources.Count(s => s.Enabled);
        ManageSources.Content = enabled == 0 ? "添加音源" : $"音源 · {enabled}";
        SourceHint.Text = enabled == 0 ? "添加 LX 音源后，双击搜索结果即可播放。" : "双击播放，当前音源不可用时自动换源。";
        ScriptStatus.Text = enabled == 0 ? "尚未启用音源" : $"已启用 {enabled} 个音源，按下方顺序尝试。";
        ScriptList.ItemsSource = library.Sources.ToList();
    }

    private async void AddSource(object sender, RoutedEventArgs e)
    {
        if (scriptImport != null) return;
        bool local = sender == ImportScript;
        string location = ScriptUrl.Text.Trim();
        if (local)
        {
            var picker = new OpenFileDialog { Filter = "LX 音源|*.js", Title = "导入 LX 音源" };
            if (picker.ShowDialog(this) != true) return;
            location = picker.FileName;
        }
        else if (!Uri.TryCreate(location, UriKind.Absolute, out var uri) || !Online.Valid(uri))
        {
            ScriptStatus.Text = "请输入不含账号密码的 HTTPS 脚本地址。";
            return;
        }
        if (MessageBox.Show(this, "要运行并保存这个脚本吗？它可以向外部服务器发送网络请求。请只导入你信任且有权使用的音源。",
            "添加 LX 音源", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        using var operation = new CancellationTokenSource();
        scriptImport = operation;
        SourceImport.IsEnabled = false;
        ScriptStatus.Text = "正在验证音源…";
        try
        {
            var source = await LxSource.Import(location, local, operation.Token);
            if (!ready) return;
            int found = library.Sources.FindIndex(s => s.Script == source.Script);
            if (found >= 0) library.Sources[found] = source;
            else library.Sources.Add(source);
            ScriptUrl.Clear();
            RefreshSources();
            Save();
            ScriptStatus.Text = $"已启用 {source.Name}，可回到「在线音乐」双击播放。";
        }
        catch (Exception error)
        {
            ScriptStatus.Text = error is InvalidDataException ? error.Message : "无法加载音源，请检查脚本、网络和文件大小（最多 2 MB）。";
        }
        finally { SourceImport.IsEnabled = true; scriptImport = null; }
    }

    private void ToggleSource(object sender, RoutedEventArgs e)
    {
        var source = (LxSource)((CheckBox)sender).DataContext;
        library.Sources[library.Sources.IndexOf(source)] = source with { Enabled = !source.Enabled };
        RefreshSources();
        Save();
    }

    private void RemoveSource(object sender, RoutedEventArgs e)
    {
        library.Sources.Remove((LxSource)((Button)sender).DataContext);
        RefreshSources();
        Save();
    }

    private void GoToSettings(object sender, RoutedEventArgs e)
    {
        SettingsPage.IsSelected = true;
        GoogleId.Focus();
        CloudSettings.BringIntoView();
    }

    private void SaveDriveSettings(object sender, RoutedEventArgs e)
    {
        library.GoogleClientId = GoogleId.Text.Trim();
        library.DropboxKey = DropboxId.Text.Trim();
        Save();
        CloudPage.IsSelected = true;
    }

    private void ConnectDrive(object sender, RoutedEventArgs e)
    {
        bool google = sender == GoogleConnect;
        string id = google ? library.GoogleClientId : library.DropboxKey;
        if (id.Length == 0) { GoToSettings(sender, e); if (!google) DropboxId.Focus(); return; }
        string secret = google ? GoogleSecret.Password : "";
        if (google) GoogleSecret.Clear();
        CloudTask(async token =>
        {
            CloudInfo.Text = "请在浏览器中授权，只读访问网盘。";
            var connected = await CloudDrive.Connect(google, id, secret, token);
            drive = connected;
            await Browse(connected.Root, false, token);
        });
    }

    private void DisconnectDrive(object sender, RoutedEventArgs e)
    {
        drive = null;
        folders.Clear();
        CloudList.ItemsSource = null;
        CloudInfo.Text = "已断开连接，已导入的音乐保留在电脑上。";
        UpdateCloudControls();
    }

    private void UpdateCloudControls()
    {
        bool busy = cloudRequest != null;
        ConnectBar.Visibility = !busy && drive == null ? Visibility.Visible : Visibility.Collapsed;
        CloudActions.Visibility = !busy && drive != null ? Visibility.Visible : Visibility.Collapsed;
        StopCloud.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        CloudList.Visibility = folders.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        CloudList.IsEnabled = !busy;
        CloudUp.IsEnabled = folders.Count > 1;
        SyncedFolder.IsEnabled = !busy && scan == null;
    }

    private void CancelDrive(object sender, RoutedEventArgs e) => cloudRequest?.Cancel();

    private async void CloudTask(Func<CancellationToken, Task> task)
    {
        if (cloudRequest != null || !ready) return;
        using var operation = new CancellationTokenSource();
        operation.CancelAfter(TimeSpan.FromMinutes(30));
        cloudRequest = operation;
        UpdateCloudControls();
        try { await task(operation.Token); }
        catch (OperationCanceledException) { CloudInfo.Text = operation.IsCancellationRequested ? "已取消或超时。" : "请求超时，请重试。"; }
        catch (HttpRequestException e)
        {
            if ((int?)e.StatusCode == 401) DisconnectDrive(this, new RoutedEventArgs());
            CloudInfo.Text = $"网盘请求失败（{e.StatusCode?.ToString() ?? "网络异常"}），请检查授权后重试。";
        }
        catch (Exception e)
        {
            CloudInfo.Text = e is IOException or InvalidDataException ? e.Message : "连接失败，请检查应用 ID、回调端口和账号权限。";
        }
        finally
        {
            if (folders.Count == 0) drive = null;
            cloudRequest = null;
            UpdateCloudControls();
        }
    }

    private async Task Browse(CloudEntry folder, bool up, CancellationToken token)
    {
        CloudInfo.Text = "正在读取目录…";
        var entries = await drive!.List(folder.Id, token);
        if (up) folders.RemoveAt(folders.Count - 1);
        else folders.Add(folder);
        CloudList.ItemsSource = entries;
        CloudInfo.Text = string.Join("  /  ", folders.Select(item => item.Name)) + $"   ·   {entries.Count} 项";
    }

    private void ParentFolder(object sender, RoutedEventArgs e)
    {
        if (folders.Count > 1) CloudTask(token => Browse(folders[^2], true, token));
    }

    private void CloudKey(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || CloudList.SelectedItem is not CloudEntry entry || Keyboard.FocusedElement is Button) return;
        e.Handled = true;
        ActivateCloud(entry);
    }

    private void OpenCloudItem(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left && e.OriginalSource is DependencyObject target &&
            ItemsControl.ContainerFromElement(CloudList, target) is ListBoxItem { Content: CloudEntry entry }) ActivateCloud(entry);
    }

    private void CloudItemAction(object sender, RoutedEventArgs e) => ActivateCloud((CloudEntry)((Button)sender).DataContext);

    private void ActivateCloud(CloudEntry entry)
    {
        if (entry.Folder) CloudTask(token => Browse(entry, false, token));
        else Download([entry]);
    }

    private void DownloadFolder(object sender, RoutedEventArgs e)
    {
        var files = CloudList.Items.OfType<CloudEntry>().Where(item => !item.Folder).ToList();
        if (files.Count == 0) { CloudInfo.Text = "当前目录没有可导入的音频。"; return; }
        if (MessageBox.Show(this, $"下载当前目录中的 {files.Count} 首歌曲？不含子目录。", "维音",
            MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes) Download(files);
    }

    private void Download(List<CloudEntry> files)
    {
        if (scan != null) { CloudInfo.Text = "请等待本地导入完成。"; return; }
        CloudTask(async token =>
        {
            string cache = Path.Combine(Path.GetDirectoryName(StateFile)!, "CloudMusic");
            var names = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var file in files)
            {
                token.ThrowIfCancellationRequested();
                CloudInfo.Text = $"下载 {names.Count + 1} / {files.Count} · {file.Name}";
                string path = await drive!.Download(file, cache, token);
                names[path] = file.Name;
            }
            if (scan != null) { CloudInfo.Text = "下载完成。请在本地导入结束后重新导入此目录。"; return; }
            CloudInfo.Text = $"已下载 {names.Count} 首歌曲。";
            await Import(names.Keys.ToArray(), cloudNames: names);
        });
    }
}
