import Foundation
import Testing
@testable import Kaset

/// Tests for local playlist track ordering.
@Suite("Playlist sort order")
struct PlaylistSortOrderTests {
    // MARK: - Response Order

    @Test("Playlist order keeps the received order")
    func playlistOrderKeepsReceivedOrder() {
        let tracks = [
            self.makeSong(title: "Beta"),
            self.makeSong(title: "Alpha"),
            self.makeSong(title: "Gamma"),
        ]

        let sorted = PlaylistSortOrder.playlistOrder.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Beta", "Alpha", "Gamma"])
    }

    @Test("Newest first reverses a manual playlist")
    func newestFirstReversesManualPlaylist() {
        let tracks = [
            self.makeSong(title: "Oldest"),
            self.makeSong(title: "Middle"),
            self.makeSong(title: "Newest"),
        ]

        let sorted = PlaylistSortOrder.newestFirst.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Newest", "Middle", "Oldest"])
    }

    @Test("Oldest first keeps a manual playlist")
    func oldestFirstKeepsManualPlaylist() {
        let tracks = [
            self.makeSong(title: "Oldest"),
            self.makeSong(title: "Newest"),
        ]

        let sorted = PlaylistSortOrder.oldestFirst.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Oldest", "Newest"])
    }

    @Test("Newest first keeps a response already ordered newest first")
    func newestFirstKeepsNewestBasis() {
        let tracks = [
            self.makeSong(title: "Newest"),
            self.makeSong(title: "Oldest"),
        ]

        let sorted = PlaylistSortOrder.newestFirst.sorted(tracks, basis: .newestFirst)

        #expect(sorted.map(\.title) == ["Newest", "Oldest"])
    }

    @Test("Oldest first reverses a response ordered newest first")
    func oldestFirstReversesNewestBasis() {
        let tracks = [
            self.makeSong(title: "Newest"),
            self.makeSong(title: "Oldest"),
        ]

        let sorted = PlaylistSortOrder.oldestFirst.sorted(tracks, basis: .newestFirst)

        #expect(sorted.map(\.title) == ["Oldest", "Newest"])
    }

    // MARK: - Title

    @Test("Title ascending is case insensitive and numerically aware")
    func titleAscendingIsNatural() {
        let tracks = [
            self.makeSong(title: "beta"),
            self.makeSong(title: "Track 10"),
            self.makeSong(title: "Alpha"),
            self.makeSong(title: "Track 9"),
        ]

        let sorted = PlaylistSortOrder.titleAscending.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Alpha", "beta", "Track 9", "Track 10"])
    }

    @Test("Title ascending is stable for equal titles")
    func titleAscendingIsStable() {
        let first = self.makeSong(title: "Same", videoId: "first")
        let second = self.makeSong(title: "same", videoId: "second")

        let sorted = PlaylistSortOrder.titleAscending.sorted([first, second], basis: .manual)

        #expect(sorted.map(\.videoId) == ["first", "second"])
    }

    @Test("Title descending reverses the title order")
    func titleDescendingSortsDescending() {
        let tracks = [
            self.makeSong(title: "Alpha"),
            self.makeSong(title: "Gamma"),
            self.makeSong(title: "Beta"),
        ]

        let sorted = PlaylistSortOrder.titleDescending.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Gamma", "Beta", "Alpha"])
    }

    @Test("Blank titles sort last")
    func blankTitlesSortLast() {
        let tracks = [
            self.makeSong(title: "   "),
            self.makeSong(title: "Beta"),
            self.makeSong(title: "Alpha"),
        ]

        let sorted = PlaylistSortOrder.titleAscending.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Alpha", "Beta", "   "])
    }

    // MARK: - Artist and Album

    @Test("Artist ascending joins multiple artists")
    func artistAscendingUsesArtistNames() {
        let tracks = [
            self.makeSong(title: "One", artists: ["Zed", "Amy"]),
            self.makeSong(title: "Two", artists: ["Bob"]),
            self.makeSong(title: "Three", artists: []),
        ]

        let sorted = PlaylistSortOrder.artist.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Two", "One", "Three"])
    }

    @Test("Album ascending puts tracks without an album last")
    func albumAscendingHandlesMissingAlbums() {
        let tracks = [
            self.makeSong(title: "Single"),
            self.makeSong(title: "Zebra", album: "Zebra Album"),
            self.makeSong(title: "Aardvark", album: "Aardvark Album"),
        ]

        let sorted = PlaylistSortOrder.album.sorted(tracks, basis: .manual)

        #expect(sorted.map(\.title) == ["Aardvark", "Zebra", "Single"])
    }

    // MARK: - Sort Basis

    @Test("Sort menu titles map to their ordering", arguments: [
        ("Manual ordering", PlaylistSortBasis.manual),
        ("Default ordering", .newestFirst),
        ("Newest first", .newestFirst),
        ("Oldest first", .oldestFirst),
        ("Title", .title),
        ("Artist", .artist),
        ("Album", .album),
        ("Top voted", .topVoted),
    ])
    func sortBasisFromMenuTitle(menuTitle: String, expected: PlaylistSortBasis) {
        #expect(PlaylistSortBasis(menuTitle: menuTitle) == expected)
    }

    @Test("Unknown sort menu titles are ignored")
    func unknownSortBasisTitleIsIgnored() {
        #expect(PlaylistSortBasis(menuTitle: "Something else") == nil)
    }

    // MARK: - Availability

    @Test("Added-date orders are available when the add order is known")
    func dateOrdersAvailableForDateBases() {
        for basis in [PlaylistSortBasis.manual, .newestFirst, .oldestFirst] {
            let available = PlaylistSortOrder.available(for: basis)
            #expect(available.contains(.newestFirst))
            #expect(available.contains(.oldestFirst))
        }
    }

    @Test("Added-date orders are hidden when the response is not ordered by add date")
    func dateOrdersHiddenForNonDateBases() {
        for basis in [PlaylistSortBasis.title, .artist, .album, .topVoted] {
            let available = PlaylistSortOrder.available(for: basis)
            #expect(!available.contains(.newestFirst))
            #expect(!available.contains(.oldestFirst))
            #expect(available.contains(.titleAscending))
            #expect(available.contains(.titleDescending))
        }
    }

    @Test("Selected order drops back to playlist order when unavailable")
    func availabilityCheckMatchesMenu() {
        #expect(PlaylistSortOrder.newestFirst.isAvailable(for: .manual))
        #expect(!PlaylistSortOrder.newestFirst.isAvailable(for: .title))
        #expect(PlaylistSortOrder.playlistOrder.isAvailable(for: .title))
    }

    // MARK: - Helpers

    private func makeSong(
        title: String,
        videoId: String = UUID().uuidString,
        artists: [String] = ["Artist"],
        album: String? = nil
    ) -> Song {
        Song(
            id: videoId,
            title: title,
            artists: artists.map { Artist.inline(name: $0) },
            album: album.map { Album(id: "album-\($0)", title: $0, artists: nil, thumbnailURL: nil, year: nil, trackCount: nil) },
            videoId: videoId
        )
    }
}
