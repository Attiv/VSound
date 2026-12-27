using System.Net;
using System.Text;
using VSound;

static class SourceChecks
{
    static void Check(bool ok, string label)
    {
        if (!ok) throw new InvalidOperationException(label);
    }

    public static async Task Run(string root)
    {
        var playlist = Online.Playlist("#EXTM3U\n#EXTINF:23,维音\nsample.mp3\nsample.mp3\nhttp://example.org/a\nfile:///C:/x\nhttps://u:p@host/a",
            new Uri("https://example.org/test/albums.m3u"));
        Check(playlist.Count == 1 && playlist[0] is { Title: "维音", Address: not null }
            && playlist[0].Address!.AbsoluteUri == "https://example.org/test/sample.mp3", "HTTPS playlist");
        Check(Online.Playlist("https://example.org/s.flac").Single().Address != null, "local playlist");
        foreach (string invalid in new[] { "file:///C:/test.wav", "https://a:b@host/t", "http://example.org/t", "https://localhost/a", "https://example.org/script.js" })
        {
            try
            {
                await Online.Source(invalid, default);
                throw new Exception("unsafe audio URL accepted");
            }
            catch (InvalidDataException) { }
        }
        string[] samples = [
            """{"result":{"songs":[{"name":"A","ar":[{"name":"artist"}],"id":7,"dt":92000,"al":{"name":"First"}}]}}""",
            """{"data":{"song":{"list":[{"songname":"B","singer":[{"name":"artist"}],"songmid":"a9"}]}}}""",
            """{'abslist':[{'NAME':'C','ARTIST':'artist','MUSICRID':'MUSIC_123','ALBUM':'A\'s "album"'}]}""",
            """{"data":{"lists":[{"SongName":"D","SingerName":"artist","FileHash":"CD23"}]}}"""
        ];
        for (int i = 0; i < samples.Length; i++)
        {
            var song = Online.Parse(i, samples[i]).Single();
            Check(song.Artist == "artist" && song.Title[0] == 'A' + i && song.Address == null && song.Id.Length > 0, "metadata provider");
        }
        await CheckLx(root, samples.Select((sample, i) => Online.Parse(i, sample).Single()).ToArray());
        Check(CloudDrive.AuthorizationCode("GET /oauth/callback?state=x&code=A%2BB HTTP/1.1", "x") == "A+B", "callback decoding");
        foreach (string invalid in new[] { "state=y&code=A", "state=x&code=A&code=B", "state=x&code=", "state=x&state=x&code=A" })
            Check(CloudDrive.AuthorizationCode($"GET /oauth/callback?{invalid} HTTP/1.1", "x") == null, "invalid callback");
        Check(CloudDrive.AuthorizationCode("GET /bad?state=x&code=A HTTP/1.1", "x") == null, "callback path");
        foreach (var google in new[] { true, false })
        {
            var handler = new DriveHandler(google);
            using var http = new HttpClient(handler);
            var drive = new CloudDrive(google, "test-only", http);
            var entries = await drive.List(drive.Root.Id, default);
            Check(entries.Count == 2 && entries[0].Folder && entries[1].Size == 3, "folder traversal, paging, audio filter");
            string path = await drive.Download(entries[1], root, default);
            Check(Path.GetDirectoryName(path) == root && File.ReadAllText(path) == "abc", "safe cache name and content");
            Check(path == await drive.Download(entries[1], root, default) && handler.Requests == 3, "reuse unchanged download");
            try
            {
                await drive.Download(entries[1] with { Size = 4 }, root, default);
                throw new Exception("truncated download accepted");
            }
            catch (InvalidDataException) { }
            Check(File.ReadAllText(path) == "abc" && !Directory.EnumerateFiles(root, "*.part").Any(), "atomic cache");
        }
        Console.WriteLine("PASS: all four catalogs, HTTPS playlists, OAuth callback, both cloud providers, paging and cache integrity");
    }

    static async Task CheckLx(string root, OnlineSong[] songs)
    {
        const string script = """
            const { on, send, EVENT_NAMES, request } = lx;
            send(EVENT_NAMES.inited, {meta:{name:'Fixture'}, sources:{wy:{},tx:{},kg:{},kw:{}}});
            on(EVENT_NAMES.request, async ({action, source, info:{type, musicInfo:m}}) => {
              if (action !== 'musicUrl' || type !== '320k' || m.title !== m.name || m.singer !== 'artist') throw Error();
              if (m.id !== ({wy:m.songId, tx:m.mid, kw:m.rid, kg:m.hash})[source]) throw Error();
              if (source === 'wy' && (m.interval !== '1:32' || m.album !== 'First')) throw Error();
              await new Promise(resolve => setTimeout(resolve, 5));
              return new Promise((resolve, reject) => request('https://library.invalid/resolve', {
                method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({id:m.id})},
                (err, res, body) => err || res.statusCode !== 200 ? reject(err) : resolve(body.url)));
            });
            """;
        var path = Path.Combine(root, "fixture.js");
        File.WriteAllText(path, script);
        var source = await LxSource.Import(path, true, default);
        Check(source.Name == "Fixture", "LX initialization");
        var state = Path.Combine(root, "lx.json");
        new Library { Sources = [source, source with { Enabled = false }] }.Save(state);
        Check(Library.Load(state).Sources.SequenceEqual([source, source with { Enabled = false }]), "LX persistence");
        using var http = new HttpClient(new FixtureHandler());
        foreach (var song in songs)
        {
            LxSource Handler(string body) => new("Test", "lx.on('request', () => " + body + ")", true);
            var wrong = Handler("'https://wrong.invalid/audio'");
            var attempts = new Queue<(OnlineSong, LxSource)>();
            attempts.Enqueue((song, wrong with { Enabled = false }));
            attempts.Enqueue((song, Handler("'file:///bad'")));
            attempts.Enqueue((song, Handler("Promise.reject('no')")));
            attempts.Enqueue((song, wrong with { Script = "lx.send('inited',{sources:{other:{}}});" + wrong.Script }));
            attempts.Enqueue((song, source));
            attempts.Enqueue((song, Handler("'https://backup.invalid/audio'")));
            var url = await LxSource.Resolve(attempts, default, http);
            Check(url?.AbsoluteUri == $"https://library.invalid/{song.Id}.wav", $"LX {song.Provider} callback and fallback: {url}");
            Check((await LxSource.Resolve(attempts, default))?.Host == "backup.invalid", "retry after media failure");
        }
        Check(songs[0].Alternative(songs[1] with { Title = "A" }) &&
            !songs[0].Alternative(songs[1] with { Title = "A", Duration = 120 }), "matching recording");
        using var cancel = new CancellationTokenSource(100);
        var pending = new LxSource("wait", "lx.on('request', () => new Promise(r => setTimeout(r,10000)))", true);
        try
        {
            await LxSource.Resolve(new([(songs[0], pending)]), cancel.Token);
            throw new Exception("canceled LX lookup continued");
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { }
        Console.WriteLine("PASS: LX import, preferences, four providers, timers, async HTTPS fixture, fallback and cancellation");
    }

    sealed class FixtureHandler : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Check(request.RequestUri!.AbsoluteUri == "https://library.invalid/resolve" &&
                request.Method == HttpMethod.Post && request.Content!.Headers.ContentType?.MediaType == "application/json", "LX HTTP");
            using var doc = System.Text.Json.JsonDocument.Parse(await request.Content!.ReadAsStringAsync(token));
            string url = $"https://library.invalid/{doc.RootElement.GetProperty("id").GetString()}.wav";
            await Task.Delay(5, token);
            return new(HttpStatusCode.OK) { Content = new StringContent(System.Text.Json.JsonSerializer.Serialize(new { url })) };
        }
    }

    sealed class DriveHandler(bool google) : HttpMessageHandler
    {
        public int Requests { get; private set; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Check(request.Headers.Authorization?.ToString() == "Bearer test-only", "missing authorization");
            string uri = request.RequestUri!.AbsoluteUri;
            string body = request.Content == null ? "" : await request.Content.ReadAsStringAsync(token);
            string response = ++Requests switch
            {
                1 when google && uri.Contains("googleapis.com/drive/v3/files?") =>
                    """{"files":[{"id":"a","name":"Folder","mimeType":"application/vnd.google-apps.folder"}],"nextPageToken":"next"}""",
                1 when !google && body.Contains("\"path\":\"\"") =>
                    """{"entries":[{".tag":"folder","id":"id:a","name":"Folder"}],"has_more":true,"cursor":"next"}""",
                2 when google && uri.Contains("pageToken=next") =>
                    """{"files":[{"id":"b","name":"../evil.mp3","size":"3","version":"1"},{"id":"c","name":"skip.txt"}]}""",
                2 when !google && body.Contains("\"cursor\":\"next\"") =>
                    """{"entries":[{".tag":"file","id":"id:b","name":"../evil.mp3","size":3,"rev":"1"}],"has_more":false}""",
                >= 3 when google && uri.EndsWith("/b?alt=media") => "abc",
                >= 3 when !google && request.Headers.Contains("Dropbox-API-Arg") && uri.EndsWith("/files/download") => "abc",
                _ => throw new InvalidOperationException("Unexpected cloud request")
            };
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(response, Encoding.UTF8) };
        }
    }
}
