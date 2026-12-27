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
        Check(playlist.Count == 1 && playlist[0] is { Title: "维音", Stream: true }
            && playlist[0].Address.AbsoluteUri == "https://example.org/test/sample.mp3", "HTTPS playlist");
        Check(Online.Playlist("https://example.org/s.flac").Single().Stream, "local playlist");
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
            """{"result":{"songs":[{"name":"A","ar":[{"name":"artist"}],"id":7}]}}""",
            """{"data":{"song":{"list":[{"songname":"B","singer":[{"name":"artist"}],"songmid":"a9"}]}}}""",
            """{'abslist':[{'NAME':'C','ARTIST':'artist','MUSICRID':'MUSIC_123','ALBUM':'A\'s "album"'}]}""",
            """{"data":{"lists":[{"SongName":"D","SingerName":"artist","FileHash":"CD23"}]}}"""
        ];
        for (int i = 0; i < samples.Length; i++)
        {
            var song = Online.Parse(i, samples[i]).Single();
            Check(song.Artist == "artist" && song.Title[0] == 'A' + i && !song.Stream && song.Address.Scheme == "https", "metadata provider");
        }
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
