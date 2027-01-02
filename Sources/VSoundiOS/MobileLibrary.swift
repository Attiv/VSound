import Foundation
import CryptoKit

/// The sandbox container path is not part of an identifier or persisted location.
struct MobileSong: Codable, Identifiable, Hashable, Sendable, TrackSortItem {
    var isOnline: Bool { id.contains(":") }
    let id: String
    let name: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let artwork: String?
    let fileSize: Int64
    let trackNumber: Int

    private enum CodingKeys: String, CodingKey {
        case id, name, title, artist, album, duration, artwork, fileSize, trackNumber
    }

    init(id: String, name: String, title: String, artist: String, album: String, duration: Double,
         artwork: String?, fileSize: Int64, trackNumber: Int = 0) {
        self.id = id
        self.name = name
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artwork = artwork
        self.fileSize = fileSize
        self.trackNumber = trackNumber
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decode(String.self, forKey: .artist)
        album = try container.decode(String.self, forKey: .album)
        duration = try container.decode(Double.self, forKey: .duration)
        artwork = try container.decodeIfPresent(String.self, forKey: .artwork)
        fileSize = try container.decode(Int64.self, forKey: .fileSize)
        trackNumber = max(0, try container.decodeIfPresent(Int.self, forKey: .trackNumber) ?? 0)
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { part in
            [title, artist, album, name].contains { $0.localizedStandardContains(String(part)) }
        }
    }
}

struct MobileSnapshot: Codable, Sendable {
    var songs: [MobileSong] = []
    var favorites: Set<String> = []
    var queue = PlaybackQueue()
    var position: Double = 0
    var librarySort: TrackSort?
}

struct MobileImportResult: Sendable {
    var songs: [MobileSong] = []
    var duplicates = 0
    var failures = 0
}

enum MobileLibraryError: LocalizedError {
    case unavailableFile
    case unreadableDirectory

    var errorDescription: String? {
        switch self {
        case .unavailableFile: "无法读取所选音频文件。"
        case .unreadableDirectory: "文件夹没有提供可读取的内容。"
        }
    }
}

struct MobilePaths: Sendable {
    let root: URL
    static var app: MobilePaths {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return MobilePaths(root: support.appendingPathComponent("VSoundMobile", isDirectory: true))
    }
    var songs: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    var artwork: URL { root.appendingPathComponent("Artwork", isDirectory: true) }
    var incoming: URL { root.appendingPathComponent("Incoming", isDirectory: true) }
    var index: URL { root.appendingPathComponent("library.json") }

    func audio(_ song: MobileSong) -> URL? {
        guard song.id.utf8.count == 64,
              song.id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              isLeaf(song.name) else { return nil }
        return songs.appendingPathComponent(song.id, isDirectory: true).appendingPathComponent(song.name)
    }

    func cover(_ song: MobileSong) -> URL? {
        guard let name = song.artwork, isLeaf(name) else { return nil }
        return artwork.appendingPathComponent(name)
    }

    private func isLeaf(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
    }
}

actor MobileLibrary {
    nonisolated let paths: MobilePaths
    private let scanner: LibraryScanner
    private let fm = FileManager.default

    init(paths: MobilePaths = .app) {
        self.paths = paths
        scanner = LibraryScanner(artworkDirectory: paths.artwork)
    }

    func read() throws -> MobileSnapshot {
        guard fm.fileExists(atPath: paths.index.path) else { return MobileSnapshot() }
        var record = try JSONDecoder().decode(MobileSnapshot.self, from: Data(contentsOf: paths.index))
        var seen: Set<String> = []
        record.songs = record.songs.filter { song in
            guard let url = paths.audio(song), fm.isReadableFile(atPath: url.path) else { return false }
            return seen.insert(song.id).inserted
        }
        let valid = Set(record.songs.map(\.id))
        record.queue.retain(valid)
        record.favorites.formIntersection(valid)
        record.position = record.position.isFinite ? max(0, record.position) : 0
        return record
    }

    func save(_ record: MobileSnapshot) throws {
        try ensureRoot()
        try JSONEncoder().encode(record).write(to: paths.index, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func importFiles(_ selections: [URL], existing: Set<String>) async -> MobileImportResult {
        var result = MobileImportResult()
        var seen = existing
        do { try ensureRoot() } catch { result.failures = selections.count; return result }
        for picked in selections {
            if Task.isCancelled { break }
            guard picked.isFileURL else { result.failures += 1; continue }
            let granted = picked.startAccessingSecurityScopedResource()
            defer { if granted { picked.stopAccessingSecurityScopedResource() } }
            do {
                let values = try picked.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw MobileLibraryError.unavailableFile }
                var files: [URL] = []
                if values.isDirectory == true {
                    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
                    guard let listing = fm.enumerator(at: picked, includingPropertiesForKeys: Array(keys),
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    else { throw MobileLibraryError.unreadableDirectory }
                    while let file = listing.nextObject() as? URL {
                        if Task.isCancelled { break }
                        if LibraryScanner.isSupported(file), let f = try? file.resourceValues(forKeys: keys),
                           f.isRegularFile == true, f.isSymbolicLink != true { files.append(file) }
                    }
                } else {
                    files = [picked]
                }
                if files.isEmpty { result.failures += 1 }
                for source in files {
                    if Task.isCancelled { break }
                    do {
                        if let imported = try await importOne(source, existing: seen) {
                            result.songs.append(imported)
                            seen.insert(imported.id)
                        } else { result.duplicates += 1 }
                    } catch is CancellationError { break }
                    catch { result.failures += 1 }
                }
            } catch { result.failures += 1 }
        }
        return result
    }

    private func ensureRoot() throws {
        try fm.createDirectory(at: paths.root, withIntermediateDirectories: true)
        var url = paths.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func importOne(_ source: URL, existing: Set<String>) async throws -> MobileSong? {
        guard LibraryScanner.isSupported(source) else {
            throw MusicFileError.unsupportedFormat(source.pathExtension)
        }
        let work = paths.incoming.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let copy = work.appendingPathComponent(source.lastPathComponent)
        // Files / File Provider authority is used only to make this user-selected local copy.
        var error: NSError?
        var copyResult: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &error) { owned in
            copyResult = Result { try fm.copyItem(at: owned, to: copy) }
        }
        if let error { throw error }
        guard let copyResult else { throw MobileLibraryError.unavailableFile }
        try copyResult.get()

        let file = try FileHandle(forReadingFrom: copy)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        let id = hash.finalize().map { String(format: "%02x", $0) }.joined()
        if existing.contains(id) { return nil }
        let track = try await scanner.track(at: copy, folderID: UUID())
        let finalFolder = paths.songs.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: finalFolder, withIntermediateDirectories: true)
        let final = finalFolder.appendingPathComponent(source.lastPathComponent)
        if !fm.fileExists(atPath: final.path) {
            try fm.moveItem(at: copy, to: final)
            try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                  ofItemAtPath: final.path)
        }
        return MobileSong(id: id, name: source.lastPathComponent, title: track.title, artist: track.artist,
                          album: track.album, duration: track.duration,
                          artwork: track.artworkPath.map { URL(fileURLWithPath: $0).lastPathComponent },
                          fileSize: track.fileSize, trackNumber: track.trackNumber)
    }
}
