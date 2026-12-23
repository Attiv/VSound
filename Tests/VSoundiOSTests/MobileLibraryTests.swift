import XCTest
import AVFoundation
import MediaPlayer
@testable import VSoundiOS

final class MobileLibraryTests: XCTestCase {
    func testCopyDedupDecodeAndReloadWithoutSourceFile() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let originals = base.appendingPathComponent("Originals")
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        let tone = originals.appendingPathComponent("Compiler - Tone A.wav")
        try makeTone(tone, frequency: 392)
        let same = originals.appendingPathComponent("duplicate.wav")
        try FileManager.default.copyItem(at: tone, to: same)
        let basePaths = MobilePaths(root: base.appendingPathComponent("App"))
        let library = MobileLibrary(paths: basePaths)
        let empty = try await library.read()
        XCTAssertTrue(empty.songs.isEmpty)
        let result = await library.importFiles([originals], existing: [])
        XCTAssertEqual(result.songs.count, 1)
        XCTAssertEqual(result.duplicates, 1)
        XCTAssertEqual(result.failures, 0)
        var record = MobileSnapshot()
        record.songs = result.songs
        let imported = try XCTUnwrap(record.songs.first)
        record.queue.start(imported.id, in: [imported.id])
        record.position = 0.5
        record.favorites.insert(imported.id)
        try await library.save(record)
        try FileManager.default.removeItem(at: originals)
        let relaunched = MobileLibrary(paths: basePaths)
        let restored = try await relaunched.read()
        XCTAssertEqual(restored.queue.currentID, imported.id)
        XCTAssertEqual(restored.position, 0.5)
        XCTAssertEqual(restored.favorites, [imported.id])
        let local = try XCTUnwrap(basePaths.audio(imported))
        XCTAssertEqual(local.deletingLastPathComponent().lastPathComponent, imported.id)
        XCTAssertGreaterThan(try AVAudioFile(forReading: local).length, 1000)
    }

    @MainActor func testPlayerQueueSeekAndRestorePaused() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let a = base.appendingPathComponent("Alpha.wav"), b = base.appendingPathComponent("Bravo.wav")
        try makeTone(a, frequency: 277)
        try makeTone(b, frequency: 442)
        let store = MobileLibrary(paths: MobilePaths(root: base.appendingPathComponent("App")))
        let model = MobilePlayer(store: store, integratesWithSystem: false)
        await model.restore()
        XCTAssertTrue(model.loaded)
        XCTAssertTrue(model.state.songs.isEmpty)
        XCTAssertFalse(model.playing)
        await model.importSelections([a,b])
        let queue = model.state.songs
        XCTAssertEqual(queue.map(\.title), ["Alpha", "Bravo"])
        guard let first = queue.first, let second = queue.last else { return }
        model.start(first, in: queue)
        XCTAssertTrue(model.playing)
        try await Task.sleep(nanoseconds: 850_000_000)
        XCTAssertGreaterThan(model.position, 0.24)
        model.pause()
        model.next()
        XCTAssertEqual(model.current?.id, second.id)
        XCTAssertFalse(model.playing)
        model.favorite(second)
        model.seek(1.1)
        model.setSort(TrackSort(field: .artist, ascending: false))
        await model.persist()
        let reopened = MobilePlayer(store: store, integratesWithSystem: false)
        await reopened.restore()
        XCTAssertEqual(reopened.current?.id, second.id)
        XCTAssertFalse(reopened.playing)
        XCTAssertEqual(reopened.position, 1.1, accuracy: 0.04)
        XCTAssertTrue(reopened.state.favorites.contains(second.id))
        XCTAssertEqual(reopened.sort, TrackSort(field: .artist, ascending: false))
        XCTAssertEqual(reopened.state.songs.map(\.title), ["Bravo", "Alpha"])
    }

    func testMobileSongSortingAndLegacyDecode() throws {
        let songs = [
            MobileSong(id: "a", name: "a.wav", title: "歌曲10", artist: "周杰伦", album: "专辑",
                       duration: 180, artwork: nil, fileSize: 1, trackNumber: 0),
            MobileSong(id: "b", name: "b.wav", title: "歌曲2", artist: "周杰伦", album: "专辑",
                       duration: 180, artwork: nil, fileSize: 1, trackNumber: 2),
            MobileSong(id: "c", name: "c.wav", title: "阿刁", artist: "赵雷", album: "无法长大",
                       duration: 240, artwork: nil, fileSize: 1, trackNumber: 3)
        ]
        XCTAssertEqual(TrackSort(field: .title).sorted(songs).map(\.title), ["阿刁", "歌曲2", "歌曲10"])
        XCTAssertEqual(TrackSort(field: .album).sorted(songs).map(\.title), ["阿刁", "歌曲2", "歌曲10"])
        XCTAssertEqual(TrackSort(field: .duration, ascending: false).sorted(songs).map(\.title),
                       ["阿刁", "歌曲10", "歌曲2"])

        let legacySong = Data(#"{"id":"a","name":"a.wav","title":"Legacy","artist":"A","album":"B","duration":1.5,"artwork":null,"fileSize":2}"#.utf8)
        let decodedSong = try JSONDecoder().decode(MobileSong.self, from: legacySong)
        XCTAssertEqual(decodedSong.trackNumber, 0)

        var snapshot = MobileSnapshot()
        snapshot.librarySort = nil
        let legacySnapshot = try JSONEncoder().encode(snapshot)
        XCTAssertNil(try JSONDecoder().decode(MobileSnapshot.self, from: legacySnapshot).librarySort)

        snapshot.librarySort = TrackSort(field: .duration, ascending: false)
        let restored = try JSONDecoder().decode(MobileSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(restored.librarySort, TrackSort(field: .duration, ascending: false))
    }

    @MainActor func testSystemPlaybackSessionAndNowPlayingMetadata() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("Test Artist - System Tone.wav")
        try makeTone(file, frequency: 335)
        let library = MobileLibrary(paths: MobilePaths(root: base.appendingPathComponent("App")))
        let model = MobilePlayer(store: library)
        await model.restore()
        await model.importSelections([file])
        let song = try XCTUnwrap(model.state.songs.first)
        model.start(song, in: [song])
        XCTAssertTrue(model.playing)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
        let nowPlaying = MPNowPlayingInfoCenter.default()
        XCTAssertEqual(nowPlaying.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "System Tone")
        XCTAssertEqual(nowPlaying.nowPlayingInfo?[MPMediaItemPropertyArtist] as? String, "Test Artist")
        XCTAssertEqual(nowPlaying.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
        XCTAssertTrue(MPRemoteCommandCenter.shared().pauseCommand.isEnabled)
        model.pause()
        XCTAssertEqual(nowPlaying.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        XCTAssertTrue(MPRemoteCommandCenter.shared().playCommand.isEnabled)
    }

    private func makeTone(_ url: URL, frequency: Double) throws {
        let rate = 16_000, frames = rate * 3
        var bytes = Data()
        func number(_ value: UInt32, count: Int) {
            for shift in 0..<count { bytes.append(UInt8(truncatingIfNeeded: value >> (shift * 8))) }
        }
        func text(_ value: String) { bytes.append(contentsOf: value.utf8) }
        text("RIFF"); number(UInt32(36 + frames * 2), count: 4)
        text("WAVEfmt "); number(16, count: 4); number(1, count: 2); number(1, count: 2)
        number(UInt32(rate), count: 4); number(UInt32(rate * 2), count: 4); number(2, count: 2); number(16, count: 2)
        text("data"); number(UInt32(frames * 2), count: 4)
        for frame in 0..<frames {
            let sample = sin(Double(frame) * 2 * .pi * frequency / Double(rate)) * 1350
            number(UInt32(UInt16(bitPattern: Int16(sample))), count: 2)
        }
        try bytes.write(to: url, options: .atomic)
    }
}
