using System.ComponentModel;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace VSound;

sealed class Track(string path, string title, string artist, string album, double seconds) : INotifyPropertyChanged
{
    public string Path { get; } = path;
    public string Title { get; } = title;
    public string Artist { get; } = artist;
    public string Album { get; } = album;
    public double Seconds { get; } = seconds;
    public bool Favorite
    {
        get;
        set { field = value; PropertyChanged?.Invoke(this, new(nameof(Favorite))); }
    }

    [JsonIgnore]
    public bool IsCurrent
    {
        get;
        set { field = value; PropertyChanged?.Invoke(this, new(nameof(IsCurrent))); }
    }
    [JsonIgnore] public string Duration => Seconds > 0 ? TimeText(Seconds) : "–:–";
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public OnlineSong? Online { get; init; }
    [JsonIgnore] public bool CanFavorite => Online?.Address == null;
    public event PropertyChangedEventHandler? PropertyChanged;

    public bool Matches(string[] terms) => terms.All(term =>
        Title.Contains(term, StringComparison.CurrentCultureIgnoreCase) ||
        Artist.Contains(term, StringComparison.CurrentCultureIgnoreCase) ||
        Album.Contains(term, StringComparison.CurrentCultureIgnoreCase) ||
        System.IO.Path.GetFileName(Path).Contains(term, StringComparison.CurrentCultureIgnoreCase));

    public static string TimeText(double seconds)
    {
        long total = (long)Math.Max(0, seconds);
        return total >= 3600 ? $"{total / 3600}:{total / 60 % 60:00}:{total % 60:00}" : $"{total / 60}:{total % 60:00}";
    }
}

sealed class Playlist(string name)
{
    public string Name { get; set; } = name;
    public List<string> Tracks { get; set; } = [];

    public bool Add(Track track)
    {
        if (!track.CanFavorite || Tracks.Contains(track.Path)) return false;
        Tracks.Add(track.Path);
        return true;
    }

    public void Move(string path, int offset)
    {
        int index = Tracks.IndexOf(path), target = index + offset;
        if (index < 0 || target < 0 || target >= Tracks.Count) return;
        (Tracks[index], Tracks[target]) = (Tracks[target], Tracks[index]);
    }
}

sealed class Library
{
    public static readonly string[] Extensions = [".mp3", ".flac", ".wav", ".m4a", ".m4b", ".aac", ".wma", ".aiff", ".aif", ".ogg", ".opus"];
    public List<Track> Tracks { get; set; } = [];
    public List<Track> OnlineTracks { get; set; } = [];
    public List<Playlist> Playlists { get; set; } = [];
    public PlaybackQueue Queue { get; set; } = new();
    public List<string> Recent { get; set; } = [];
    public double Volume { get; set; } = 0.75;
    public double Position { get; set; }
    public int Theme { get; set; }
    public bool ResumePosition { get; set; } = true;
    public int SearchPlatform { get; set; }
    public List<LxSource> Sources { get; set; } = [];
    public string GoogleClientId { get; set; } = "";
    public string DropboxKey { get; set; } = "";

    public void Played(string path)
    {
        Recent.Remove(path);
        Recent.Insert(0, path);
        if (Recent.Count > 100) Recent.RemoveAt(100);
    }

    public void Remove(Track track)
    {
        Tracks.Remove(track);
        foreach (var list in Playlists) list.Tracks.Remove(track.Path);
        Recent.Remove(track.Path);
        Queue.Retain(Queue.Tracks.Where(id => id != track.Path).ToHashSet());
    }

    public static List<string> FindAudio(IEnumerable<string> input, HashSet<string> known,
                                         CancellationToken cancellation)
    {
        var files = new List<string>();
        const FileAttributes pinned = (FileAttributes)0x80000;
        const FileAttributes recall = (FileAttributes)(0x40000 | 0x400000);
        var pending = new Stack<FileSystemInfo>();
        foreach (var item in input.Reverse())
        {
            cancellation.ThrowIfCancellationRequested();
            var path = Path.GetFullPath(item);
            if (Directory.Exists(path)) pending.Push(new DirectoryInfo(path));
            else if (File.Exists(path)) pending.Push(new FileInfo(path));
        }
        var options = new EnumerationOptions { IgnoreInaccessible = true };
        while (pending.TryPop(out var entry))
        {
            cancellation.ThrowIfCancellationRequested();
            var flags = entry.Attributes;
            if ((flags & (FileAttributes.Offline | recall)) != 0) continue;
            // Pinned cloud files can be reparse points without being links.
            if (flags.HasFlag(FileAttributes.ReparsePoint) &&
                (!OperatingSystem.IsWindows() || !flags.HasFlag(pinned) || entry.LinkTarget != null)) continue;
            if (entry is DirectoryInfo folder)
            {
                foreach (var child in folder.EnumerateFileSystemInfos("*", options))
                {
                    cancellation.ThrowIfCancellationRequested();
                    pending.Push(child);
                }
            }
            else if (Extensions.Contains(entry.Extension, StringComparer.OrdinalIgnoreCase) && known.Add(entry.FullName))
                files.Add(entry.FullName);
        }
        return files;
    }

    public static Library Load(string file)
    {
        if (!File.Exists(file)) return new();
        using var stream = File.OpenRead(file);
        var state = JsonSerializer.Deserialize<Library>(stream, new JsonSerializerOptions
        {
            RespectNullableAnnotations = true,
            RespectRequiredConstructorParameters = true
        })
            ?? throw new InvalidDataException("空曲库文件");
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        if (state.Tracks.Any(t => t == null || t.Online != null || !Path.IsPathFullyQualified(t.Path) || !seen.Add(t.Path)
            || !Extensions.Contains(Path.GetExtension(t.Path), StringComparer.OrdinalIgnoreCase)))
            throw new InvalidDataException("曲库路径无效或重复");
        state.OnlineTracks.RemoveAll(t => t?.Online is not { Address: null, Provider: "wy" or "tx" or "kw" or "kg" } song
            || song.Id.Length is 0 or > 128 || !song.Id.All(char.IsAsciiLetterOrDigit)
            || t.Path != song.Key || !seen.Add(t.Path));
        var valid = state.Tracks.Concat(state.OnlineTracks).Select(t => t.Path).ToHashSet();
        state.Playlists.RemoveAll(list => list == null || string.IsNullOrWhiteSpace(list.Name));
        foreach (var list in state.Playlists)
            list.Tracks = list.Tracks.Where(valid.Contains).Distinct().ToList();
        state.Queue.Retain(valid);
        state.Recent = state.Recent.Where(valid.Contains).Distinct().Take(100).ToList();
        state.Volume = Math.Clamp(state.Volume, 0, 1);
        state.Position = !state.ResumePosition || state.Queue.Current == null ? 0 : Math.Max(0, state.Position);
        state.Theme = Math.Clamp(state.Theme, 0, 2);
        state.SearchPlatform = Math.Clamp(state.SearchPlatform, 0, 4);
        state.Sources.RemoveAll(s => s == null || s.Script.Length is 0 or > LxSource.Limit);
        return state;
    }

    public void Save(string file, IEnumerable<Track>? known = null)
    {
        // Only catalog metadata survives a restart. A direct stream URL may contain credentials.
        var referenced = Queue.Tracks.Concat(Recent).Concat(Playlists.SelectMany(list => list.Tracks)).ToHashSet();
        OnlineTracks = (known ?? OnlineTracks).Where(t => t.Online is { Address: null }
            && (t.Favorite || referenced.Contains(t.Path))).ToList();
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        string temp = file + ".tmp";
        using (var stream = File.Create(temp)) JsonSerializer.Serialize(stream, this);
        if (File.Exists(file)) File.Replace(temp, file, file + ".bak");
        else File.Move(temp, file);
    }
}
