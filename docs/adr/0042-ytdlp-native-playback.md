# ADR-0042: yt-dlp Native Playback Backend

## Status

Accepted

## Context

Kaset historically played YouTube Music through a hidden `WKWebView` because
Premium tracks use Widevine DRM (see ADR-0001). That design requires a signed-in
Google/Premium account and keeps a full web player alive for audio.

The goal is the same UI and queue behavior without requiring a Premium account,
using `yt-dlp` to resolve public audio streams.

## Decision

Keep `PlayerService` as the owner of queue, intent, metadata, scrobbling and UI
state. Put the audio transport behind a small `MusicPlaybackTransport` protocol
with two implementations:

- `SingletonPlayerWebView` (existing DRM WebView, retained as fallback)
- `NativeMusicPlaybackEngine` (`AVPlayer` with URLs resolved by `YTDLPClient`)

On launch, `PlayerService` selects the native engine when `yt-dlp` is available
and the app is not running tests. The engine resolves
`music.youtube.com/watch?v=…` with an audio-only format, streams it through
`AVPlayer`, and feeds the same `updatePlaybackState` / `handleTrackEnded` /
queue-navigation hooks the WebView bridge used. No cookies are read or sent.

`yt-dlp` is also used as a fallback for search and song metadata when the
InnerTube endpoint cannot be reached.

## Consequences

### Positive
- Playback works without Premium or a signed-in account.
- No ads, no Widevine/WebView player required for audio.
- Existing UI, queue, lyrics, now-playing, and scrobbling code is unchanged.
- WebView remains available as the fallback when `yt-dlp` is missing.

### Negative
- `yt-dlp` must be installed (`brew install yt-dlp`); the sandbox gets a
  read-only exception for the Homebrew prefix so the resolver can run.
- Stream URLs are IP-bound and short-lived, so they are re-resolved when they fail.
- Native video mode is not exposed; Kaset's native backend is audio-only.
