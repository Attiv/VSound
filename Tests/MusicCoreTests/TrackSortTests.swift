import Foundation
@testable import MusicCore
import XCTest

final class TrackSortTests: XCTestCase {
    private func track(_ title: String, artist: String = "未知歌手", album: String = "未知专辑",
                       duration: Double = 0, trackNumber: Int = 0) -> Track {
        Track(url: URL(fileURLWithPath: "/music/\(title).mp3"), folderID: UUID(), title: title,
              artist: artist, album: album, duration: duration, trackNumber: trackNumber)
    }

    func testTitleSortsChineseByPinyinAndNumbersNaturally() {
        let tracks = [track("周杰伦"), track("歌曲10"), track("阿刁"), track("歌曲2"), track("告白气球")]
        let ascending = TrackSort(field: .title).sorted(tracks).map(\.title)
        XCTAssertEqual(ascending, ["阿刁", "告白气球", "歌曲2", "歌曲10", "周杰伦"])
        let descending = TrackSort(field: .title, ascending: false).sorted(tracks).map(\.title)
        XCTAssertEqual(descending, ["周杰伦", "歌曲10", "歌曲2", "告白气球", "阿刁"])
    }

    func testArtistSortGroupsByAlbumThenTrack() {
        let tracks = [
            track("晴天", artist: "周杰伦", album: "叶惠美", trackNumber: 2),
            track("以父之名", artist: "周杰伦", album: "叶惠美", trackNumber: 1),
            track("稻香", artist: "周杰伦", album: "魔杰座", trackNumber: 1),
            track("阿刁", artist: "赵雷", album: "无法长大", trackNumber: 3),
            track("成都", artist: "赵雷", album: "无法长大", trackNumber: 1)
        ]
        let sorted = TrackSort(field: .artist).sorted(tracks)
        XCTAssertEqual(sorted.map(\.title), ["成都", "阿刁", "稻香", "以父之名", "晴天"])
        XCTAssertEqual(TrackSort(field: .artist, ascending: false).sorted(tracks).map(\.title),
                       ["晴天", "以父之名", "稻香", "阿刁", "成都"])
    }

    func testAlbumSortKeepsTrackOrderAndPutsUnknownNumbersLast() {
        let tracks = [
            track("无编号", album: "同名专辑", trackNumber: 0),
            track("第二首", album: "同名专辑", trackNumber: 2),
            track("第一首", album: "同名专辑", trackNumber: 1),
            track("别的专辑", album: "另一张", trackNumber: 1)
        ]
        let ascending = TrackSort(field: .album).sorted(tracks).map(\.title)
        XCTAssertEqual(ascending, ["别的专辑", "第一首", "第二首", "无编号"])
        let byNumber = TrackSort(field: .trackNumber).sorted(tracks).map(\.title)
        XCTAssertEqual(byNumber, ["别的专辑", "第一首", "第二首", "无编号"])
        let byNumberDescending = TrackSort(field: .trackNumber, ascending: false).sorted(tracks).map(\.title)
        XCTAssertEqual(byNumberDescending.last, "无编号")
    }

    func testDurationSortUsesTieBreakers() {
        let tracks = [
            track("长歌", duration: 300),
            track("短歌", duration: 60),
            track("同长B", duration: 120),
            track("同长A", duration: 120)
        ]
        XCTAssertEqual(TrackSort(field: .duration).sorted(tracks).map(\.title), ["短歌", "同长A", "同长B", "长歌"])
        XCTAssertEqual(TrackSort(field: .duration, ascending: false).sorted(tracks).map(\.title),
                       ["长歌", "同长B", "同长A", "短歌"])
    }

    func testPreferencesWithoutSortKeysStillDecode() throws {
        var legacy = PlayerPreferences()
        legacy.librarySort = nil
        legacy.albumSort = nil
        let legacyData = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: legacyData, as: UTF8.self).contains("librarySort"))
        let decoded = try JSONDecoder().decode(PlayerPreferences.self, from: legacyData)
        XCTAssertNil(decoded.librarySort)
        XCTAssertNil(decoded.albumSort)

        var preferences = PlayerPreferences()
        preferences.librarySort = TrackSort(field: .artist, ascending: false)
        preferences.albumSort = TrackSort(field: .duration, ascending: true)
        let restored = try JSONDecoder().decode(PlayerPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(restored.librarySort, TrackSort(field: .artist, ascending: false))
        XCTAssertEqual(restored.albumSort, TrackSort(field: .duration, ascending: true))
    }
}