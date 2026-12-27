using System.Text.Json.Serialization;

namespace VSound;

enum RepeatMode { Off, All, One }

sealed class PlaybackQueue
{
    public List<string> Tracks { get; set; } = [];
    public List<string>? Shuffled { get; set; }
    public string? Current { get; set; }
    public RepeatMode Repeat { get; set; } = RepeatMode.All;

    [JsonIgnore] public IReadOnlyList<string> Order => Shuffled ?? Tracks;

    public void Start(string path, IEnumerable<string> scope)
    {
        Tracks = scope.Append(path).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        Current = Tracks.First(item => StringComparer.OrdinalIgnoreCase.Equals(item, path));
        if (Shuffled != null) Shuffle();
    }

    public void ToggleShuffle()
    {
        if (Shuffled == null) Shuffle();
        else Shuffled = null;
    }

    private void Shuffle()
    {
        var rest = Tracks.Where(path => path != Current).ToArray();
        Random.Shared.Shuffle(rest);
        Shuffled = Current == null ? [.. rest] : [Current, .. rest];
    }

    public string? Next(bool automatic = false)
    {
        if (Tracks.Count == 0) return null;
        if (automatic && Repeat == RepeatMode.One && Current != null) return Current;
        var order = Shuffled ?? Tracks;
        int index = Current == null ? 0 : order.IndexOf(Current) + 1;
        if (index < order.Count) return Current = order[index];
        if (Repeat != RepeatMode.All) return null;
        if (Shuffled != null && Tracks.Count > 1)
        {
            // Open a new round without repeating the last track at the boundary.
            Shuffle();
            var last = Shuffled![0];
            Shuffled.RemoveAt(0);
            Shuffled.Insert(Random.Shared.Next(1, Tracks.Count), last);
        }
        return Current = Order[0];
    }

    public string? Previous()
    {
        if (Tracks.Count == 0) return null;
        var order = Shuffled ?? Tracks;
        int index = Current == null ? 0 : order.IndexOf(Current);
        return Current = order[Math.Max(0, index - 1)];
    }

    public bool Append(string path)
    {
        if (Tracks.Contains(path)) return false;
        Tracks.Add(path);
        Shuffled?.Add(path);
        return true;
    }

    public void PlayNext(string path)
    {
        if (path == Current) return;
        void Insert(List<string> list)
        {
            list.Remove(path);
            list.Insert(Current == null ? 0 : list.IndexOf(Current) + 1, path);
        }
        Insert(Tracks);
        if (Shuffled != null) Insert(Shuffled);
    }

    public void Retain(HashSet<string> paths)
    {
        var kept = new HashSet<string>();
        Tracks.RemoveAll(path => !paths.Contains(path) || !kept.Add(path));
        if (Current != null && !kept.Contains(Current)) Current = null;
        Shuffled?.RemoveAll(path => !kept.Contains(path));
        if (Shuffled != null && (Shuffled.Count != Tracks.Count || !kept.SetEquals(Shuffled))) Shuffle();
        if (!Enum.IsDefined(Repeat)) Repeat = RepeatMode.All;
    }
}
