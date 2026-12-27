using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Web;

namespace VSound;

sealed record CloudEntry(string Id, string Name, bool Folder, long? Size = null, string Revision = "")
{
    public string Kind => Folder ? "文件夹" : Path.GetExtension(Name).TrimStart('.').ToUpperInvariant();
}

sealed class CloudDrive(bool google, string accessToken, HttpClient http)
{
    const string Callback = "http://127.0.0.1:53682/oauth/callback";
    const string GoogleFiles = "https://www.googleapis.com/drive/v3/files";
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
    {
        MaxResponseContentBufferSize = 8 * 1024 * 1024, Timeout = TimeSpan.FromSeconds(45)
    };
    public CloudEntry Root => new(google ? "root" : "", google ? "Google Drive" : "Dropbox", true);
    private static string Escape(string text) => Uri.EscapeDataString(text);
    private static string Base64Url(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    public static string? AuthorizationCode(string line, string state)
    {
        var parts = line.Split(' ');
        if (parts.Length != 3 || parts[0] != "GET" || !parts[1].StartsWith("/oauth/callback?", StringComparison.Ordinal)
            || !parts[2].StartsWith("HTTP/1.", StringComparison.Ordinal)) return null;
        var query = HttpUtility.ParseQueryString(parts[1].Split('?', 2)[1]);
        if (query["state"] != state) return null;
        if (query["error"] != null) throw new InvalidDataException("未获得网盘授权。");
        return query.GetValues("code") is [string code] && code.Length > 0 ? code : null;
    }

    private static async Task<string> Authorize(string url, string state, CancellationToken token)
    {
        using var listener = new TcpListener(IPAddress.Loopback, 53682);
        listener.Start();
        Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        while (true)
        {
            using var connection = await listener.AcceptTcpClientAsync(token);
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeout.CancelAfter(TimeSpan.FromSeconds(5));
            using var stream = connection.GetStream();
            try
            {
                var bytes = new byte[16384];
                int used = 0;
                while (used < bytes.Length)
                {
                    int count = await stream.ReadAsync(bytes.AsMemory(used), timeout.Token);
                    if (count == 0) break;
                    used += count;
                    if (bytes.AsSpan(0, used).IndexOf("\r\n\r\n"u8) < 0) continue;
                    var headers = Encoding.ASCII.GetString(bytes, 0, used).Split("\r\n");
                    if (!headers.Contains("Host: 127.0.0.1:53682", StringComparer.OrdinalIgnoreCase)) break;
                    var code = AuthorizationCode(headers[0], state);
                    if (code == null) break;
                    await stream.WriteAsync("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\n\r\nReturn to VSound. You can close this window."u8.ToArray(), token);
                    return code;
                }
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested) { }
            catch (IOException) { }
        }
    }

    public static async Task<CloudDrive> Connect(bool google, string id, string secret, CancellationToken token)
    {
        if (string.IsNullOrWhiteSpace(id)) throw new InvalidDataException("请先在设置中填写对应的网盘应用 ID。");
        var state = Base64Url(RandomNumberGenerator.GetBytes(32));
        var verifier = Base64Url(RandomNumberGenerator.GetBytes(48));
        var challenge = Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        var endpoint = google ? "https://accounts.google.com/o/oauth2/v2/auth" : "https://www.dropbox.com/oauth2/authorize";
        var scope = google ? "https://www.googleapis.com/auth/drive.readonly" : "files.metadata.read files.content.read";
        string url = $"{endpoint}?response_type=code&client_id={Escape(id)}&redirect_uri={Escape(Callback)}" +
                     $"&scope={Escape(scope)}&state={state}&code_challenge_method=S256&code_challenge={challenge}";
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromMinutes(3));
        var code = await Authorize(url, state, timeout.Token);
        Dictionary<string, string> fields = new()
        {
            ["grant_type"] = "authorization_code", ["client_id"] = id, ["code"] = code,
            ["redirect_uri"] = Callback, ["code_verifier"] = verifier
        };
        if (google && secret.Length > 0) fields.Add("client_secret", secret);
        using var body = new FormUrlEncodedContent(fields);
        using var response = await Client.PostAsync(google ? "https://oauth2.googleapis.com/token" :
            "https://api.dropboxapi.com/oauth2/token", body, token);
        response.EnsureSuccessStatusCode();
        using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(token));
        var access = doc.RootElement.GetProperty("access_token").GetString();
        if (string.IsNullOrWhiteSpace(access)) throw new InvalidDataException("网盘没有返回有效授权。");
        return new(google, access, Client);
    }

    public async Task<List<CloudEntry>> List(string parent, CancellationToken token)
    {
        List<CloudEntry> entries = [];
        HashSet<string> seen = [];
        string? cursor = null;
        do
        {
            using var request = new HttpRequestMessage();
            request.Headers.Authorization = new("Bearer", accessToken);
            if (google)
            {
                var filter = Escape($"'{parent.Replace("\\", "\\\\").Replace("'", "\\'")}' in parents and trashed = false");
                request.RequestUri = new($"{GoogleFiles}?q={filter}&pageSize=500&fields=nextPageToken,files(id,name,mimeType,size,version,capabilities(canDownload))" +
                    (cursor == null ? "" : $"&pageToken={Escape(cursor)}"));
            }
            else
            {
                request.Method = HttpMethod.Post;
                request.RequestUri = new("https://api.dropboxapi.com/2/files/list_folder" + (cursor == null ? "" : "/continue"));
                request.Content = cursor == null ? JsonContent.Create(new { path = parent }) : JsonContent.Create(new { cursor });
            }
            using var response = await http.SendAsync(request, token);
            response.EnsureSuccessStatusCode();
            using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(token));
            var root = doc.RootElement;
            foreach (var item in root.GetProperty(google ? "files" : "entries").EnumerateArray())
            {
                string Get(string key) => item.TryGetProperty(key, out var v) ? v.ToString() : "";
                string name = Get("name"), id = Get("id"), type = Get(google ? "mimeType" : ".tag");
                bool folder = type == (google ? "application/vnd.google-apps.folder" : "folder");
                if (name.Length == 0 || id.Length == 0 || id is "." or "..") continue;
                if (!folder && (!Library.Extensions.Contains(Path.GetExtension(name), StringComparer.OrdinalIgnoreCase)
                    || type.StartsWith("application/vnd.google-apps.") || (!google && type != "file")
                    || item.TryGetProperty("capabilities", out var caps) && caps.TryGetProperty("canDownload", out var can) && !can.GetBoolean())) continue;
                entries.Add(new(id, name, folder, long.TryParse(Get("size"), out long size) ? size : null, Get(google ? "version" : "rev")));
            }
            cursor = google ? (root.TryGetProperty("nextPageToken", out var next) ? next.GetString() : null)
                : root.GetProperty("has_more").GetBoolean() ? root.GetProperty("cursor").GetString() : null;
            if (cursor != null && !seen.Add(cursor)) throw new InvalidDataException("网盘分页重复，请重新连接。");
        } while (cursor != null);
        return entries.OrderByDescending(x => x.Folder).ThenBy(x => x.Name).ToList();
    }

    public async Task<string> Download(CloudEntry entry, string cache, CancellationToken token)
    {
        var ext = Path.GetExtension(entry.Name).ToLowerInvariant();
        if (entry.Folder || !Library.Extensions.Contains(ext) || entry.Id is "." or ".." or "")
            throw new InvalidDataException("不是支持的音频文件。");
        // Do not use a remote filename or ID as a local path component.
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes($"{Root.Name}\n{entry.Id}\n{entry.Revision}")));
        var path = Path.Combine(cache, key + ext);
        if (File.Exists(path) && entry.Size > 0 && entry.Revision != "" && new FileInfo(path).Length == entry.Size) return path;
        using var request = new HttpRequestMessage(google ? HttpMethod.Get : HttpMethod.Post,
            google ? $"{GoogleFiles}/{Escape(entry.Id)}?alt=media" : "https://content.dropboxapi.com/2/files/download");
        request.Headers.Authorization = new("Bearer", accessToken);
        if (!google) request.Headers.Add("Dropbox-API-Arg", JsonSerializer.Serialize(new { path = entry.Id }));
        using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token);
        response.EnsureSuccessStatusCode();
        Directory.CreateDirectory(cache);
        string temp = path + "." + Guid.NewGuid().ToString("N") + ".part";
        try
        {
            await using (var file = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920, true))
            {
                await response.Content.CopyToAsync(file, token);
                if (file.Length == 0 || entry.Size != null && file.Length != entry.Size)
                    throw new InvalidDataException("下载不完整，请重试。");
            }
            token.ThrowIfCancellationRequested();
            File.Move(temp, path, true);
            return path;
        }
        finally { File.Delete(temp); }
    }
}
