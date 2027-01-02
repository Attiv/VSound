import MusicCore
import XCTest

private final class OnlineFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let body: String
        var status = 200
        switch url.host {
        case "music.163.com":
            body = #"{"result":{"songs":[{"id":42,"name":"Sonata","dt":135500,"ar":[{"name":"A"},{"name":"B"}]}]}}"#
        case "search.kuwo.cn":
            body = #"""
            {"abslist":[
                {"MUSICRID":"MUSIC_42","NAME":"Mozart&apos;s&nbsp;<em>Lullaby</em>","ARTIST":"A\\\\u0026B","ALBUM":"null","DURATION":"135"},
                {"MUSICRID":"MUSIC_42","NAME":"Duplicate"}, {"MUSICRID":"MUSIC_43","NAME":"  "},
                {"MUSICRID":"MUSIC_null","NAME":"Missing ID"}]}
            """#
        case "c.y.qq.com":
            body = #"{"data":{"song":{"list":[{"songmid":"42","songname":"Allegro","interval":136}]}}}"#
        case "example.org":
            body = #"{"link":"https://example.org/audio.mp3"}"#
        default:
            status = 503; body = "Unavailable"
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class OnlineSourceTests: XCTestCase {
    private func fixtureSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OnlineFixture.self]
        return URLSession(configuration: config)
    }

    func testOnlineSourceOnlyAcceptsHTTPS() {
        XCTAssertNotNil(OnlineSourceScript(urlString: "https://example.com/source.js").url)
        XCTAssertNil(OnlineSourceScript(urlString: "http://example.com/source.js").url)
        XCTAssertNil(OnlineSourceScript(urlString: "javascript:alert(1)").url)
        XCTAssertNil(OnlineSourceScript(urlString: "https://user@example.com/source.js").url)
        XCTAssertNil(OnlineSourceScript(urlString: "https:///path.js").url)
    }

    func testOnlineResultMapsPlatformIdentifiersForLX() {
        let result = OnlineSearchResult(platform: "kg", platformName: "酷狗", sourceID: "ABC123",
                                        title: "Song", artist: "Artist")
        XCTAssertEqual(result.musicInfo["hash"] as? String, "ABC123")
        XCTAssertEqual(result.musicInfo["FileHash"] as? String, "ABC123")
        XCTAssertEqual(result.musicInfo["songName"] as? String, "Song")
    }

    func testLibraryStatePersistsReferencedOnlineResults() throws {
        var state = LibraryState()
        let result = OnlineSearchResult(platform: "wy", platformName: "网易云", sourceID: "42",
                                        title: "Song", artist: "Artist", album: "Album", duration: 120)
        state.favorites = ["wy:42"]
        state.onlineResults = [result]
        let restored = try JSONDecoder().decode(LibraryState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored.onlineResults, [result])
        XCTAssertEqual(restored.favorites, ["wy:42"])
    }

    func testSearchKeepsOtherPlatformsWhenOneFailsAndCleansMetadata() async throws {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let results = await OnlineMusicSearchClient(session: session).search(" Mozart ")
        XCTAssertEqual(results.count, 3)
        let kw = try XCTUnwrap(results.first { $0.id == "kw:42" })
        XCTAssertEqual(kw.title, "Mozart's Lullaby")
        XCTAssertEqual(kw.artist, "A&B")
        XCTAssertEqual(kw.album, "未知专辑")
        XCTAssertEqual(kw.musicInfo["rid"] as? String, "42")
        XCTAssertEqual(kw.musicInfo["interval"] as? String, "2:15")
        let wy = try XCTUnwrap(results.first { $0.id == "wy:42" })
        XCTAssertEqual(wy.artist, "A, B")
        XCTAssertEqual(wy.duration, 135.5)
        XCTAssertEqual(wy.musicInfo["songId"] as? String, "42")
        let tx = try XCTUnwrap(results.first { $0.id == "tx:42" })
        XCTAssertEqual(tx.duration, 136)
        XCTAssertEqual(tx.musicInfo["mid"] as? String, "42")
    }

    func testFallbackRanksSameSongOnOtherPlatformsFirst() {
        let original = OnlineSearchResult(platform: "tx", platformName: "QQ音乐", sourceID: "004HJEjn14WzAG",
                                          title: "驾鹤西去", artist: "裁缝铺", album: "驾鹤西去", duration: 240)
        let podcast = OnlineSearchResult(platform: "kw", platformName: "酷我", sourceID: "1", title: "第046集 思乡中驾鹤西去",
                                         artist: "天下书盟", duration: 900)
        let otherArtist = OnlineSearchResult(platform: "kg", platformName: "酷狗", sourceID: "2", title: "驾鹤西去",
                                             artist: "Bunny！", duration: 240)
        let sameSong = OnlineSearchResult(platform: "wy", platformName: "网易云", sourceID: "2609512130", title: "驾鹤西去",
                                          artist: "裁缝铺", duration: 242)
        let liveSameArtist = OnlineSearchResult(platform: "wy", platformName: "网易云", sourceID: "3373842911",
                                                title: "驾鹤西去 (Live版)", artist: "裁缝铺", duration: 200)
        let ranked = OnlineSourceFallback.rankAlternatives(in: [podcast, otherArtist, sameSong, liveSameArtist, original], for: original)
        XCTAssertEqual(ranked.map(\.id), ["wy:2609512130", "kg:2", "wy:3373842911"])
        XCTAssertTrue(OnlineSourceFallback.rankAlternatives(in: [sameSong], for: original, excluding: ["wy:2609512130"]).isEmpty)
    }

    func testFallbackSearchQueriesPreferTitleAndPrimaryArtist() {
        let result = OnlineSearchResult(platform: "tx", platformName: "QQ音乐", sourceID: "1", title: "驾鹤西去", artist: "和乐府, 方世杰")
        XCTAssertEqual(OnlineSourceFallback.searchQueries(for: result), ["驾鹤西去 和乐府", "驾鹤西去"])
        XCTAssertEqual(OnlineSourceFallback.baseTitleKey("驾鹤西去（DJ LayE版）"), OnlineSourceFallback.baseTitleKey("驾鹤西去"))
        XCTAssertEqual(OnlineSourceFallback.primaryArtist("A / B / C"), "A")
    }

    func testLXRequestProvidesBothResponseAndBodyAfterFailedLoad() async throws {
        let session = fixtureSession()
        defer { session.invalidateAndCancel() }
        let runtime = LXSourceRuntime(script: .init(urlString: "fixture.js"), session: session)
        do {
            try await runtime.load(source: "lx.send('inited', {sources: {tx:{}}})")
            XCTFail("missing request handler")
        } catch OnlineSourceError.noHandler {}
        let ids = await runtime.sourceIDs
        XCTAssertTrue(ids.isEmpty)
        try await runtime.load(source: """
            lx.on('request', ({source, action, info}) => new Promise((resolve, reject) => {
              if (source !== 'kw' || action !== 'musicUrl' || info.type !== '320k') return reject('payload');
              lx.request('https://example.org/music', {}, (err, response, body) => {
                if (err || response.statusCode !== 200 || response.body.link !== body.link) return reject('response');
                resolve(body.link);
              });
            }));
            lx.send('inited', {sources: {kw:{}}});
            """)
        let url = try await runtime.resolve(platform: "kw", musicInfo: [:])
        XCTAssertEqual(url.absoluteString, "https://example.org/audio.mp3")
    }
}
