import Foundation

// MARK: - PlaylistSortBasis

/// The ordering YouTube Music applied to a playlist's rows in the browse response.
///
/// The playlist page exposes a server-side sort menu, and the response arrives already
/// ordered by the account's saved preference. Kaset sorts locally instead of sending the
/// menu's account-mutating order actions, so this records what the received order means.
enum PlaylistSortBasis: String, Sendable {
    /// The playlist's own order. Newly added tracks are appended at the end.
    case manual
    /// Most recently added track first.
    case newestFirst
    /// Oldest added track first.
    case oldestFirst
    /// Ordered by track title.
    case title
    /// Ordered by artist name.
    case artist
    /// Ordered by album title.
    case album
    /// Ordered by the playlist's voting, with no derivable add order.
    case topVoted

    /// Maps a `sortFilterSubMenuRenderer` item title to its ordering.
    init?(menuTitle: String) {
        switch menuTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "manual ordering":
            self = .manual
        case "default ordering":
            // YouTube Music's default ordering for Liked Music is most recently liked first.
            self = .newestFirst
        case "newest first":
            self = .newestFirst
        case "oldest first":
            self = .oldestFirst
        case "title":
            self = .title
        case "artist":
            self = .artist
        case "album":
            self = .album
        case "top voted":
            self = .topVoted
        default:
            return nil
        }
    }
}

// MARK: - PlaylistSortOrder

/// Local ordering choices for a playlist's track list.
///
/// Sorting happens in memory so it works signed out, never writes the sort preference
/// back to the account, and applies to the whole loaded playlist.
enum PlaylistSortOrder: String, CaseIterable, Identifiable, Sendable {
    /// The order YouTube Music returned.
    case playlistOrder
    /// Most recently added track first.
    case newestFirst
    /// Oldest added track first.
    case oldestFirst
    /// Track title, ascending.
    case titleAscending
    /// Track title, descending.
    case titleDescending
    /// Artist name, ascending.
    case artist
    /// Album title, ascending.
    case album

    var id: String {
        self.rawValue
    }

    /// Localized menu label.
    var title: String {
        switch self {
        case .playlistOrder: String(localized: "Playlist Order")
        case .newestFirst: String(localized: "Newest First")
        case .oldestFirst: String(localized: "Oldest First")
        case .titleAscending: String(localized: "Title A–Z")
        case .titleDescending: String(localized: "Title Z–A")
        case .artist: String(localized: "Artist")
        case .album: String(localized: "Album")
        }
    }

    /// Orders that can be derived from a response already ordered by `basis`.
    ///
    /// Added-date orders are hidden when the response is ordered by title, artist,
    /// album, or votes, because the add order cannot be reconstructed from it.
    static func available(for basis: PlaylistSortBasis) -> [PlaylistSortOrder] {
        switch basis {
        case .manual, .newestFirst, .oldestFirst:
            allCases
        case .title, .artist, .album, .topVoted:
            [.playlistOrder, .titleAscending, .titleDescending, .artist, .album]
        }
    }

    /// Whether this order can be derived from a response already ordered by `basis`.
    func isAvailable(for basis: PlaylistSortBasis) -> Bool {
        Self.available(for: basis).contains(self)
    }

    /// Returns `tracks` in this order.
    ///
    /// - Parameter basis: The ordering of `tracks` as returned by YouTube Music.
    func sorted(_ tracks: [Song], basis: PlaylistSortBasis) -> [Song] {
        switch self {
        case .playlistOrder:
            tracks
        case .newestFirst:
            Self.responseStartsOldest(basis) ? Array(tracks.reversed()) : tracks
        case .oldestFirst:
            Self.responseStartsOldest(basis) ? tracks : Array(tracks.reversed())
        case .titleAscending:
            Self.stableSorted(tracks) { Self.textOrder($0.title, $1.title) == .orderedAscending }
        case .titleDescending:
            Self.stableSorted(tracks) { Self.textOrder($0.title, $1.title) == .orderedDescending }
        case .artist:
            Self.stableSorted(tracks) { Self.textOrder(Self.artistText($0), Self.artistText($1)) == .orderedAscending }
        case .album:
            Self.stableSorted(tracks) { Self.textOrder(Self.albumText($0), Self.albumText($1)) == .orderedAscending }
        }
    }

    // MARK: - Ordering Helpers

    /// Whether a response ordered by `basis` starts with the oldest track.
    private static func responseStartsOldest(_ basis: PlaylistSortBasis) -> Bool {
        switch basis {
        case .manual, .oldestFirst:
            true
        case .newestFirst:
            false
        // Added-date orders are not offered for these bases, so either direction is a
        // best-effort fallback.
        case .title, .artist, .album, .topVoted:
            true
        }
    }

    private static func artistText(_ song: Song) -> String {
        song.artists.map(\.name).joined(separator: ", ")
    }

    private static func albumText(_ song: Song) -> String {
        song.album?.title ?? ""
    }

    /// Locale-aware, case- and diacritic-insensitive comparison that puts blank values last.
    private static func textOrder(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty, right.isEmpty {
            return .orderedSame
        }
        if left.isEmpty {
            return .orderedDescending
        }
        if right.isEmpty {
            return .orderedAscending
        }
        return left.compare(
            right,
            options: [.caseInsensitive, .diacriticInsensitive, .numeric],
            locale: .current
        )
    }

    /// `sorted(by:)` is not guaranteed stable; equal keys keep their received order.
    private static func stableSorted(
        _ tracks: [Song],
        by areInIncreasingOrder: (Song, Song) -> Bool
    ) -> [Song] {
        tracks.enumerated()
            .sorted { lhs, rhs in
                if areInIncreasingOrder(lhs.element, rhs.element) {
                    return true
                }
                if areInIncreasingOrder(rhs.element, lhs.element) {
                    return false
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}
