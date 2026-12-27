using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace VSound;

sealed record OnlineSong(string Title, string Artist, string Platform, Uri? Address = null,
    string Provider = "", string Id = "", string Album = "", int Duration = 0)
{
    [System.Text.Json.Serialization.JsonIgnore]
    public string Key => "stream:" + (Address == null ? $"{Provider}:{Id}" :
        Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(Encoding.UTF8.GetBytes(Address.AbsoluteUri))));

    public Track ToTrack() => new(Key, Title, Artist, Album.Length > 0 ? Album : Platform, Duration) { Online = this };

    public bool Alternative(OnlineSong other) => other.Provider.Length > 0 && Provider != other.Provider
        && Title.Equals(other.Title, StringComparison.OrdinalIgnoreCase) && Artist.Length > 0
        && Artist.Equals(other.Artist, StringComparison.OrdinalIgnoreCase)
        && (Duration == 0 || other.Duration == 0 || Math.Abs(Duration - other.Duration) <= 5);
}

static class Online
{
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
    {
        Timeout = TimeSpan.FromSeconds(12), MaxResponseContentBufferSize = 2 * 1024 * 1024
    };

    public static bool Valid(Uri? uri) => uri is { IsAbsoluteUri: true, Scheme: "https", UserInfo: "", Fragment: "" }
        && !string.IsNullOrEmpty(uri.Host) && !uri.IsLoopback;

    public static async Task<List<OnlineSong>> Source(string address, CancellationToken token)
    {
        if (!Uri.TryCreate(address, UriKind.Absolute, out var uri) || !Valid(uri))
            throw new InvalidDataException("请输入不含账号密码的 HTTPS 音频或歌单地址。");
        string ext = Path.GetExtension(uri.AbsolutePath).ToLowerInvariant();
        if (ext is ".m3u" or ".m3u8")
        {
            var content = await Client.GetStringAsync(uri, token);
            if (!content.Contains("#EXT-X-", StringComparison.Ordinal)) return Playlist(content, uri);
        }
        else if (ext is ".js" or ".html") throw new InvalidDataException("需要音频地址，不能使用脚本或网页。");
        return [Stream(uri, null)];
    }

    private static OnlineSong Stream(Uri uri, string? label)
    {
        var title = string.IsNullOrWhiteSpace(label) ? Uri.UnescapeDataString(Path.GetFileName(uri.AbsolutePath)) : label;
        return new(string.IsNullOrWhiteSpace(title) ? uri.Host : title, uri.Host, "我的音源", uri);
    }

    public static List<OnlineSong> Playlist(string content, Uri? origin = null)
    {
        List<OnlineSong> tracks = [];
        HashSet<string> seen = [];
        string? title = null;
        using var reader = new StringReader(content);
        while (reader.ReadLine() is { } raw && tracks.Count < 2000)
        {
            string line = raw.Trim().TrimStart('\uFEFF');
            if (line.StartsWith("#EXTINF:") && line.Contains(',')) title = line[(line.IndexOf(',') + 1)..].Trim();
            if (line.Length == 0 || line.StartsWith('#')) continue;
            bool resolved = origin == null ? Uri.TryCreate(line, UriKind.Absolute, out var uri) : Uri.TryCreate(origin, line, out uri);
            if (resolved && uri != null && Valid(uri) && seen.Add(uri.AbsoluteUri))
                tracks.Add(Stream(uri, title));
            title = null;
        }
        if (tracks.Count == 0) throw new InvalidDataException("歌单中未找到可用的 HTTPS 音频。");
        return tracks;
    }

    public static async Task<(List<OnlineSong> Songs, int Failures)> Search(string text, int filter, CancellationToken token)
    {
        string q = Uri.EscapeDataString(text);
        string[] urls = [
            $"https://music.163.com/api/cloudsearch/pc?s={q}&type=1&offset=0&limit=12",
            $"https://c.y.qq.com/soso/fcgi-bin/client_search_cp?format=json&p=1&n=12&w={q}",
            $"https://search.kuwo.cn/r.s?client=kt&all={q}&pn=0&rn=12&ft=music&itemset=web_2013&rformat=json&encoding=utf8",
            $"https://songsearch.kugou.com/song_search_v2?keyword={q}&page=1&pagesize=12"
        ];
        async Task<List<OnlineSong>?> Fetch(int index)
        {
            try { return Parse(index, await Client.GetStringAsync(urls[index], token)); }
            catch (Exception e) when (!token.IsCancellationRequested && e is HttpRequestException or JsonException
                or InvalidOperationException or TaskCanceledException or KeyNotFoundException) { return null; }
        }
        var groups = await Task.WhenAll(Enumerable.Range(0, urls.Length)
            .Where(i => filter == 0 || i + 1 == filter).Select(Fetch));
        token.ThrowIfCancellationRequested();
        if (groups.All(group => group == null)) throw new InvalidDataException("平台暂不可用，请切换平台或稍后再试。");
        return (groups.SelectMany(group => group ?? []).DistinctBy(song => song.Key).ToList(),
            groups.Count(group => group == null));
    }

    public static List<OnlineSong> Parse(int index, string json)
    {
        if (index == 2 && json.TrimStart().StartsWith("{'", StringComparison.Ordinal))
            json = NormalizeKuwo(json);
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;
        var songs = index switch
        {
            0 => root.GetProperty("result").GetProperty("songs"),
            1 => root.GetProperty("data").GetProperty("song").GetProperty("list"),
            2 => root.GetProperty("abslist"),
            _ => root.GetProperty("data").GetProperty("lists")
        };
        List<OnlineSong> result = [];
        foreach (var song in songs.EnumerateArray().Take(12))
        {
            string Field(string key) => song.TryGetProperty(key, out var value) ? value.ToString() : "";
            string Names(string key) => song.TryGetProperty(key, out var names)
                ? string.Join("、", names.EnumerateArray().Select(x => x.GetProperty("name").GetString())) : "";
            int Seconds(string field, int scale = 1) => int.TryParse(Field(field), out var n) ? Math.Max(0, n / scale) : 0;
            var (name, artist, platform, provider, id, album, duration) = index switch
            {
                0 => (Field("name"), Names("ar"), "网易云", "wy", Field("id"),
                    song.TryGetProperty("al", out var al) && al.ValueKind == JsonValueKind.Object &&
                    al.TryGetProperty("name", out var title) ? title.ToString() : "", Seconds("dt", 1000)),
                1 => (Field("songname"), Names("singer"), "QQ音乐", "tx", Field("songmid"), Field("albumname"), Seconds("interval")),
                2 => (Field("NAME").Length > 0 ? Field("NAME") : Field("SONGNAME"), Field("ARTIST"), "酷我", "kw",
                    Field("MUSICRID").Replace("MUSIC_", ""), Field("ALBUM"), Seconds("DURATION")),
                _ => (Field("SongName"), Field("SingerName"), "酷狗", "kg", Field("FileHash").Length > 0 ? Field("FileHash") : Field("Hash"),
                    Field("AlbumName"), Seconds("Duration"))
            };
            if (string.IsNullOrWhiteSpace(name) || id.Length is 0 or > 128 || !id.All(char.IsAsciiLetterOrDigit)) continue;
            result.Add(new(WebUtility.HtmlDecode(name).Trim(), WebUtility.HtmlDecode(artist).Trim(),
                platform, null, provider, id, WebUtility.HtmlDecode(album), duration));
        }
        return result;
    }

    // Kuwo returns a JSON-like object using single quotes. Convert delimiters, never evaluate the response.
    private static string NormalizeKuwo(string text)
    {
        var result = new StringBuilder(text.Length);
        bool quoted = false;
        for (int i = 0; i < text.Length; i++)
        {
            char ch = text[i];
            if (quoted && ch == '\\' && i + 1 < text.Length)
            {
                if (text[++i] != '\'') result.Append('\\');
                result.Append(text[i]);
            }
            else if (ch == '\'') { quoted = !quoted; result.Append('"'); }
            else if (quoted && ch == '"') result.Append("\\\"");
            else result.Append(ch);
        }
        return result.ToString();
    }
}
