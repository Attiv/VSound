using System.Text.Json;
using VSound;

static void Check(bool condition, string label)
{
    if (!condition) throw new InvalidOperationException(label);
}

var queue = new PlaybackQueue();
Check(queue.Next() == null && queue.Previous() == null, "empty queue");
queue.Start("A", ["a", "b", "c", "a"]);
Check(queue.Tracks.Count == 3 && queue.Current == "a" && queue.Next() == "b", "order and deduplication");
queue.Repeat = RepeatMode.One;
Check(queue.Next(automatic: true) == "b" && queue.Next() == "c", "manual skip overrides repeat one");
queue.Repeat = RepeatMode.Off;
Check(queue.Next(true) == null && queue.Current == "c", "stop at end");
queue.Repeat = RepeatMode.All;
Check(queue.Next(true) == "a", "repeat all");
queue.PlayNext("c");
Check(queue.Next() == "c" && queue.Order.Count == 3, "move instead of duplicate");
queue.ToggleShuffle();
for (int round = 0; round < 40; round++)
{
    queue.Start("b", ["a", "b", "c", "d", "e"]);
    var heard = new List<string?> { queue.Current };
    for (int i = 0; i < 4; i++) heard.Add(queue.Next());
    Check(heard.Distinct().Count() == 5 && !heard.Contains(null), "one visit per shuffled round");
    Check(queue.Previous() == heard[3] && queue.Next() == heard[4], "shuffle history");
    Check(queue.Next() != heard[4] && queue.Order.Distinct().Count() == 5, "shuffle boundary");
    queue.PlayNext("new");
    Check(queue.Next() == "new", "override shuffle order");
    var retained = queue.Order.Where(path => path is "a" or "b").ToArray();
    queue.Retain(["a", "b"]);
    Check(queue.Current == null && queue.Order.SequenceEqual(retained), "prune without reshuffling");
}
queue.Start("a", ["a"]);
Check(queue.Next() == "a", "repeat a single track");
queue.Repeat = RepeatMode.Off;
Check(queue.Next() == null, "shuffle without repeat");
Console.WriteLine("PASS: queue, repeat modes, 40 shuffle rounds, history and play-next");

string root = Directory.CreateTempSubdirectory("vsound-tests-").FullName;
try
{
    var folder = Directory.CreateDirectory(Path.Combine(root, "专辑 #1")).FullName;
    string song = Path.Combine(folder, "测试 01.FLAC");
    string other = Path.Combine(root, "two.mp3");
    File.WriteAllText(song, "preserve");
    File.WriteAllText(other, "preserve");
    File.WriteAllText(Path.Combine(folder, "not-a-song.mp3.txt"), "ignore");
    if (!OperatingSystem.IsWindows()) Directory.CreateSymbolicLink(Path.Combine(folder, "loop"), root);
    var files = Library.FindAudio([root, folder, song, Path.Combine(root, "missing")],
        new(StringComparer.OrdinalIgnoreCase) { other.ToUpperInvariant() }, CancellationToken.None);
    Check(files.SequenceEqual([song]), "recursive scan, extension filter, no duplicates or link traversal");
    try
    {
        Library.FindAudio([root], [], new CancellationToken(true));
        throw new InvalidOperationException("scan ignored cancellation");
    }
    catch (OperationCanceledException) { }

    var track = new Track(song, "风", "Sea", "夜", 3701.8) { Favorite = true, IsCurrent = true };
    Check(track.Matches(["sea", "夜", "01"]) && !track.Matches(["风", "missing"]), "multi-field search");
    Check(track.Duration == "1:01:41" && Track.TimeText(65) == "1:05", "time display");
    string file = Path.Combine(root, "state", "library.json");
    var state = Library.Load(file);
    state.Tracks.AddRange([track, new Track(other, "Two", "A", "B", 0)]);
    state.Queue.Start(song, [song, other]);
    state.Queue.ToggleShuffle();
    state.Played(song);
    state.Played(other);
    state.Played(song);
    state.Position = 12.5;
    state.Volume = 0.35;
    state.Theme = 2;
    state.SearchPlatform = 3;
    state.GoogleClientId = "public-id";
    state.Save(file);
    var loaded = Library.Load(file);
    Check(loaded.Theme == 2 && loaded.SearchPlatform == 3 && loaded.GoogleClientId == "public-id", "restore preferences");
    Check(loaded.Tracks[0].Favorite && !loaded.Tracks[0].IsCurrent && loaded.Tracks[0].Title == "风", "restore track and favorite");
    Check(loaded.Queue.Current == song && loaded.Queue.Order.SequenceEqual(state.Queue.Order), "restore queue");
    Check(loaded.Recent.SequenceEqual([song, other]) && loaded.Position == 12.5 && loaded.Volume == 0.35, "restore session");
    loaded.ResumePosition = false;
    loaded.Save(file);
    Check(Library.Load(file).Position == 0, "disable resume");
    loaded.Remove(loaded.Tracks[0]);
    loaded.Save(file);
    Check(Library.Load(file).Queue.Current == null && Library.Load(file).Tracks.Count == 1, "remove from library");
    Check(File.ReadAllText(song) == "preserve" && Library.Load(file + ".bak").Tracks.Count == 2, "preserve files and backup");
    File.WriteAllText(file, "{broken");
    try
    {
        Library.Load(file);
        throw new InvalidOperationException("invalid state accepted");
    }
    catch (JsonException) { }
    Check(File.ReadAllText(file) == "{broken", "leave invalid state intact");
    Console.WriteLine("PASS: scan, cancellation, search, favorites, saved session, recovery and source safety");
    await SourceChecks.Run(root);
#if WINDOWS
    await AudioCheck.Run(root);
#endif
}
finally
{
    // Media Foundation may release the last file handle just after the transcode completes.
    for (int attempt = 0; ; attempt++)
    {
        try { Directory.Delete(root, true); break; }
        catch (IOException) when (attempt < 10) { await Task.Delay(150); }
    }
}
