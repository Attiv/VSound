using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.FileProperties;
using Player = Windows.Media.Playback.MediaPlayer;

namespace VSound;

public partial class MainWindow
{
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromMilliseconds(300) };
    private Player? player;
    private MediaSource? source;
    private Track? current;
    private ImageSource? defaultCover;
    private int request;
    private CancellationTokenSource? resolving;
    private bool opening, playOnOpen, updatingSeek, muted;

    private void RestorePlayer()
    {
        defaultCover = Cover.Source;
        UpdateVolume();
        clock.Tick += (_, _) =>
        {
            if (player == null || opening) return;
            CapturePosition();
            var session = player.PlaybackSession;
            if (!Seek.IsMouseCaptureWithin) ShowProgress(library.Position, session.NaturalDuration.TotalSeconds, session.CanSeek);
        };
        ShowTrack(Queue.Current == null ? null : byPath[Queue.Current]);
        UpdateTransport();
    }

    private void CapturePosition()
    {
        if (player != null && !opening) library.Position = player.PlaybackSession.Position.TotalSeconds;
    }

    private void ShowTrack(Track? track)
    {
        if (current != null) current.IsCurrent = false;
        current = track;
        NowActions.DataContext = track;
        NowAdd.IsEnabled = track != null;
        if (current != null) current.IsCurrent = true;
        NowTitle.Text = track?.Title ?? "尚未播放";
        NowTitle.ToolTip = track?.Path;
        NowArtist.Text = track?.Artist ?? "维音";
        Cover.Source = defaultCover;
        ShowProgress(library.Position, track?.Seconds ?? 0, false);
    }

    private void OpenRow(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton != MouseButton.Left || e.OriginalSource is not DependencyObject source) return;
        if (ItemsControl.ContainerFromElement(Songs, source) is DataGridRow { Item: Track track }
            && Songs.CurrentColumn != FavoriteColumn) PlayTrack(track);
    }

    private void PlayFirst(object sender, RoutedEventArgs e)
    {
        if (Songs.Items.Count > 0) PlayTrack((Track)Songs.Items[0]);
    }

    private void PlayTrack(Track track)
    {
        if (!HasSource(track)) return;
        if (Pages.SelectedIndex == 3) Queue.Current = track.Path;
        else Queue.Start(track.Path, Songs.Items.Cast<Track>().Select(song => song.Path));
        OpenCurrent();
    }

    private async void OpenCurrent(bool resume = false, Queue<(OnlineSong Song, LxSource Source)>? retries = null)
    {
        if (!ready || Queue.Current == null) return;
        bool play = retries == null || playOnOpen;
        ReleasePlayer();
        int ticket = request;
        if (!resume) library.Position = 0;
        Track track = byPath[Queue.Current];
        ShowTrack(track);
        opening = true;
        playOnOpen = play;
        if (Pages.SelectedIndex == 3) RefreshSongs();
        else UpdateTransport();
        UpdateSelection();
        Status.Text = $"正在打开：{track.Title}";
        try
        {
            var song = track.Online;
            var stream = song?.Address;
            if (song != null && stream == null)
            {
                Status.Text = retries == null ? $"正在连接音源：{track.Title}" : $"正在切换音源：{track.Title}";
                if (retries == null)
                {
                    var matches = Queue.Tracks.Select(id => byPath[id].Online).OfType<OnlineSong>()
                        .Where(song.Alternative).DistinctBy(s => s.Provider).Prepend(song);
                    retries = new(from candidate in matches from script in library.Sources where script.Enabled select (candidate, script));
                }
                else retries = new(retries.Where(attempt => library.Sources.Contains(attempt.Source)));
                using var operation = new CancellationTokenSource(TimeSpan.FromSeconds(45));
                resolving = operation;
                try { stream = await LxSource.Resolve(retries, operation.Token); }
                finally { if (resolving == operation) resolving = null; }
                if (ticket != request) return;
                if (stream == null)
                {
                    Failed("没有可用音源，请检查「设置 → LX 在线音源」");
                    return;
                }
            }
            var file = stream == null ? await StorageFile.GetFileFromPathAsync(track.Path) : null;
            if (ticket != request) return;
            player = new Player { AutoPlay = false, Volume = library.Volume, IsMuted = muted };
            // WinRT events arrive off-thread and may outlive a fast track switch.
            void Dispatch(Action action) => Dispatcher.InvokeAsync(() =>
            {
                if (ticket != request || !ready) return;
                try { action(); }
                catch (Exception error) { Failed(error.Message); }
            });
            player.MediaOpened += (_, _) => Dispatch(() =>
            {
                var session = player.PlaybackSession;
                if (session.CanSeek && library.Position > 0 && library.Position < session.NaturalDuration.TotalSeconds)
                    session.Position = TimeSpan.FromSeconds(library.Position);
                opening = false;
                if (playOnOpen) player.Play();
                library.Played(track.Path);
                if (Pages.SelectedIndex == 2) RefreshSongs();
                Status.Text = "";
                clock.Start();
                UpdateTransport();
            });
            player.PlaybackSession.PlaybackStateChanged += (_, _) => Dispatch(UpdateTransport);
            player.MediaEnded += (_, _) => Dispatch(() => Advance(automatic: true));
            player.MediaFailed += (_, failure) => Dispatch(() =>
            {
                int? code = failure.ExtendedErrorCode?.HResult;
                if (retries is { Count: > 0 } && code is not (unchecked((int)0xC00D36FA) or unchecked((int)0xC00D4E84)))
                {
                    CapturePosition();
                    OpenCurrent(resume: true, retries);
                    return;
                }
                string reason = code switch
                {
                    unchecked((int)0xC00D36FA) or unchecked((int)0xC00D4E84) => "请检查 Windows 音频输出设备后重试",
                    _ when stream != null => "音频链接不可用或系统不支持该格式",
                    _ when !string.IsNullOrWhiteSpace(failure.ErrorMessage) => failure.ErrorMessage,
                    _ => "请检查音频文件和系统解码器"
                };
                Failed(code == null ? reason : $"{reason} (0x{code:X8})");
            });
            source = stream == null ? MediaSource.CreateFromStorageFile(file!) : MediaSource.CreateFromUri(stream);
            player.Source = source;
            if (file != null) await ReadCover(file, ticket);
        }
        catch (Exception error)
        {
            if (ticket != request) return;
            if (error is OperationCanceledException) Failed("音源请求超时或已取消");
            else if (retries is { Count: > 0 }) OpenCurrent(resume: true, retries);
            else Failed(track.Online == null ? $"{error.Message} (0x{error.HResult:X8})" : "请检查音源和网络连接");
        }
    }

    private async Task ReadCover(StorageFile file, int ticket)
    {
        try
        {
            using var thumb = await file.GetThumbnailAsync(ThumbnailMode.MusicView, 128);
            if (ticket != request || thumb == null || thumb.Type != ThumbnailType.Image) return;
            using var stream = thumb.AsStreamForRead();
            var image = new BitmapImage();
            image.BeginInit();
            image.CacheOption = BitmapCacheOption.OnLoad;
            image.DecodePixelWidth = 128;
            image.StreamSource = stream;
            image.EndInit();
            Cover.Source = image;
        }
        catch (Exception) { /* Keep the record icon if the thumbnail is missing or damaged. */ }
    }

    private void ReleasePlayer()
    {
        request++;
        resolving?.Cancel();
        resolving = null;
        clock.Stop();
        opening = false;
        player?.Dispose();
        player = null;
        source?.Dispose();
        source = null;
    }

    private void Failed(string reason)
    {
        ReleasePlayer();
        Status.Text = $"无法播放《{current?.Title}》：{reason}";
        Seek.IsEnabled = false;
        UpdateTransport();
    }

    private bool Playing => opening ? playOnOpen : player?.PlaybackSession.PlaybackState
        is MediaPlaybackState.Playing or MediaPlaybackState.Buffering;

    private void PlayPause(object sender, RoutedEventArgs e)
    {
        if (!ready) return;
        if (opening) { playOnOpen = !playOnOpen; UpdateTransport(); return; }
        if (player != null)
        {
            try
            {
                if (Playing) player.Pause();
                else player.Play();
            }
            catch (Exception error) { Failed(error.Message); }
        }
        else if (Queue.Current != null) { if (HasSource(byPath[Queue.Current])) OpenCurrent(resume: true); }
        else if (Queue.Tracks.Count != 0) Advance(automatic: false);
        else if (Songs.SelectedItem is Track track) PlayTrack(track);
        else PlayFirst(sender, e);
    }

    private void Advance(bool automatic)
    {
        if (Queue.Next(automatic) != null) OpenCurrent();
        else if (automatic)
        {
            ReleasePlayer();
            library.Position = 0;
            ShowProgress(0, current?.Seconds ?? 0, false);
            UpdateTransport();
        }
        else Status.Text = "已是队列最后一首";
    }

    private void Next(object sender, RoutedEventArgs e) => Advance(automatic: false);

    private void Previous(object sender, RoutedEventArgs e)
    {
        if (Queue.Previous() != null) OpenCurrent();
    }

    private void ToggleShuffle(object sender, RoutedEventArgs e)
    {
        Queue.ToggleShuffle();
        if (Pages.SelectedIndex == 3) RefreshSongs();
        else UpdateTransport();
        Status.Text = Queue.Shuffled == null ? "已关闭随机播放" : "已开启随机播放";
    }

    private void CycleRepeat(object sender, RoutedEventArgs e)
    {
        Queue.Repeat = Queue.Repeat switch
        {
            RepeatMode.Off => RepeatMode.All, RepeatMode.All => RepeatMode.One, _ => RepeatMode.Off
        };
        UpdateTransport();
        Status.Text = RepeatButton.ToolTip.ToString();
    }

    private void UpdateTransport()
    {
        PreviousButton.IsEnabled = NextButton.IsEnabled = Queue.Tracks.Count > 0;
        PlayButton.IsEnabled = Queue.Tracks.Count > 0 || Songs.Items.Count > 0;
        PlayButton.Content = Playing ? "\uE769" : "\uE768";
        PlayButton.ToolTip = Playing ? "暂停 (空格)" : "播放 (空格)";
        ShuffleButton.ToolTip = Queue.Shuffled == null ? "开启随机播放" : "关闭随机播放";
        ShuffleButton.Opacity = Queue.Shuffled == null ? 0.62 : 1;
        RepeatButton.ToolTip = Queue.Repeat switch
        {
            RepeatMode.All => "列表循环", RepeatMode.One => "单曲循环", _ => "顺序播放"
        };
        RepeatButton.Content = Queue.Repeat == RepeatMode.One ? "\uE8ED" : "\uE8EE";
        RepeatButton.Opacity = Queue.Repeat == RepeatMode.Off ? 0.62 : 1;
    }

    private void ShowProgress(double position, double duration, bool canSeek)
    {
        updatingSeek = true;
        Seek.IsEnabled = canSeek && duration > 0;
        Seek.Maximum = duration;
        Seek.Value = position;
        Elapsed.Text = Track.TimeText(position);
        Duration.Text = Track.TimeText(duration);
        updatingSeek = false;
    }

    private void SeekChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (updatingSeek || !ready) return;
        Elapsed.Text = Track.TimeText(e.NewValue);
        if (!Seek.IsMouseCaptureWithin) ApplySeek();
    }

    private void SeekFinished(object sender, MouseEventArgs e) => ApplySeek();

    private void ApplySeek()
    {
        if (opening || player == null) return;
        try
        {
            if (player.PlaybackSession.CanSeek) player.PlaybackSession.Position = TimeSpan.FromSeconds(Seek.Value);
        }
        catch (Exception error) { Failed(error.Message); }
    }

    private void ToggleMute(object sender, RoutedEventArgs e)
    {
        if (Volume.Value == 0) Volume.Value = 0.75;
        else { muted = !muted; UpdateVolume(); }
    }

    private void VolumeChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!ready) return;
        muted = false;
        library.Volume = e.NewValue;
        UpdateVolume();
    }

    private void UpdateVolume()
    {
        bool silent = muted || library.Volume == 0;
        MuteButton.Content = silent ? "\uE74F" : "\uE767";
        MuteButton.ToolTip = silent ? "取消静音" : "静音";
        if (player == null) return;
        player.Volume = library.Volume;
        player.IsMuted = muted;
    }
}
