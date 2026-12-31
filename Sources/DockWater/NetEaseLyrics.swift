import Foundation
import SQLite3

struct PlaybackUpdate: Decodable {
    let payload: NowPlaying?
}

enum PlaybackCommand: String, CaseIterable {
    case previous = "previous-track"
    case toggle = "toggle-play-pause"
    case next = "next-track"
    enum Failure: Error { case unavailable }

    // media-control targets the system player. Recheck it at click time in
    // case another application took over since the last stream event.
    func send(using executable: URL, for expected: NowPlaying) throws {
        let probe = Process()
        let pipe = Pipe()
        probe.executableURL = executable
        probe.arguments = ["get", "--micros", "--no-artwork"]
        probe.standardOutput = pipe
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        guard probe.terminationStatus == 0,
              let now = try? JSONDecoder().decode(NowPlaying.self, from: data),
              now.bundleIdentifier == NowPlaying.netEaseID else { throw Failure.unavailable }
        let action: String
        if self == .toggle {
            // A queued drop must never toggle a different song, or invert an
            // independent play/pause action that has already taken effect.
            guard now.sameTrack(as: expected) else { throw Failure.unavailable }
            if now.isPlaying != expected.isPlaying { return }
            action = expected.isPlaying ? "pause" : "play"
        } else {
            action = rawValue
        }
        let player = Process()
        player.executableURL = executable
        player.arguments = [action]
        player.standardOutput = FileHandle.nullDevice
        player.standardError = FileHandle.nullDevice
        try player.run()
        player.waitUntilExit()
        if player.terminationStatus != 0 { throw Failure.unavailable }
    }
}

struct NowPlaying: Decodable {
    static let netEaseID = "com.netease.163music"
    let bundleIdentifier: String
    let title: String
    let artist: String
    let album: String?
    let durationMicros: Double
    let elapsedTimeMicros: Double
    let timestampEpochMicros: Double
    let playbackRate: Double
    let playing: Bool
    var artworkData: Data?

    var isPlaying: Bool { playing && playbackRate > 0 }
    var duration: Double { durationMicros / 1_000_000 }

    func position(at time: TimeInterval) -> Double {
        let elapsed = elapsedTimeMicros / 1_000_000
        let delta = playing ? (time - timestampEpochMicros / 1_000_000) * playbackRate : 0
        return max(0, min(duration, elapsed + delta))
    }

    // Follow the recording, independent of display lead or device calibration.
    // Limit the fades on very long instrumentals and on short clips.
    func albumDrive(at time: TimeInterval, lyrics: TimedLyrics?) -> Float {
        guard playing, playbackRate > 0 else { return 0 }
        guard duration > 0 else { return 1 }
        let t = position(at: time)
        let first = lyrics?.lines.first
        let last = lyrics?.lines.last
        let firstVoice = first?.words.first?.start ?? first?.start
        let lastVoice = last?.estimatedWords.last?.end ?? last?.end
        let limit = min(16, duration * 0.25)
        let intro = min(limit, max(1.5, firstVoice ?? 7))
        let outro = min(limit, max(1.5, lastVoice.map { duration - $0 } ?? 8))
        let x = Float(min(1, t / intro, (duration - t) / outro))
        return x * x * (3 - 2 * x)
    }

    func sameTrack(as other: NowPlaying?) -> Bool {
        title == other?.title && artist == other?.artist && album == other?.album
            && abs(durationMicros - (other?.durationMicros ?? 0)) < 100_000
    }
}

struct LyricLine: Equatable {
    struct Word: Equatable {
        let start: Double
        let end: Double
        let utf16End: Int
    }

    let start: Double
    var end: Double
    let text: String
    let words: [Word]
    var estimatedWords: [Word] = []

    // Split only at phrase boundaries. The highlight still sweeps across the
    // actual glyphs between boundaries, including ligatures and emoji.
    struct Phrase {
        var units = 0.0
        var pause = 0.0
        var utf16End = 0
    }

    var phrases: [Phrase] {
        var result = [Phrase]()
        var offset = 0
        for character in text {
            offset += character.utf16.count
            let pause: Double
            if "。！？!?；;…".contains(character) { pause = 1.1 }
            else if "，、,：:.".contains(character) { pause = 0.65 }
            else if character.isWhitespace { pause = 0.12 }
            else { pause = 0 }
            if pause == 0 {
                if result.last?.pause != 0 { result.append(Phrase()) }
                result[result.count - 1].units += character.isASCII ? 0.45 : 1
            } else if !result.isEmpty {
                result[result.count - 1].pause = max(result.last!.pause, pause)
            }
            if !result.isEmpty { result[result.count - 1].utf16End = offset }
        }
        if result.isEmpty { return [Phrase(units: 1, utf16End: offset)] }
        result[result.count - 1].pause = 0
        return result
    }
}

struct TimedLyrics {
    let lines: [LyricLine]
    let lead: TimeInterval
    private static let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):([0-5]?\d(?:\.\d{1,3})?)\]"#)
    private static let word = try! NSRegularExpression(pattern: #"\((\d+),(\d+),-?\d+\)"#)

    init(_ lrc: String, yrc: String = "", duration: Double) {
        var cues = [Double: (text: String, end: Double?, words: [LyricLine.Word])]()
        // A YRC line duration often runs right up to the next line. Its last
        // sung word ends earlier, leaving room to preview the next lyric.
        for raw in yrc.split(whereSeparator: { $0.isNewline }) {
            guard raw.first == "[", let close = raw.firstIndex(of: "]") else { continue }
            let times = raw[raw.index(after: raw.startIndex)..<close].split(separator: ",")
            guard times.count == 2, let ms = Double(times[0]), let length = Double(times[1]), length > 0 else { continue }
            let body = String(raw[raw.index(after: close)...])
            let source = body as NSString
            let range = NSRange(location: 0, length: source.length)
            let marks = Self.word.matches(in: body, range: range)
            var text = source.substring(to: marks.first?.range.location ?? source.length)
            var words = [LyricLine.Word]()
            var end = ms + length
            for (index, mark) in marks.enumerated() {
                let from = NSMaxRange(mark.range)
                let to = index + 1 < marks.count ? marks[index + 1].range.location : source.length
                let token = source.substring(with: NSRange(location: from, length: to - from))
                text += token
                guard token.contains(where: { !$0.isWhitespace }),
                      let t = Double(source.substring(with: mark.range(at: 1))),
                      let d = Double(source.substring(with: mark.range(at: 2))), t >= ms, d > 0,
                      t < ms + length, t / 1000 >= (words.last?.start ?? 0) else { continue }
                end = min(ms + length, t + d)
                words.append(.init(start: t / 1000, end: end / 1000, utf16End: text.utf16.count))
            }
            let leading = text.prefix(while: { $0.isWhitespace }).utf16.count
            text = String(text.drop(while: { $0.isWhitespace }))
            while text.last?.isWhitespace == true { text.removeLast() }
            let count = text.utf16.count
            words = words.map { .init(start: $0.start, end: $0.end, utf16End: min(count, $0.utf16End - leading)) }
            cues[ms / 1000] = (text, end / 1000, words)
        }

        if !cues.values.contains(where: { !$0.text.isEmpty }) {
            cues.removeAll()
            var offset = 0.0
            for raw in lrc.split(whereSeparator: { $0.isNewline }) {
                let line = String(raw).trimmingCharacters(in: .whitespaces)
                if line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]") {
                    offset = (Double(line.dropFirst(8).dropLast()) ?? 0) / 1000
                    continue
                }
                let source = line as NSString
                let matches = Self.stamp.matches(in: line, range: NSRange(location: 0, length: source.length))
                guard let last = matches.last else { continue }
                let text = source.substring(from: NSMaxRange(last.range)).trimmingCharacters(in: .whitespaces)
                for match in matches {
                    guard let minutes = Double(source.substring(with: match.range(at: 1))),
                          let seconds = Double(source.substring(with: match.range(at: 2))) else { continue }
                    let time = minutes * 60 + seconds
                    if cues[time] == nil || !text.isEmpty { cues[time] = (text, nil, []) }
                }
            }
            if offset != 0 { cues = Dictionary(uniqueKeysWithValues: cues.map { ($0.key - offset, $0.value) }) }
        }

        // Empty LRC timestamps mark the end of singing, never a blank display.
        let starts = cues.keys.filter { $0 < duration }.sorted()
        var parsed: [LyricLine] = starts.enumerated().compactMap { i, start in
            guard let cue = cues[start], !cue.text.isEmpty,
                  cue.text.range(of: #"^(作词|作曲|编曲|制作人|混音|母带|录音|和声)\s*[:：]"#, options: .regularExpression) == nil
            else { return nil }
            let next = i + 1 < starts.count ? starts[i + 1] : duration
            return LyricLine(start: start, end: min(cue.end ?? next, next), text: cue.text, words: cue.words)
        }
        // Estimate only untimed lines. The median pace of nearby lines limits
        // the sweep through a long instrumental gap without changing any start cues.
        if parsed.contains(where: { $0.words.isEmpty }) {
            let phrases = parsed.map(\.phrases)
            let units = phrases.map { $0.reduce(0.0) { $0 + $1.units + $1.pause } }
            let spans = parsed.map { $0.end - $0.start }
            for i in parsed.indices where parsed[i].words.isEmpty {
                let line = parsed[i]
                let neighbors = max(0, i - 2)...min(parsed.count - 1, i + 2)
                let rates = neighbors.compactMap { j -> Double? in
                    let rate = spans[j] / units[j]
                    return j != i && (0.08...1.2).contains(rate) ? rate : nil
                }.sorted()
                let span = spans[i]
                let duration: Double
                if rates.isEmpty {
                    duration = min(span, max(5, Double(line.text.count) * 0.6))
                } else {
                    let pace = (rates[(rates.count - 1) / 2] + rates[rates.count / 2]) * 0.5
                    let expected = units[i] * pace
                    duration = span > max(3, expected * 1.5) ? max(2, expected) : span
                }
                // Preview the next verse across a long unmarked instrumental.
                // Respect explicit end cues and never trim an ordinary short rest.
                if !rates.isEmpty, span - duration >= 3, i + 1 < parsed.count,
                   line.end == parsed[i + 1].start, cues[line.start]?.end == nil {
                    parsed[i].end = line.start + duration
                }
                let step = duration / units[i]
                var time = line.start
                parsed[i].estimatedWords = phrases[i].map { phrase in
                    let end = min(line.end, time + phrase.units * step)
                    defer { time = end + phrase.pause * step }
                    return LyricLine.Word(start: time, end: end, utf16End: phrase.utf16End)
                }
            }
        }
        lines = parsed
        // Keep the sweep, line changes and long-line scroll on one clock.
        lead = lines.contains(where: { !$0.words.isEmpty }) ? 0.12 : 0
    }

    func presentation(at position: Double) -> (line: LyricLine?, dots: Int) {
        guard let index = lines.firstIndex(where: { position < $0.end }) else { return (lines.last, 0) }
        let cue = lines[index]
        let entrance = cue.words.first?.start ?? cue.start
        let previousEnd = index > 0 ? lines[index - 1].end : 0
        let remaining = entrance - position
        guard entrance - previousEnd >= 3, remaining > 0, remaining <= 3 else { return (cue, 0) }
        return (cue, Int(ceil(remaining)))
    }
}

enum NetEaseLyrics {
    private struct Response: Decodable {
        struct LRC: Decodable { let lyric: String? }
        let code: Int
        let lrc: LRC?
        let yrc: LRC?
    }

    enum Failure: Error { case unmatched, unavailable, instrumental }

    // NetEase 3.1 supplies a session UUID in Now Playing. Resolve the numeric ID
    // locally so the only metadata sent to the lyrics endpoint is its own song ID.
    static func songID(for song: NowPlaying, storage: URL) -> Int64? {
        guard song.bundleIdentifier == NowPlaying.netEaseID, !song.title.isEmpty else { return nil }
        let durationMS = song.durationMicros / 1000
        let artist = normalized(song.artist)
        let album = normalized(song.album ?? "")
        func matches(_ artists: [[String: Any]], _ albumName: String?) -> Bool {
            normalized(artists.compactMap { $0["name"] as? String }.joined()) == artist
                && (album.isEmpty || normalized(albumName ?? "") == album)
        }

        // The active queue includes streamed songs that never enter dbTrack.
        // Match the playing metadata, not the list position (shuffle or a stale queue).
        let queue = storage.appendingPathComponent("file_storage/webdata/file/playingList")
        var ids = Set<Int64>()
        if let data = try? Data(contentsOf: queue),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = root["list"] as? [Any] {
            for case let item as [String: Any] in list {
                guard let track = item["track"] as? [String: Any],
                      track["name"] as? String == song.title,
                      let duration = track["duration"] as? Double, abs(duration - durationMS) < 2000,
                      let artists = track["artists"] as? [[String: Any]],
                      matches(artists, (track["album"] as? [String: Any])?["name"] as? String),
                      let id = Int64(track["id"] as? String ?? "") ?? track["id"] as? Int64,
                      id > 0 else { continue }
                ids.insert(id)
            }
            // A partial database must not break a tie between different recordings.
            if !ids.isEmpty { return ids.count == 1 ? ids.first : nil }
        }

        var db: OpaquePointer?
        let path = storage.appendingPathComponent("sqlite_storage.sqlite3").path
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        let sql = """
            SELECT id, json_extract(jsonStr,'$.artists'), json_extract(jsonStr,'$.album.name')
            FROM dbTrack WHERE json_extract(jsonStr,'$.name') = ?
            AND abs(json_extract(jsonStr,'$.duration') - ?) < 2000
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, song.title, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        sqlite3_bind_double(statement, 2, durationMS)
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement, 1),
                  let artists = try? JSONSerialization.jsonObject(with: Data(String(cString: raw).utf8)) as? [[String: Any]],
                  matches(artists, sqlite3_column_text(statement, 2).map { String(cString: $0) }) else { continue }
            let id = sqlite3_column_int64(statement, 0)
            if id > 0 { ids.insert(id) }
        }
        return ids.count == 1 ? ids.first : nil
    }

    private static func normalized(_ s: String) -> String {
        s.lowercased().filter { !($0.isWhitespace || "/,、，&·".contains($0)) }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config)
    }()

    static func load(_ song: NowPlaying) async throws -> TimedLyrics {
        let storage = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.netease.163music/Documents/storage")
        guard let id = songID(for: song, storage: storage) else { throw Failure.unmatched }
        try Task.checkCancellation()
        let url = URL(string: "https://music.163.com/api/song/lyric/v1?id=\(id)&lv=-1&yv=-1")!
        var request = URLRequest(url: url)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.unavailable }
        let result = try JSONDecoder().decode(Response.self, from: data)
        guard result.code == 200 else { throw Failure.unavailable }
        let lyrics = TimedLyrics(result.lrc?.lyric ?? "", yrc: result.yrc?.lyric ?? "", duration: song.duration)
        guard !lyrics.lines.isEmpty else { throw Failure.instrumental }
        return lyrics
    }
}
