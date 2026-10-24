import Foundation

// MARK: - YTDLPError

/// Failures raised while driving the `yt-dlp` executable.
///
/// Messages stay deliberately generic: yt-dlp diagnostics can contain signed
/// media URLs, so they are logged only as lengths/status codes and never shown.
enum YTDLPError: LocalizedError, Equatable {
    case notInstalled
    case invalidVideoID
    case processFailed(status: Int32)
    case invalidOutput
    case noStreamURL

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            "yt-dlp is not installed. Install it with `brew install yt-dlp` and relaunch Kaset."
        case .invalidVideoID:
            "That track has an invalid video identifier."
        case .processFailed:
            "yt-dlp could not resolve this track. Try another track or retry."
        case .invalidOutput:
            "yt-dlp returned an unexpected response."
        case .noStreamURL:
            "yt-dlp did not return a playable stream for this track."
        }
    }
}

// MARK: - YTDLPTrackMetadata

/// Minimal track metadata resolved directly through yt-dlp.
struct YTDLPTrackMetadata: Sendable, Equatable {
    let videoId: String
    let title: String
    let artist: String
    let duration: TimeInterval?
    let thumbnailURL: URL?
}

// MARK: - YTDLPClient

/// Resolves playable audio streams and searches YouTube Music through `yt-dlp`.
///
/// This backend intentionally does not read Kaset's YouTube cookies: public
/// YouTube Music content is accessible without an account, which is the point
/// of replacing the DRM WebView player.
actor YTDLPClient {
    static let shared = YTDLPClient()

    /// Preferred audio-only format order. `m4a`/MP4 is the most reliable
    /// container for `AVPlayer`; other codecs are kept as a last resort.
    private static let audioFormat = "bestaudio[ext=m4a]/bestaudio[ext=mp4]/bestaudio"

    /// Resolved stream URLs are IP-bound and short-lived; keep the window small.
    private static let streamCacheLifetime: TimeInterval = 10 * 60

    private struct CachedStream {
        let url: URL
        let expiresAt: Date
    }

    let executableURL: URL?

    private var streamCache: [String: CachedStream] = [:]
    private let logger = DiagnosticsLogger.ytDlp

    init(executableURL: URL? = nil) {
        self.executableURL = executableURL ?? Self.locateExecutable()
    }

    nonisolated var isAvailable: Bool {
        self.executableURL != nil
    }

    // MARK: - Stream Resolution

    /// Returns a directly playable audio URL for the given video ID.
    func streamURL(for videoId: String) async throws -> URL {
        try Self.validate(videoId: videoId)

        if let cached = self.streamCache[videoId], cached.expiresAt > Date() {
            return cached.url
        }

        let output = try await self.run(arguments: [
            "--ignore-config",
            "--no-warnings",
            "--no-playlist",
            "--skip-download",
            "--no-cache-dir",
            "--socket-timeout", "20",
            "--retries", "2",
            "--format", Self.audioFormat,
            "--print", "%(url)s",
            Self.watchURL(for: videoId).absoluteString,
        ])

        guard let line = output.split(whereSeparator: \.isNewline).first(where: {
                  !$0.trimmingCharacters(in: .whitespaces).isEmpty
              }),
              let url = URL(string: String(line).trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            throw YTDLPError.noStreamURL
        }

        self.streamCache[videoId] = CachedStream(
            url: url,
            expiresAt: Date().addingTimeInterval(Self.streamCacheLifetime)
        )
        self.logger.debug("Resolved yt-dlp stream for \(videoId)")
        return url
    }

    /// Drops a cached URL so a failed `AVPlayerItem` retries resolution once.
    func invalidateStreamURL(for videoId: String) {
        self.streamCache[videoId] = nil
    }

    // MARK: - Search

    /// Searches YouTube Music through yt-dlp's `ytsearch` pseudo-URL.
    ///
    /// Used as a fallback when the InnerTube search endpoint cannot be reached.
    func searchSongs(query: String, limit: Int = 20) async throws -> [Song] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }
        let boundedLimit = max(1, min(limit, 50))

        let output = try await self.run(arguments: [
            "--ignore-config",
            "--no-warnings",
            "--flat-playlist",
            "--skip-download",
            "--no-cache-dir",
            "--socket-timeout", "20",
            "--print", "%(id)s\t%(title)s\t%(duration)s\t%(channel)s",
            "ytsearch\(boundedLimit):\(trimmedQuery)",
        ])

        return output.split(whereSeparator: \.isNewline).compactMap { line in
            Self.song(fromFlatPlaylistLine: String(line))
        }
    }

    // MARK: - Metadata

    /// Fetches display metadata without an authenticated API request.
    func metadata(for videoId: String) async throws -> YTDLPTrackMetadata {
        try Self.validate(videoId: videoId)

        let output = try await self.run(arguments: [
            "--ignore-config",
            "--no-warnings",
            "--no-playlist",
            "--skip-download",
            "--no-cache-dir",
            "--socket-timeout", "20",
            "--print", "%(id)s\t%(title)s\t%(duration)s\t%(artist,uploader,channel)s",
            Self.watchURL(for: videoId).absoluteString,
        ])

        guard let line = output.split(whereSeparator: \.isNewline).first(where: {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }) else {
            throw YTDLPError.invalidOutput
        }

        let fields = Self.fields(from: String(line), count: 4)
        guard fields.count == 4 else { throw YTDLPError.invalidOutput }

        return YTDLPTrackMetadata(
            videoId: fields[0],
            title: fields[1],
            artist: fields[3].isEmpty || fields[3] == "NA" ? "Unknown Artist" : fields[3],
            duration: Self.duration(from: fields[2]),
            thumbnailURL: Self.thumbnailURL(for: fields[0])
        )
    }

    // MARK: - Process Execution

    private func run(arguments: [String]) async throws -> String {
        guard let executableURL = self.executableURL else {
            throw YTDLPError.notInstalled
        }

        let result = try await Self.execute(
            executableURL: executableURL,
            arguments: arguments
        )

        guard result.status == 0 else {
            self.logger.error("yt-dlp exited with status \(result.status) (stderr \(result.stderr.count) bytes)")
            throw YTDLPError.processFailed(status: result.status)
        }

        return result.stdout
    }

    private static func execute(
        executableURL: URL,
        arguments: [String]
    ) async throws -> ProcessResult {
        let handle = ProcessHandle()
        handle.process.executableURL = executableURL
        handle.process.arguments = arguments
        handle.process.standardInput = FileHandle.nullDevice

        let stdout = Pipe()
        let stderr = Pipe()
        handle.process.standardOutput = stdout
        handle.process.standardError = stderr

        let stdoutAccumulator = OutputAccumulator()
        let stderrAccumulator = OutputAccumulator()
        stdout.fileHandleForReading.readabilityHandler = { fileHandle in
            let data = fileHandle.availableData
            guard !data.isEmpty else {
                fileHandle.readabilityHandler = nil
                return
            }
            stdoutAccumulator.append(data)
        }
        stderr.fileHandleForReading.readabilityHandler = { fileHandle in
            let data = fileHandle.availableData
            guard !data.isEmpty else {
                fileHandle.readabilityHandler = nil
                return
            }
            stderrAccumulator.append(data)
        }

        let completion = ProcessCompletion()
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.install(continuation)
                if Task.isCancelled {
                    completion.resume(throwing: CancellationError())
                    return
                }
                handle.process.terminationHandler = { process in
                    completion.resume(returning: process.terminationStatus)
                }
                do {
                    try handle.process.run()
                } catch {
                    completion.resume(throwing: error)
                }
            }
        } onCancel: {
            handle.terminate()
        }

        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        let remainingStdout = try? stdout.fileHandleForReading.readToEnd()
        let remainingStderr = try? stderr.fileHandleForReading.readToEnd()
        stdoutAccumulator.append(remainingStdout)
        stderrAccumulator.append(remainingStderr)

        return ProcessResult(
            stdout: stdoutAccumulator.text,
            stderr: stderrAccumulator.text,
            status: status
        )
    }

    // MARK: - Parsing

    private static func validate(videoId: String) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard videoId.count >= 6,
              videoId.count <= 64,
              videoId.unicodeScalars.allSatisfy({ allowed.contains($0) })
        else {
            throw YTDLPError.invalidVideoID
        }
    }

    private static func watchURL(for videoId: String) throws -> URL {
        if let url = URL(string: "https://music.youtube.com/watch?v=\(videoId)") {
            return url
        }
        throw YTDLPError.invalidVideoID
    }

    static func song(fromFlatPlaylistLine line: String) -> Song? {
        let fields = Self.fields(from: line, count: 4)
        guard fields.count == 4,
              (try? Self.validate(videoId: fields[0])) != nil,
              !fields[1].isEmpty
        else {
            return nil
        }

        let videoId = fields[0]
        let rawChannel = fields[3]
        let channel = rawChannel.isEmpty || rawChannel == "NA" ? "Unknown Artist" : rawChannel
        return Song(
            id: videoId,
            title: fields[1],
            artists: [Artist(id: "yt-dlp-\(channel)", name: channel)],
            duration: Self.duration(from: fields[2]),
            thumbnailURL: Self.thumbnailURL(for: videoId),
            videoId: videoId,
            hasVideo: true
        )
    }

    private static func fields(from line: String, count: Int) -> [String] {
        let separator: Character = "\t"
        var fields: [String] = []
        var current = ""
        for character in line {
            if character == separator, fields.count < count - 1 {
                fields.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        fields.append(current)
        return fields.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func duration(from value: String) -> TimeInterval? {
        guard let seconds = Double(value), seconds.isFinite, seconds > 0 else {
            return nil
        }
        return seconds
    }

    private static func thumbnailURL(for videoId: String) -> URL? {
        URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")
    }

    // MARK: - Executable Lookup

    private static func locateExecutable() -> URL? {
        if let override = ProcessInfo.processInfo.environment["KASET_YTDLP_PATH"],
           FileManager.default.isExecutableFile(atPath: override)
        {
            return URL(fileURLWithPath: override)
        }

        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/yt-dlp")
        let legacyBundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/yt-dlp")
        var candidates = [bundled, legacyBundled]

        // A sandboxed app may not resolve the Homebrew symlink; prefer the real
        // Cellar executable when it is available.
        let cellar = URL(fileURLWithPath: "/opt/homebrew/Cellar/yt-dlp")
        if let versions = try? FileManager.default.contentsOfDirectory(
            at: cellar,
            includingPropertiesForKeys: nil
        ) {
            candidates.append(contentsOf: versions
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .map { $0.appendingPathComponent("bin/yt-dlp") })
        }

        candidates.append(contentsOf: [
            URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            URL(fileURLWithPath: "/opt/homebrew/opt/yt-dlp/bin/yt-dlp"),
            URL(fileURLWithPath: "/usr/local/bin/yt-dlp"),
            URL(fileURLWithPath: "/usr/bin/yt-dlp"),
        ])

        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

// MARK: - ProcessResult

private struct ProcessResult: Sendable {
    let stdout: String
    let stderr: String
    let status: Int32
}

// MARK: - ProcessHandle

private final class ProcessHandle: @unchecked Sendable {
    let process = Process()

    func terminate() {
        if self.process.isRunning {
            self.process.terminate()
        }
    }
}

// MARK: - ProcessCompletion

private final class ProcessCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32, Error>?
    private var didResume = false

    func install(_ continuation: CheckedContinuation<Int32, Error>) {
        self.lock.lock()
        if self.didResume {
            self.lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.lock.unlock()
    }

    func resume(returning value: Int32) {
        self.resume(with: .success(value))
    }

    func resume(throwing error: Error) {
        self.resume(with: .failure(error))
    }

    private func resume(with result: Result<Int32, Error>) {
        self.lock.lock()
        guard !self.didResume else {
            self.lock.unlock()
            return
        }
        self.didResume = true
        let continuation = self.continuation
        self.continuation = nil
        self.lock.unlock()
        continuation?.resume(with: result)
    }
}

// MARK: - OutputAccumulator

private final class OutputAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data?) {
        guard let chunk, !chunk.isEmpty else { return }
        self.lock.lock()
        self.data.append(chunk)
        self.lock.unlock()
    }

    var text: String {
        self.lock.lock()
        defer { self.lock.unlock() }
        return String(bytes: self.data, encoding: .utf8) ?? ""
    }
}
