using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using Microsoft.Win32;
using Windows.Storage;

namespace VSound;

public partial class MainWindow : Window
{
    private static readonly string StateFile = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VSound", "library.json");
    private Library library = new();
    private PlaybackQueue Queue => library.Queue;
    private Dictionary<string, Track> byPath = new(StringComparer.OrdinalIgnoreCase);
    private Mutex? instance;
    private CancellationTokenSource? scan;
    private bool ready;
    private bool readOnly;

    public MainWindow() => InitializeComponent();

    private async void WindowLoaded(object sender, RoutedEventArgs e)
    {
        instance = new Mutex(false, @"Local\Attiv.VSound", out bool first);
        if (!first)
        {
            MessageBox.Show(this, "维音已经在运行。请将音乐文件拖入已打开的窗口。", "维音");
            Close();
            return;
        }
        try
        {
            library = await Task.Run(() => Library.Load(StateFile));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException or ArgumentException)
        {
            readOnly = true;
            MessageBox.Show(this, $"无法读取曲库。本次更改不会写入磁盘，原文件将保留。\n{StateFile}\n{error.Message}",
                "维音", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        if (!IsLoaded) return;
        byPath = library.Tracks.Concat(library.OnlineTracks).ToDictionary(track => track.Path, StringComparer.OrdinalIgnoreCase);
        ShowPlaylists(library.Playlists.FirstOrDefault());
        if (Pages.SelectedIndex < 0) Pages.SelectedIndex = 0;
        LoadSettings();
        ready = true;
        Volume.Value = library.Volume;
        RefreshSongs();
        RestorePlayer();
        var files = Environment.GetCommandLineArgs().Skip(1).Where(File.Exists).ToArray();
        if (files.Length > 0) await Import(files, play: true);
    }

    private void WindowClosed(object? sender, EventArgs e)
    {
        scan?.Cancel();
        onlineRequest?.Cancel();
        scriptImport?.Cancel();
        cloudRequest?.Cancel();
        if (ready)
        {
            CapturePosition();
            ready = false;
            clock.Stop();
            ReleasePlayer();
            Save();
        }
        instance?.Dispose();
    }

    private void Save()
    {
        if (readOnly) return;
        try { library.Save(StateFile, byPath.Values); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            MessageBox.Show($"曲库未保存，原音乐文件不受影响。\n{StateFile}\n{error.Message}",
                "维音", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
    }

    private void WindowResized(object sender, SizeChangedEventArgs e)
    {
        if (OnlineGlobe == null) return;
        bool compact = ActualHeight < 620;
        ImportButtons.Columns = compact ? 2 : 1;
        LibraryLabel.Visibility = OnlineGlobe.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
    }

    private void PageChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!ready || Pages.SelectedIndex < 0) return;
        PlaylistEditor.Visibility = Visibility.Collapsed;
        Search.Clear();
        RefreshSongs();
    }

    private void SearchChanged(object sender, TextChangedEventArgs e)
    {
        if (ready) RefreshSongs();
    }

    private void RefreshSongs()
    {
        int page = Pages.SelectedIndex;
        Heading.Text = (string)((ListBoxItem)Pages.SelectedItem).Tag;
        OnlinePanel.Visibility = OnlinePage.IsSelected ? Visibility.Visible : Visibility.Collapsed;
        CloudPanel.Visibility = CloudPage.IsSelected ? Visibility.Visible : Visibility.Collapsed;
        SettingsPanel.Visibility = SettingsPage.IsSelected ? Visibility.Visible : Visibility.Collapsed;
        PlaylistBar.Visibility = PlaylistPage.IsSelected && PlaylistEditor.Visibility != Visibility.Visible
            ? Visibility.Visible : Visibility.Collapsed;
        LocalSearch.Visibility = CountText.Visibility = PlayAll.Visibility = page <= 4 ? Visibility.Visible : Visibility.Collapsed;
        if (page > 4)
        {
            Songs.Visibility = Empty.Visibility = SelectionActions.Visibility = Visibility.Collapsed;
            return;
        }
        string[] terms = Search.Text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        SearchHint.Visibility = Search.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        IEnumerable<Track> source = page switch
        {
            1 => byPath.Values.Where(track => track.Favorite),
            2 => library.Recent.Select(id => byPath[id]),
            3 => Queue.Order.Select(id => byPath[id]),
            4 => SelectedPlaylist?.Tracks.Select(id => byPath[id]) ?? [],
            _ => library.Tracks
        };
        if (terms.Length != 0) source = source.Where(track => track.Matches(terms));
        if (page < 2) source = source.OrderBy(track => track.Title, StringComparer.CurrentCultureIgnoreCase);
        var rows = source.ToList();
        var selected = Songs.SelectedItem as Track;
        Songs.CanUserSortColumns = page < 2;
        Songs.ItemsSource = rows;
        if (selected != null && rows.Contains(selected)) Songs.SelectedItem = selected;
        CountText.Text = $"{rows.Count:N0} 首歌曲";
        PlayAll.IsEnabled = rows.Count > 0;
        Songs.Visibility = rows.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        Empty.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        bool importing = scan != null;
        EmptyImport.Visibility = page == 0 && library.Tracks.Count == 0 && !importing ? Visibility.Visible : Visibility.Collapsed;
        (EmptyTitle.Text, EmptyHint.Text) = terms.Length > 0 ? ("没有匹配的歌曲", "换个关键词，或按 Esc 清空搜索。") : page switch
        {
            1 => ("收藏喜欢的歌曲", "点一下歌曲旁的爱心，就能在这里找到它。"),
            2 => ("还没有播放记录", "播放过的歌曲会出现在这里。"),
            3 => ("队列还是空的", "双击歌曲开始播放，或选择“下一首播放”。"),
            4 => (SelectedPlaylist == null ? "新建你的第一份歌单" : "歌单还是空的", "点歌曲旁的「＋」，把本地或在线歌曲加入歌单。"),
            _ => ("把喜欢的音乐留在身边", "拖入音乐文件或文件夹，原文件会留在原处。")
        };
        UpdateSelection();
        UpdateTransport();
    }

    private void SongSelected(object sender, SelectionChangedEventArgs e)
    {
        if (ready) UpdateSelection();
    }

    private void UpdateSelection()
    {
        var selected = Songs.SelectedItem as Track;
        SelectionActions.Visibility = selected != null && scan == null && Pages.SelectedIndex <= 4 ? Visibility.Visible : Visibility.Collapsed;
        UpNext.IsEnabled = selected != null && selected.Path != Queue.Current;
        Remove.Content = Pages.SelectedIndex switch { 1 => "取消收藏", 2 => "移除记录", 3 => "移出队列", 4 => "从歌单移除", _ => "从曲库移除" };
        MoveUp.Visibility = MoveDown.Visibility = PlaylistPage.IsSelected ? Visibility.Visible : Visibility.Collapsed;
        MoveUp.IsEnabled = Search.Text.Length == 0 && Songs.SelectedIndex > 0;
        MoveDown.IsEnabled = Search.Text.Length == 0 && Songs.SelectedIndex >= 0 && Songs.SelectedIndex < Songs.Items.Count - 1;
    }

    private void ToggleFavorite(object sender, RoutedEventArgs e)
    {
        if (((Button)sender).DataContext is not Track { CanFavorite: true } track) return;
        byPath.TryAdd(track.Path, track);
        track.Favorite = !track.Favorite;
        if (Pages.SelectedIndex == 1) RefreshSongs();
        Status.Text = track.Favorite ? $"已收藏：{track.Title}" : $"已取消收藏：{track.Title}";
        Save();
    }

    private void PlayNext(object sender, RoutedEventArgs e)
    {
        if (Songs.SelectedItem is Track track) Enqueue(track, true);
    }

    private void Enqueue(Track track, bool next)
    {
        byPath.TryAdd(track.Path, track);
        if (next) Queue.PlayNext(track.Path);
        else if (!Queue.Append(track.Path)) { Status.Text = "歌曲已在播放队列中"; return; }
        if (Pages.SelectedIndex == 3) RefreshSongs();
        Status.Text = next ? $"下一首：{track.Title}" : $"已加入播放队列：{track.Title}";
        UpdateTransport();
        Save();
    }

    private void RemoveSelected(object sender, RoutedEventArgs e)
    {
        if (scan != null || !Songs.IsVisible || Songs.SelectedItem is not Track track) return;
        if (Pages.SelectedIndex is 1 or 2 or 4)
        {
            if (Pages.SelectedIndex == 1) track.Favorite = false;
            else if (Pages.SelectedIndex == 2) library.Recent.Remove(track.Path);
            else SelectedPlaylist?.Tracks.Remove(track.Path);
            RefreshSongs();
            Save();
            return;
        }
        bool queueOnly = Pages.SelectedIndex == 3;
        if (!queueOnly && MessageBox.Show(this, $"从曲库移除《{track.Title}》？原音乐文件不会删除。",
            "维音", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        if (track.Path == Queue.Current)
        {
            ReleasePlayer();
            library.Position = 0;
            ShowTrack(null);
        }
        if (queueOnly) Queue.Retain(Queue.Tracks.Where(path => path != track.Path).ToHashSet());
        else
        {
            library.Remove(track);
            byPath.Remove(track.Path);
        }
        RefreshSongs();
        Save();
    }

    private async void ChooseFiles(object sender, RoutedEventArgs e)
    {
        if (!ready || scan != null) return;
        var picker = new OpenFileDialog
        {
            Title = "添加音乐文件", Multiselect = true,
            Filter = "音频文件|" + string.Join(";", Library.Extensions.Select(ext => "*" + ext))
        };
        if (picker.ShowDialog(this) == true) await Import(picker.FileNames);
    }

    private async void ChooseFolder(object sender, RoutedEventArgs e)
    {
        if (!ready || scan != null) return;
        var picker = new OpenFolderDialog { Title = "添加音乐文件夹", Multiselect = true };
        if (picker.ShowDialog(this) == true) await Import(picker.FolderNames);
    }

    private void DragFiles(object sender, DragEventArgs e)
    {
        if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
        e.Effects = ready && scan == null ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
    }

    private async void DropFiles(object sender, DragEventArgs e)
    {
        if (e.Data.GetData(DataFormats.FileDrop) is not string[] paths) return;
        e.Handled = true;
        if (ready && scan == null) await Import(paths);
    }

    private void CancelImport(object sender, RoutedEventArgs e) => scan?.Cancel();

    private async Task Import(string[] paths, bool play = false, Dictionary<string, string>? cloudNames = null)
    {
        using var cancellation = new CancellationTokenSource();
        scan = cancellation;
        UpdateCloudControls();
        AddFiles.IsEnabled = AddFolder.IsEnabled = false;
        EmptyImport.Visibility = SelectionActions.Visibility = Visibility.Collapsed;
        CancelScan.Visibility = Visibility.Visible;
        Status.Text = "正在查找音频文件…";
        var known = byPath.Keys.ToHashSet(StringComparer.OrdinalIgnoreCase);
        IProgress<string> progress = new Progress<string>(message =>
        {
            if (scan == cancellation) Status.Text = message;
        });
        try
        {
            var added = await Task.Run(async () =>
            {
                var files = Library.FindAudio(paths, known, cancellation.Token);
                var tracks = new List<Track>(files.Count);
                foreach (string file in files)
                {
                    cancellation.Token.ThrowIfCancellationRequested();
                    if (tracks.Count % 20 == 0) progress.Report($"读取歌曲信息  {tracks.Count} / {files.Count}");
                    tracks.Add(await ReadTrack(file, cloudNames?.GetValueOrDefault(file)));
                }
                return tracks;
            });
            cancellation.Token.ThrowIfCancellationRequested();
            foreach (var track in added) byPath.Add(track.Path, track);
            library.Tracks.AddRange(added);
            Status.Text = added.Count == 0 ? "未发现新的音频文件" : $"已添加 {added.Count} 首歌曲";
            Pages.SelectedIndex = 0;
            Search.Clear();
            if (added.Count != 0) Save();
            if (play)
            {
                var opened = paths.Select(path => byPath.GetValueOrDefault(Path.GetFullPath(path)))
                    .OfType<Track>().Select(track => track.Path).ToList();
                if (opened.Count > 0)
                {
                    Queue.Start(opened[0], opened);
                    OpenCurrent();
                }
            }
        }
        catch (OperationCanceledException) { Status.Text = "已取消导入"; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            Status.Text = $"导入失败：{error.Message}";
        }
        finally
        {
            scan = null;
            UpdateCloudControls();
            CancelScan.Visibility = Visibility.Collapsed;
            AddFiles.IsEnabled = AddFolder.IsEnabled = true;
            if (ready) RefreshSongs();
        }
    }

    private static async Task<Track> ReadTrack(string path, string? cloudName)
    {
        string title = Path.GetFileNameWithoutExtension(cloudName ?? path);
        try
        {
            var file = await StorageFile.GetFileFromPathAsync(path);
            var info = await file.Properties.GetMusicPropertiesAsync();
            return new(path, string.IsNullOrWhiteSpace(info.Title) || info.Title == Path.GetFileNameWithoutExtension(path) ? title : info.Title,
                string.IsNullOrWhiteSpace(info.Artist) ? "未知歌手" : info.Artist,
                string.IsNullOrWhiteSpace(info.Album) ? "未知专辑" : info.Album, info.Duration.TotalSeconds);
        }
        catch (Exception)
        {
            // A missing shell property handler does not imply the decoder is unavailable.
            return new(path, title, "未知歌手", "未知专辑", 0);
        }
    }

    private void HandleKey(object sender, KeyEventArgs e)
    {
        if (!ready) return;
        switch (Keyboard.Modifiers, e.Key)
        {
            case (ModifierKeys.Control, Key.OemComma): SettingsPage.IsSelected = true; break;
            case (ModifierKeys.Control, Key.F) when OnlinePage.IsSelected: OnlineQuery.Focus(); OnlineQuery.SelectAll(); break;
            case (ModifierKeys.Control, Key.F) when Pages.SelectedIndex <= 4: Search.Focus(); Search.SelectAll(); break;
            case (ModifierKeys.None, Key.Escape) when Search.IsKeyboardFocusWithin: Search.Clear(); Songs.Focus(); break;
            case var _ when Keyboard.FocusedElement is TextBoxBase or PasswordBox: return;
            case (ModifierKeys.Control, Key.O): ChooseFiles(sender, e); break;
            case (ModifierKeys.Control | ModifierKeys.Shift, Key.O): ChooseFolder(sender, e); break;
            case (ModifierKeys.Control, Key.Left): Previous(sender, e); break;
            case (ModifierKeys.Control, Key.Right): Next(sender, e); break;
            case (ModifierKeys.None, Key.Space) when !Search.IsKeyboardFocusWithin && e.OriginalSource is not ButtonBase:
                if (!e.IsRepeat) PlayPause(sender, e);
                break;
            case (ModifierKeys.None, Key.Enter) when Songs.IsKeyboardFocusWithin && e.OriginalSource is not ButtonBase:
                if (Songs.SelectedItem is Track track) PlayTrack(track);
                break;
            case (ModifierKeys.None, Key.Delete) when Songs.IsKeyboardFocusWithin: RemoveSelected(sender, e); break;
            default: return;
        }
        e.Handled = true;
    }
}
