import AVFoundation
import Foundation
@testable import MusicCore
import XCTest

final class PlaybackQueueTests: XCTestCase {
    func testSequentialRepeatAndManualSkip() {
        var queue = PlaybackQueue()
        queue.start("a", in: ["a", "b", "c", "a"])
        XCTAssertEqual(queue.trackIDs, ["a", "b", "c"])
        XCTAssertEqual(queue.next(), "b")
        queue.repeatMode = .one
        XCTAssertEqual(queue.next(automatic: true), "b")
        XCTAssertEqual(queue.next(), "c")
        queue.repeatMode = .off
        XCTAssertNil(queue.next(automatic: true))
        queue.repeatMode = .all
        XCTAssertEqual(queue.next(automatic: true), "a")
    }

    func testShuffleDoesNotRepeatAndPreviousUsesHistory() {
        for _ in 0..<30 {
            var queue = PlaybackQueue()
            queue.start("a", in: ["a", "b", "c", "d", "e"])
            queue.toggleShuffle()
            var heard = ["a"]
            for _ in 0..<4 { heard.append(queue.next()!) }
            XCTAssertEqual(Set(heard).count, 5)
            let last = heard[4]
            XCTAssertEqual(queue.previous(), heard[3])
            XCTAssertEqual(queue.next(), last)
            XCTAssertNotEqual(queue.next(), last)
        }
    }

    func testPlayNextAndRemovingMissingTracks() {
        var queue = PlaybackQueue()
        queue.start("a", in: ["a", "b", "c"])
        queue.playNext("c")
        XCTAssertEqual(queue.next(), "c")
        queue.toggleShuffle()
        queue.playNext("new")
        XCTAssertEqual(queue.next(), "new")
        queue.retain(["a", "c"])
        XCTAssertNil(queue.currentID)
        XCTAssertEqual(Set(queue.trackIDs), ["a", "c"])
    }

    func testShuffleWithoutRepeatStopsAfterOneCycle() {
        var queue = PlaybackQueue()
        queue.start("a", in: ["a", "b"])
        queue.toggleShuffle(); queue.repeatMode = .off
        XCTAssertEqual(queue.next(automatic: true), "b")
        XCTAssertNil(queue.next(automatic: true))
    }

    func testPlayNextAfterGoingBackDoesNotDuplicateShuffleEntries() {
        var queue = PlaybackQueue()
        queue.start("a", in: ["a", "b", "c", "d"])
        queue.toggleShuffle(); queue.repeatMode = .off
        _ = queue.next(); let last = queue.next()
        _ = queue.previous()
        queue.playNext("new")
        XCTAssertEqual(queue.next(), "new")
        XCTAssertEqual(queue.next(), last)
        var rest: [String] = []
        while let next = queue.next() { rest.append(next) }
        XCTAssertFalse(rest.contains("new"))
    }

    func testRestoreCurrentKeepsPlayingThroughRescan() {
        var queue = PlaybackQueue()
        queue.start("a", in: ["a", "b", "c"])
        queue.next()
        queue.retain(["a", "c"])
        XCTAssertNil(queue.currentID)
        queue.restoreCurrent("b")
        XCTAssertNil(queue.currentID, "A track outside the library must not be restored.")
        var fresh = PlaybackQueue()
        fresh.start("a", in: ["a", "b", "c"])
        fresh.next()
        fresh.restoreCurrent("b")
        XCTAssertEqual(fresh.currentID, "b")
        XCTAssertEqual(fresh.next(), "c")
    }

    func testRepeatHistoryStaysBoundedAndKeepsRecentPreviousTracks() throws {
        var queue = PlaybackQueue()
        queue.start("a", in: ["a", "b"])
        for _ in 0..<1_000 { _ = queue.next(automatic: true) }

        let data = try JSONEncoder().encode(queue)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let history = try XCTUnwrap(encoded["history"] as? [String])
        XCTAssertEqual(history.count, 200)
        XCTAssertLessThan(data.count, 3_000)
        XCTAssertEqual(queue.previous(), "b")
    }

    func testRestoringOldQueueTrimsHistoryWithoutLosingLatestEntry() throws {
        var queue = PlaybackQueue()
        queue.start("a", in: ["a", "b"])
        let saved = try JSONEncoder().encode(queue)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        legacy["history"] = Array(repeating: "a", count: 500) + ["b"]
        var restored = try JSONDecoder().decode(PlaybackQueue.self, from: JSONSerialization.data(withJSONObject: legacy))
        restored.retain(["a", "b"])

        let data = try JSONEncoder().encode(restored)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((encoded["history"] as? [String])?.count, 200)
        XCTAssertEqual(restored.previous(), "b")
    }
}

final class LyricsTests: XCTestCase {
    func testFractionsMultipleTagsOffsetAndBinaryLookup() {
        let document = LyricsDocument(text: "[ar:Artist]\n[offset:-200]\n[00:01.5][00:03.050]Hello\n[00:02.34]World\n[00:75]invalid")
        XCTAssertEqual(document.lines.map(\.text), ["Hello", "World", "Hello"])
        XCTAssertEqual(document.lines[0].time, 1.3, accuracy: 0.0001)
        XCTAssertEqual(document.lines[1].time, 2.14, accuracy: 0.0001)
        XCTAssertEqual(document.lines[2].time, 2.85, accuracy: 0.0001)
        XCTAssertNil(document.activeLine(at: 1.29))
        XCTAssertEqual(document.activeLine(at: 2.14), 1)
        XCTAssertEqual(document.activeLine(at: 900), 2)
        XCTAssertNil(document.activeLine(at: .nan))
    }

    func testPlainLyricsAndUTF16() throws {
        let text = "第一句\n第二句"
        XCTAssertFalse(LyricsDocument(text: text).isSynced)
        XCTAssertEqual(LyricsDocument(text: text).plainText, text)
        XCTAssertEqual(try LyricsClient.decodeText(text.data(using: .utf16)!), text)
        XCTAssertEqual(MusicFormatting.time(.nan), "0:00")
        XCTAssertEqual(MusicFormatting.time(3661), "1:01:01")
    }
}

final class EqualizerTests: XCTestCase {
    func testPresetsAndHeadroom() {
        XCTAssertTrue(EQPreset.builtIn.contains { $0.id == "harman-style" })
        XCTAssertEqual(Set(EQPreset.builtIn.map(\.id)).count, EQPreset.builtIn.count)
        for preset in EQPreset.builtIn {
            XCTAssertEqual(preset.gains.count, 10)
            XCTAssertTrue(preset.gains.allSatisfy { (-12...12).contains($0) })
            var settings = EQSettings(); settings.enabled = true; settings.gains = preset.gains
            XCTAssertLessThanOrEqual(settings.effectivePreamp, 0)
        }
    }
    func testCorruptValuesAreNormalized() {
        var settings = EQSettings()
        settings.gains = [.nan, .infinity, 30, -30]; settings.preamp = .nan
        settings.normalize()
        XCTAssertEqual(settings.gains, [0, 0, 12, -12, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(settings.preamp, 0)
    }
}

final class LibraryTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testAtomicStateRoundTripAndCorruptBackup() throws {
        let store = StateStore(directory: directory)
        XCTAssertTrue(try store.load().tracks.isEmpty)
        var state = LibraryState()
        let track = Track(url: directory.appendingPathComponent("test.wav"), folderID: UUID(), title: "测试歌曲")
        state.tracks = [track]; state.favorites = [track.id]
        state.queue.start(track.id, in: [track.id]); state.position = 42
        try store.save(state)
        let restored = try store.load()
        XCTAssertEqual(restored.tracks, state.tracks)
        XCTAssertEqual(restored.favorites, state.favorites)
        XCTAssertEqual(restored.queue.currentID, track.id)
        XCTAssertEqual(restored.position, 42)
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: store.stateURL)
        XCTAssertThrowsError(try store.load())
        let backup = try store.preserveUnreadableState()
        XCTAssertEqual(try Data(contentsOf: backup), corrupt)
        XCTAssertEqual(try Data(contentsOf: store.stateURL), corrupt)
    }

    func testScannerFindsNestedAudioAndSkipsSymlinks() async throws {
        let nested = directory.appendingPathComponent("Album")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("Artist - Song.wav")
        try makeTone(at: file)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("alias.wav"), withDestinationURL: file)
        let folder = LibraryFolder(url: directory)
        let scanner = LibraryScanner(artworkDirectory: directory.appendingPathComponent("Artwork"))
        let result = try await scanner.scan(folder, existing: []) { _ in }
        XCTAssertEqual(result.tracks.count, 1)
        XCTAssertTrue(result.skipped.isEmpty)
        XCTAssertEqual(result.tracks[0].title, "Song")
        XCTAssertEqual(result.tracks[0].artist, "Artist")
        XCTAssertEqual(result.tracks[0].duration, 1, accuracy: 0.01)
        let again = try await scanner.scan(folder, existing: result.tracks) { _ in }
        XCTAssertEqual(again.tracks, result.tracks)
    }

    func testScannerRecognizesFlacAndModernContainers() {
        for name in ["song.flac", "song.FLAC", "song.alac", "song.wav", "song.aiff", "song.caf",
                     "song.ogg", "song.oga", "song.opus", "song.m4a", "song.m4b"] {
            XCTAssertTrue(LibraryScanner.isSupported(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
        for name in ["movie.mp4", "song.ape", "song.wma", "song.dsf", "notes.txt"] {
            XCTAssertFalse(LibraryScanner.isSupported(URL(fileURLWithPath: "/tmp/\(name)")), name)
        }
    }

    func testSingleFileTrackReadsMetadata() async throws {
        let file = directory.appendingPathComponent("Artist - Song.wav")
        try makeTone(at: file, seconds: 0.5)
        let scanner = LibraryScanner(artworkDirectory: directory.appendingPathComponent("Artwork"))
        let folderID = UUID()
        let track = try await scanner.track(at: file, folderID: folderID)
        XCTAssertEqual(track.folderID, folderID)
        XCTAssertEqual(track.title, "Song")
        XCTAssertEqual(track.artist, "Artist")
        XCTAssertEqual(track.duration, 0.5, accuracy: 0.01)
    }

    func testFLACMetadataReadsCommentsAndPicture() throws {
        var data = Data("fLaC".utf8)
        data.append(contentsOf: [0x00, 0x00, 0x00, 34])
        data.append(Data(repeating: 0, count: 34))

        let comments = ["TITLE=夜曲", "ARTIST=周杰伦", "ALBUM=十一月的萧邦", "TRACKNUMBER=3/10"]
        var commentBlock = Data()
        let vendor = Data("VSound".utf8)
        appendLittleEndian(UInt32(vendor.count), to: &commentBlock)
        commentBlock.append(vendor)
        appendLittleEndian(UInt32(comments.count), to: &commentBlock)
        for comment in comments {
            let bytes = Data(comment.utf8)
            appendLittleEndian(UInt32(bytes.count), to: &commentBlock)
            commentBlock.append(bytes)
        }
        data.append(blockHeader(type: 4, count: commentBlock.count, last: false))
        data.append(commentBlock)

        let picture = Data([0x01, 0x02, 0x03, 0x04])
        var pictureBlock = Data()
        appendBigEndian(3, to: &pictureBlock)
        let mime = Data("image/jpeg".utf8)
        appendBigEndian(UInt32(mime.count), to: &pictureBlock)
        pictureBlock.append(mime)
        appendBigEndian(0, to: &pictureBlock)
        for value in [1, 1, 24, 0] { appendBigEndian(UInt32(value), to: &pictureBlock) }
        appendBigEndian(UInt32(picture.count), to: &pictureBlock)
        pictureBlock.append(picture)
        data.append(blockHeader(type: 6, count: pictureBlock.count, last: true))
        data.append(pictureBlock)

        let file = directory.appendingPathComponent("tagged.flac")
        try data.write(to: file)
        let metadata = try XCTUnwrap(FLACMetadataReader.read(from: file))
        XCTAssertEqual(metadata.title, "夜曲")
        XCTAssertEqual(metadata.artist, "周杰伦")
        XCTAssertEqual(metadata.album, "十一月的萧邦")
        XCTAssertEqual(metadata.trackNumber, 3)
        XCTAssertEqual(metadata.picture, picture)
    }

    private func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [UInt8(value & 0xff), UInt8((value >> 8) & 0xff),
                                 UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)])
    }

    private func appendBigEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
                                 UInt8((value >> 8) & 0xff), UInt8(value & 0xff)])
    }

    private func blockHeader(type: UInt8, count: Int, last: Bool) -> Data {
        Data([(last ? 0x80 : 0) | type, UInt8((count >> 16) & 0xff),
              UInt8((count >> 8) & 0xff), UInt8(count & 0xff)])
    }

    func testSearchMatchesAllTermsAcrossFields() {
        let track = Track(url: directory.appendingPathComponent("song.flac"), folderID: UUID(), title: "夜曲", artist: "周杰伦", album: "十一月的萧邦")
        XCTAssertTrue(track.matches("周杰伦 夜曲"))
        XCTAssertFalse(track.matches("周杰伦 晴天"))
    }
}

func makeTone(at url: URL, seconds: Double = 1) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
    let count = AVAudioFrameCount(44_100 * seconds)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
    buffer.frameLength = count
    for channel in 0..<2 {
        for frame in 0..<Int(count) { buffer.floatChannelData![channel][frame] = 0.1 * sin(2 * .pi * 440 * Float(frame) / 44_100) }
    }
    var fileSettings = format.settings
    fileSettings[AVLinearPCMIsNonInterleaved] = false
    let file = try AVAudioFile(forWriting: url, settings: fileSettings)
    try file.write(from: buffer)
}
