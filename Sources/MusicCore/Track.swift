import Foundation

public struct Track: Identifiable, Codable, Hashable, Sendable {
    public var id: String { url.standardizedFileURL.absoluteString }
    public var url: URL
    public var folderID: UUID
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double
    public var trackNumber: Int
    public var artworkPath: String?
    public var modifiedAt: Date?
    public var fileSize: Int64

    public init(url: URL, folderID: UUID, title: String, artist: String = "未知歌手",
                album: String = "未知专辑", duration: Double = 0, trackNumber: Int = 0,
                artworkPath: String? = nil, modifiedAt: Date? = nil, fileSize: Int64 = 0) {
        self.url = url; self.folderID = folderID; self.title = title
        self.artist = artist; self.album = album; self.duration = duration
        self.trackNumber = trackNumber; self.artworkPath = artworkPath
        self.modifiedAt = modifiedAt; self.fileSize = fileSize
    }

    public var albumID: String { artist + "\u{1f}" + album }
    public var fileType: String { url.pathExtension.uppercased() }
    public func matches(_ search: String) -> Bool {
        search.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            [title, artist, album, url.lastPathComponent].contains {
                $0.localizedStandardContains(String(term))
            }
        }
    }
}

public struct LibraryFolder: Identifiable, Codable, Sendable {
    public var id: UUID
    public var url: URL
    public var bookmark: Data?
    public var displayName: String?
    public var sourceProvider: String?
    public var name: String { displayName ?? url.lastPathComponent }
    public init(id: UUID = UUID(), url: URL, bookmark: Data? = nil, displayName: String? = nil, sourceProvider: String? = nil) {
        self.id = id; self.url = url; self.bookmark = bookmark
        self.displayName = displayName; self.sourceProvider = sourceProvider
    }
}

public enum MusicFormatting {
    private static let numericEntity = try! NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);")

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        for (encoded, decoded) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&nbsp;", " ")] {
            result = result.replacingOccurrences(of: encoded, with: decoded)
        }
        for match in numericEntity.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let range = Range(match.range(at: 1), in: result), let full = Range(match.range, in: result) else { continue }
            let digits = String(result[range])
            let value = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            if let value, let scalar = UnicodeScalar(value) { result.replaceSubrange(full, with: String(scalar)) }
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }

    public static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let value = Int(min(seconds, Double(Int.max / 2)))
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}
