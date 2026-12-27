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

sealed class Library
{
    public static readonly string[] Extensions = [".mp3", ".flac", ".wav", ".m4a", ".m4b", ".aac", ".wma", ".aiff", ".aif", ".ogg", ".opus"];
    public List<Track> Tracks { get; set; } = [];
    public PlaybackQueue Queue { get; set; } = new();
    public List<string> Recent { get; set; } = [];
    public double Volume { get; set; } = 0.75;
    public double Position { get; set; }

    public void Played(string path)
    {
        Recent.Remove(path);
        Recent.Insert(0, path);
        if (Recent.Count > 100) Recent.RemoveAt(100);
    }

    public void Remove(Track track)
    {
        Tracks.Remove(track);
        Recent.Remove(track.Path);
        Queue.Retain(Tracks.Select(t => t.Path).ToHashSet());
    }

    public static List<string> FindAudio(IEnumerable<string> input, HashSet<string> known,
                                         CancellationToken cancellation)
    {
        var files = new List<string>();
        var options = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            IgnoreInaccessible = true,
            AttributesToSkip = FileAttributes.Hidden | FileAttributes.System | FileAttributes.ReparsePoint
        };
        foreach (var item in input)
        {
            cancellation.ThrowIfCancellationRequested();
            var path = Path.GetFullPath(item);
            if (!File.Exists(path) && !Directory.Exists(path)) continue;
            var attributes = File.GetAttributes(path);
            if (attributes.HasFlag(FileAttributes.ReparsePoint)) continue;
            IEnumerable<string> entries = attributes.HasFlag(FileAttributes.Directory)
                ? Directory.EnumerateFiles(path, "*", options) : [path];
            foreach (string file in entries)
            {
                cancellation.ThrowIfCancellationRequested();
                if (Extensions.Contains(Path.GetExtension(file), StringComparer.OrdinalIgnoreCase) && known.Add(file))
                    files.Add(file);
            }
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
        if (state.Tracks.Any(t => t == null || !Path.IsPathFullyQualified(t.Path) || !seen.Add(t.Path)
            || !Extensions.Contains(Path.GetExtension(t.Path), StringComparer.OrdinalIgnoreCase)))
            throw new InvalidDataException("曲库路径无效或重复");
        var valid = state.Tracks.Select(t => t.Path).ToHashSet();
        state.Queue.Retain(valid);
        state.Recent = state.Recent.Where(valid.Contains).Distinct().Take(100).ToList();
        state.Volume = Math.Clamp(state.Volume, 0, 1);
        state.Position = state.Queue.Current == null ? 0 : Math.Max(0, state.Position);
        return state;
    }

    public void Save(string file)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        string temp = file + ".tmp";
        using (var stream = File.Create(temp)) JsonSerializer.Serialize(stream, this);
        if (File.Exists(file)) File.Replace(temp, file, file + ".bak");
        else File.Move(temp, file);
    }
}
