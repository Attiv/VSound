using System.IO;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using Jint;

namespace VSound;

sealed record LxSource(string Name, string Script, bool Enabled)
{
    public override string ToString() => Name;
    public const int Limit = 2 * 1024 * 1024;
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false, UseCookies = false })
    {
        MaxResponseContentBufferSize = Limit, Timeout = TimeSpan.FromSeconds(12)
    };

    public static async Task<LxSource> Import(string location, bool local, CancellationToken token)
    {
        string script, label;
        if (local)
        {
            if (new FileInfo(location).Length > Limit) throw new InvalidDataException("脚本不能超过 2 MB。");
            script = await File.ReadAllTextAsync(location, new UTF8Encoding(false, true), token);
            label = Path.GetFileName(location);
        }
        else
        {
            if (!Uri.TryCreate(location, UriKind.Absolute, out var uri) || !Online.Valid(uri))
                throw new InvalidDataException("请输入不含账号密码的 HTTPS 脚本地址。");
            script = await Client.GetStringAsync(uri, token);
            label = uri.Host;
        }
        var source = new LxSource(label, script, true);
        string name = await source.Run(null, Client, token);
        return string.IsNullOrWhiteSpace(name) ? source : source with { Name = name[..Math.Min(name.Length, 80)] };
    }

    // Each attempt gets fresh script state; only primitive strings cross the JS boundary.
    private Task<string> Run(OnlineSong? song, HttpClient http, CancellationToken token) => Task.Run(async () =>
    {
        if (Encoding.UTF8.GetByteCount(Script) > Limit) throw new InvalidDataException("脚本不能超过 2 MB。");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromSeconds(15));
        using var engine = new Engine(o =>
        {
            o.ExperimentalFeatures = ExperimentalFeature.TaskInterop;
            o.LimitMemory(48 * 1024 * 1024).LimitRecursion(96).MaxStatements(1_000_000)
                .CancellationToken(deadline.Token).TimeoutInterval(TimeSpan.FromSeconds(3));
            o.Constraints.MaxArraySize = Limit;
            o.Constraints.RegexTimeout = TimeSpan.FromMilliseconds(250);
        });
        int requests = 0, timers = 0;
        try
        {
            engine.SetValue("__fetch", new Func<string, Task<string>>(args =>
                ++requests <= 12 ? Send(http, args, deadline.Token) : Task.FromResult("null")));
            engine.SetValue("__delay", new Func<int, Task>(ms =>
                ++timers <= 128 ? Task.Delay(Math.Clamp(ms, 1, 15000), deadline.Token) : throw new TimeoutException()));
            engine.Execute(Host);
            engine.Execute(Script);
            if (!engine.Evaluate("typeof __lx.handler === 'function'").AsBoolean())
                throw new InvalidDataException("音源没有注册 LX request 接口。");
            if (song == null) return engine.Evaluate("String(__lx.name || '')").AsString();
            engine.SetValue("__song", JsonSerializer.Serialize(new
            {
                source = song.Provider, id = song.Id, title = song.Title, artist = song.Artist,
                album = song.Album, duration = song.Duration, interval = Track.TimeText(song.Duration)
            }));
            var value = await engine.EvaluateAsync("__lx.play(JSON.parse(__song))", cancellationToken: deadline.Token);
            return value.IsString() ? value.AsString() : "";
        }
        finally { deadline.Cancel(); }
    }, token);

    public static async Task<Uri?> Resolve(Queue<(OnlineSong Song, LxSource Source)> attempts,
        CancellationToken token, HttpClient? http = null)
    {
        while (attempts.TryDequeue(out var next))
        {
            token.ThrowIfCancellationRequested();
            if (!next.Source.Enabled) continue;
            try
            {
                string url = await next.Source.Run(next.Song, http ?? Client, token);
                token.ThrowIfCancellationRequested();
                if (Uri.TryCreate(url, UriKind.Absolute, out var uri) && Online.Valid(uri)) return uri;
            }
            catch (Exception) { token.ThrowIfCancellationRequested(); } // A broken source must not stop fallback.
        }
        return null;
    }

    private static async Task<string> Send(HttpClient http, string args, CancellationToken token)
    {
        try
        {
            if (args.Length > Limit) return "null";
            using var doc = JsonDocument.Parse(args);
            var options = doc.RootElement;
            string Field(string name) => options.TryGetProperty(name, out var v) ? v.ToString() : "";
            if (!Uri.TryCreate(Field("url"), UriKind.Absolute, out var uri) || !Online.Valid(uri)) return "null";
            var method = Field("method").ToUpperInvariant();
            if (method is not ("" or "GET" or "POST")) return "null";
            using var request = new HttpRequestMessage(method == "POST" ? HttpMethod.Post : HttpMethod.Get, uri);
            if (method == "POST") request.Content = new StringContent(Field("body"), Encoding.UTF8);
            if (options.TryGetProperty("headers", out var headers) && headers.ValueKind == JsonValueKind.Object)
            {
                foreach (var header in headers.EnumerateObject().Take(32))
                {
                    var key = header.Name.ToLowerInvariant();
                    string value = header.Value.ToString();
                    if (key.Length > 128 || value.Length > 4096 || key is "host" or "content-length" or
                        "transfer-encoding" or "connection" or "proxy-authorization") continue;
                    if (key == "content-type" && request.Content != null)
                        request.Content.Headers.ContentType = System.Net.Http.Headers.MediaTypeHeaderValue.Parse(value);
                    else request.Headers.Add(header.Name, value);
                }
            }
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            if (int.TryParse(Field("timeout"), out int ms) && ms > 0) timeout.CancelAfter(ms);
            using var response = await http.SendAsync(request, timeout.Token);
            var body = await response.Content.ReadAsStringAsync(timeout.Token);
            return JsonSerializer.Serialize(new
            {
                statusCode = (int)response.StatusCode, body,
                headers = response.Headers.Concat(response.Content.Headers)
                    .ToDictionary(h => h.Key.ToLowerInvariant(), h => string.Join(", ", h.Value))
            });
        }
        catch (Exception) { return "null"; }
    }

    private const string Host = """
        globalThis.console = {log(){}, info(){}, warn(){}, error(){}, debug(){}};
        const __lx = {
          play({source, id, title, artist, album, duration, interval}) {
            if (this.sources && !Object.hasOwn(this.sources, source)) return null;
            const musicInfo = {id, songmid:id, name:title, title, songName:title, artist, singer:artist, album, duration, interval};
            Object.assign(musicInfo, {wy:{songId:id}, tx:{mid:id}, kw:{rid:id, musicId:id}, kg:{hash:id, FileHash:id}}[source]);
            return this.handler({source, action:'musicUrl', info:{musicInfo, type:'320k'}});
          }
        };
        globalThis.lx = {
          EVENT_NAMES: {request:'request', inited:'inited'},
          on(name, fn) { if (name === 'request') __lx.handler = fn; },
          send(name, data) {
            if (name === 'inited') { __lx.name = data?.meta?.name; __lx.sources = data?.sources; }
          },
          request(url, options, callback) {
            __fetch(JSON.stringify({...options, url})).then(text => {
              const result = JSON.parse(text);
              if (!result) return callback('Request failed', null, null);
              try { result.body = JSON.parse(result.body); } catch {}
              callback(null, result, result.body);
            });
          }
        };
        (() => {
          const active = new Set();
          let id = 0;
          function timer(repeat, fn, ms, ...args) {
            const key = ++id;
            active.add(key);
            async function tick() {
              do {
                await __delay(Number(ms) || 1);
                if (!active.has(key)) return;
                fn(...args);
              } while (repeat && active.has(key));
              active.delete(key);
            }
            tick();
            return key;
          }
          globalThis.setTimeout = timer.bind(null, false);
          globalThis.setInterval = timer.bind(null, true);
          globalThis.clearTimeout = globalThis.clearInterval = key => active.delete(key);
        })();
        """;
}
