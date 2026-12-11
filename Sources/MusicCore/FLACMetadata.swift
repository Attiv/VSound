import Foundation

/// Minimal FLAC metadata reader for Vorbis comments and embedded pictures.
/// AVFoundation exposes FLAC tags through `AVAsset.metadata`, but not the
/// PICTURE block, so artwork needs a small native parser.
enum FLACMetadataReader {
    struct Metadata {
        var title: String?
        var artist: String?
        var album: String?
        var trackNumber: Int?
        var picture: Data?
    }

    private static let maxCommentBytes = 1 << 20
    private static let maxPictureBytes = 32 << 20

    static func read(from url: URL) -> Metadata? {
        guard url.pathExtension.lowercased() == "flac", let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let signature = try? handle.read(upToCount: 4), signature == Data("fLaC".utf8) else { return nil }

        var metadata = Metadata()
        var isLast = false
        var blocks = 0
        while !isLast, blocks < 128 {
            blocks += 1
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { break }
            isLast = header[0] & 0x80 != 0
            let type = header[0] & 0x7F
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            guard length >= 0 else { break }

            switch type {
            case 4 where length <= maxCommentBytes:
                guard let data = try? handle.read(upToCount: length), data.count == length else { return metadata }
                parseComments(data, into: &metadata)
            case 6 where length <= maxPictureBytes:
                guard let data = try? handle.read(upToCount: length), data.count == length else { return metadata }
                parsePicture(data, into: &metadata)
            default:
                guard length > 0 else { continue }
                let offset = handle.offsetInFile
                do { try handle.seek(toOffset: offset + UInt64(length)) }
                catch { return metadata }
            }
        }
        return metadata
    }

    private static func parseComments(_ data: Data, into metadata: inout Metadata) {
        var offset = 0
        func readUInt32() -> Int? {
            guard offset + 4 <= data.count else { return nil }
            let value = Int(data[offset]) | Int(data[offset + 1]) << 8
                | Int(data[offset + 2]) << 16 | Int(data[offset + 3]) << 24
            offset += 4
            return value
        }
        func readString(_ length: Int) -> String? {
            guard length >= 0, offset + length <= data.count else { return nil }
            let value = String(decoding: data[offset..<offset + length], as: UTF8.self)
            offset += length
            return value
        }

        guard let vendorLength = readUInt32(), readString(vendorLength) != nil,
              let count = readUInt32() else { return }
        for _ in 0..<min(count, 256) {
            guard let length = readUInt32(), let entry = readString(length) else { return }
            guard let separator = entry.firstIndex(of: "=") else { continue }
            let key = entry[..<separator].uppercased()
            let value = String(entry[entry.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch key {
            case "TITLE": metadata.title = metadata.title ?? value
            case "ARTIST": metadata.artist = metadata.artist ?? value
            case "ALBUM": metadata.album = metadata.album ?? value
            case "ALBUMARTIST", "ALBUM ARTIST": metadata.artist = metadata.artist ?? value
            case "TRACKNUMBER":
                metadata.trackNumber = metadata.trackNumber ?? Int(value.split(separator: "/").first.map(String.init) ?? "")
            default: break
            }
        }
    }

    private static func parsePicture(_ data: Data, into metadata: inout Metadata) {
        var offset = 0
        func readUInt32() -> Int? {
            guard offset + 4 <= data.count else { return nil }
            let value = Int(data[offset]) << 24 | Int(data[offset + 1]) << 16
                | Int(data[offset + 2]) << 8 | Int(data[offset + 3])
            offset += 4
            return value
        }

        guard let type = readUInt32(), let mimeLength = readUInt32(),
              mimeLength <= data.count - offset else { return }
        offset += mimeLength
        guard let descriptionLength = readUInt32(),
              descriptionLength <= data.count - offset else { return }
        offset += descriptionLength
        guard readUInt32() != nil, readUInt32() != nil, readUInt32() != nil, readUInt32() != nil,
              let pictureLength = readUInt32(),
              pictureLength > 0, pictureLength <= data.count - offset else { return }
        let picture = data.subdata(in: offset..<offset + pictureLength)
        // Prefer the front cover (type 3), but accept the first valid picture.
        if metadata.picture == nil || type == 3 { metadata.picture = picture }
    }
}
