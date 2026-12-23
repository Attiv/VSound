import Foundation

/// Sortable fields in the desktop song list. `trackNumber` is only offered
/// inside an album, where the original track order is meaningful.
public enum TrackSortField: String, Codable, CaseIterable, Identifiable, Sendable {
    case title, artist, album, duration, trackNumber

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .title: "歌曲名"
        case .artist: "歌手"
        case .album: "专辑"
        case .duration: "时长"
        case .trackNumber: "音轨号"
        }
    }

    public static let libraryFields: [TrackSortField] = [.title, .artist, .album, .duration]
    public static let albumFields: [TrackSortField] = [.trackNumber, .title, .artist, .duration]
}

public protocol TrackSortItem {
    var id: String { get }
    var title: String { get }
    var artist: String { get }
    var album: String { get }
    var duration: Double { get }
    var trackNumber: Int { get }
}

extension Track: TrackSortItem {}

public struct TrackSort: Codable, Equatable, Sendable {
    public var field: TrackSortField
    public var ascending: Bool

    public init(field: TrackSortField, ascending: Bool = true) {
        self.field = field
        self.ascending = ascending
    }

    public static let libraryDefault = TrackSort(field: .title)
    public static let albumDefault = TrackSort(field: .trackNumber)

    /// Chinese titles sort by pinyin (not Unicode code point) and numbers sort
    /// naturally ("歌曲2" before "歌曲10"), matching how listeners expect a
    /// Chinese-language library to be ordered even on an English system.
    private static let collationLocale = Locale(identifier: "zh_Hans_CN")
    private static let collationOptions: String.CompareOptions = [.caseInsensitive, .numeric, .widthInsensitive]

    public static func compareText(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.compare(rhs, options: collationOptions, range: nil, locale: collationLocale)
    }

    public func sorted<T: TrackSortItem>(_ tracks: [T]) -> [T] {
        tracks.sorted { lhs, rhs in
            // Unknown track numbers (0) stay at the end in either direction.
            if field == .trackNumber, (lhs.trackNumber == 0) != (rhs.trackNumber == 0) {
                return rhs.trackNumber == 0
            }
            let result = Self.compare(lhs, rhs, by: field)
            if result == .orderedSame { return lhs.id < rhs.id }
            return result == (ascending ? .orderedAscending : .orderedDescending)
        }
    }

    private static func compare(_ lhs: TrackSortItem, _ rhs: TrackSortItem, by field: TrackSortField) -> ComparisonResult {
        switch field {
        case .title:
            return firstNonSame([
                compareText(lhs.title, rhs.title),
                compareText(lhs.artist, rhs.artist),
                compareText(lhs.album, rhs.album),
                compareTrackPosition(lhs, rhs)
            ])
        case .artist:
            return firstNonSame([
                compareText(lhs.artist, rhs.artist),
                compareText(lhs.album, rhs.album),
                compareTrackPosition(lhs, rhs),
                compareText(lhs.title, rhs.title)
            ])
        case .album:
            return firstNonSame([
                compareText(lhs.album, rhs.album),
                compareText(lhs.artist, rhs.artist),
                compareTrackPosition(lhs, rhs),
                compareText(lhs.title, rhs.title)
            ])
        case .duration:
            return firstNonSame([
                compareNumber(seconds(lhs), seconds(rhs)),
                compareText(lhs.title, rhs.title),
                compareText(lhs.artist, rhs.artist)
            ])
        case .trackNumber:
            return firstNonSame([
                compareTrackPosition(lhs, rhs),
                compareText(lhs.title, rhs.title),
                compareText(lhs.artist, rhs.artist)
            ])
        }
    }

    /// Missing track numbers (0) are treated as unknown and ordered after
    /// numbered tracks within an album.
    private static func compareTrackPosition(_ lhs: TrackSortItem, _ rhs: TrackSortItem) -> ComparisonResult {
        switch (lhs.trackNumber, rhs.trackNumber) {
        case (0, 0): return .orderedSame
        case (0, _): return .orderedDescending
        case (_, 0): return .orderedAscending
        default: return compareNumber(lhs.trackNumber, rhs.trackNumber)
        }
    }

    private static func seconds(_ track: TrackSortItem) -> Double {
        track.duration.isFinite && track.duration > 0 ? track.duration : 0
    }

    private static func compareNumber<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs == rhs ? .orderedSame : (lhs < rhs ? .orderedAscending : .orderedDescending)
    }

    private static func firstNonSame(_ results: [ComparisonResult]) -> ComparisonResult {
        results.first { $0 != .orderedSame } ?? .orderedSame
    }
}