using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace VSound;

public partial class MainWindow
{
    private Playlist? SelectedPlaylist => Lists.SelectedItem as Playlist;
    private Playlist? renaming;
    private Track? pendingTrack;

    private void AddTrackMenu(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { DataContext: Track track } button) return;
        var menu = new ContextMenu { PlacementTarget = button, Placement = PlacementMode.Bottom };
        void Item(string label, Action action, bool enabled = true)
        {
            var item = new MenuItem { Header = new TextBlock { Text = label, MaxWidth = 300,
                TextTrimming = TextTrimming.CharacterEllipsis }, IsEnabled = enabled };
            System.Windows.Automation.AutomationProperties.SetName(item, label);
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
        Item("加入播放队列", () => Enqueue(track, false), !Queue.Tracks.Contains(track.Path));
        Item("下一首播放", () => Enqueue(track, true), Queue.Current != track.Path);
        menu.Items.Add(new Separator());
        if (track.CanFavorite)
        {
            Item("新建歌单并添加…", () => BeginPlaylist(null, track));
            foreach (var list in library.Playlists)
            {
                bool added = list.Tracks.Contains(track.Path);
                Item(added ? $"已添加 · {list.Name}" : $"添加到「{list.Name}」", () =>
                {
                    byPath.TryAdd(track.Path, track);
                    if (!list.Add(track)) return;
                    if (PlaylistPage.IsSelected && list == SelectedPlaylist) RefreshSongs();
                    Status.Text = $"已添加到「{list.Name}」";
                    Save();
                }, !added);
            }
        }
        else Item("临时链接不能保存到歌单", () => { }, false);
        menu.IsOpen = true;
    }

    private void ShowPlaylists(Playlist? selected)
    {
        Lists.ItemsSource = library.Playlists.ToList();
        Lists.SelectedItem = selected;
        Lists.IsEnabled = RenameList.IsEnabled = DeleteList.IsEnabled = selected != null;
    }

    private void PlaylistChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!ready || !PlaylistPage.IsSelected) return;
        Search.Clear();
        RefreshSongs();
    }

    private void EditPlaylist(object sender, RoutedEventArgs e) =>
        BeginPlaylist(sender == RenameList ? SelectedPlaylist : null, null);

    private void BeginPlaylist(Playlist? list, Track? track)
    {
        PlaylistPage.IsSelected = true;
        renaming = list;
        pendingTrack = track;
        ListName.Text = list?.Name ?? "我的歌单";
        IncludeQueue.IsChecked = false;
        IncludeQueue.Visibility = list == null && track == null && Queue.Tracks.Any(id => byPath[id].CanFavorite)
            ? Visibility.Visible : Visibility.Collapsed;
        PlaylistBar.Visibility = Visibility.Collapsed;
        PlaylistEditor.Visibility = Visibility.Visible;
        ListName.Focus();
        ListName.SelectAll();
    }

    private void PlaylistKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) SavePlaylist(sender, e);
        else if (e.Key == Key.Escape) CancelPlaylist(sender, e);
        else return;
        e.Handled = true;
    }

    private void CancelPlaylist(object sender, RoutedEventArgs e)
    {
        pendingTrack = null;
        renaming = null;
        PlaylistEditor.Visibility = Visibility.Collapsed;
        PlaylistBar.Visibility = Visibility.Visible;
    }

    private void SavePlaylist(object sender, RoutedEventArgs e)
    {
        string name = ListName.Text.Trim();
        if (name.Length == 0 || library.Playlists.Any(list => list != renaming &&
            list.Name.Equals(name, StringComparison.CurrentCultureIgnoreCase)))
        {
            Status.Text = name.Length == 0 ? "请输入歌单名称" : "已有同名歌单，请换一个名字";
            ListName.Focus();
            return;
        }
        var list = renaming ?? new Playlist(name);
        if (renaming == null)
        {
            if (pendingTrack != null)
            {
                byPath.TryAdd(pendingTrack.Path, pendingTrack);
                list.Add(pendingTrack);
            }
            if (IncludeQueue.IsChecked == true)
                foreach (string id in Queue.Order) list.Add(byPath[id]);
            library.Playlists.Add(list);
        }
        else list.Name = name;
        CancelPlaylist(sender, e);
        ShowPlaylists(list);
        Status.Text = $"已保存「{name}」 · {list.Tracks.Count} 首";
        Save();
    }

    private void DeletePlaylist(object sender, RoutedEventArgs e)
    {
        if (SelectedPlaylist is not { } list || MessageBox.Show(this,
            $"删除歌单「{list.Name}」？不会删除音乐文件、收藏或播放队列。", "维音",
            MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        library.Playlists.Remove(list);
        ShowPlaylists(library.Playlists.FirstOrDefault());
        Status.Text = "已删除歌单";
        Save();
    }

    private void MoveTrack(object sender, RoutedEventArgs e)
    {
        if (SelectedPlaylist == null || Songs.SelectedItem is not Track track || Search.Text.Length != 0) return;
        SelectedPlaylist.Move(track.Path, sender == MoveUp ? -1 : 1);
        RefreshSongs();
        Songs.ScrollIntoView(track);
        Save();
    }
}
