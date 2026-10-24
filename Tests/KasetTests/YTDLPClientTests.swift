import Testing
@testable import Kaset

// MARK: - YTDLPClientTests

@Suite("YTDLPClient")
struct YTDLPClientTests {
    @Test("Parses a flat-playlist search line into a song")
    func parsesFlatPlaylistLine() throws {
        let song = try #require(YTDLPClient.song(
            fromFlatPlaylistLine: "a5uQMwRMHcs\tDaft Punk - Instant Crush\t340\tDaft Punk"
        ))

        #expect(song.videoId == "a5uQMwRMHcs")
        #expect(song.title == "Daft Punk - Instant Crush")
        #expect(song.duration == 340)
        #expect(song.artists.first?.name == "Daft Punk")
        #expect(song.thumbnailURL?.absoluteString.contains("a5uQMwRMHcs") == true)
    }

    @Test("Rejects malformed or invalid search lines")
    func rejectsMalformedLines() {
        #expect(YTDLPClient.song(fromFlatPlaylistLine: "") == nil)
        #expect(YTDLPClient.song(fromFlatPlaylistLine: "short\tTitle\t120\tChannel") == nil)
        #expect(YTDLPClient.song(fromFlatPlaylistLine: "a5uQMwRMHcs\t\t120\tChannel") == nil)
    }

    @Test("Uses a fallback artist when the channel is empty")
    func usesFallbackArtist() throws {
        let song = try #require(YTDLPClient.song(
            fromFlatPlaylistLine: "a5uQMwRMHcs\tTitle\t120\t"
        ))
        #expect(song.artists.first?.name == "Unknown Artist")
    }
}
