import AppKit
import QuartzCore
import IOKit.hidsystem
import SQLite3

@main
enum VerifyLyrics {
    @MainActor static func main() throws {
        try verifySongLookup()
        let lyrics = TimedLyrics("""
        [ar:测试]
        [offset:+100]
        [00:00.10]作词 : 测试
        [00:01.10][00:05.100]第一行
        [00:03.60]第二行
        [00:03.60]
        [00:07.10]
        [00:08.1]最后一行
        [00:09.10]混音：测试
        [99:00.00]超出时长
        """, duration: 10)
        func text(_ t: Double) -> String? { lyrics.presentation(at: t).line?.text }
        precondition(lyrics.lines.count == 4 && text(0) == "第一行" && text(0.99) == "第一行")
        precondition(text(1) == "第一行" && text(3.5) == "第二行")
        precondition(text(5) == "第一行" && text(6.99) == "第一行")
        precondition(text(7) == "最后一行" && text(7.9) == "最后一行" && text(8) == "最后一行")
        precondition(text(9) == "最后一行" && text(10) == "最后一行")
        precondition(text(2) == "第一行")
        let single = TimedLyrics("[00:00]只有一句", duration: 15)
        precondition(single.presentation(at: 0).line?.text == "只有一句" && single.presentation(at: 15).line?.text == "只有一句")
        precondition(TimedLyrics("没有时间戳\n[00:01]  ", duration: 15).presentation(at: 0).line == nil)
        print("OK LRC current lyric, intro, empty cues, credits, offsets, seek, repeats and outro")

        let words = TimedLyrics("[00:00]备用", yrc: """
        [1000,4000](1000,1000,0)第(2000,400,0)一(2400,600,0)行(3000,2000,0)
        [5000,2200](5000,2200,0)第二行
        [7000,1000]第三行
        """, duration: 10)
        func wordText(_ t: Double) -> String? { words.presentation(at: t).line?.text }
        precondition(wordText(0) == "第一行" && wordText(2.99) == "第一行")
        precondition(wordText(3) == "第二行" && wordText(4.99) == "第二行")
        precondition(wordText(5) == "第二行" && wordText(6.999) == "第二行")
        precondition(wordText(7) == "第三行" && wordText(9) == "第三行")
        precondition(words.lines[0].end == 3 && words.lines[1].end == 7)
        print("OK YRC current line until final word, early preview in gap, overlap and outro")
        let entrances = TimedLyrics("", yrc: """
        [4600,2400](5000,1600,0)开唱
        [12000,2000](12000,1300,0)间奏后
        [14400,1800](14400,1200,0)短停顿
        """, duration: 24)
        func dots(_ t: Double) -> Int { entrances.presentation(at: t).dots }
        precondition(dots(1.999) == 0 && dots(2) == 3 && dots(3) == 2 && dots(4) == 1 && dots(5) == 0)
        precondition(dots(6.599) == 0 && entrances.presentation(at: 6.6).line?.text == "间奏后")
        precondition(dots(8.99) == 0 && dots(9) == 3 && dots(10) == 2 && dots(11.99) == 1 && dots(12) == 0)
        precondition(dots(13.5) == 0 && dots(17) == 0 && dots(4.5) == 1)
        let lrcGap = TimedLyrics("[00:01]开始\n[00:03]\n[00:06]继续", duration: 8)
        precondition(lrcGap.presentation(at: 2.999).dots == 0 && lrcGap.presentation(at: 3).dots == 3)
        precondition(lrcGap.presentation(at: 5).dots == 1 && lrcGap.presentation(at: 6).dots == 0)
        print("OK first word countdown, instrumental, explicit LRC gap, short break, outro and seek")
        verifyGradient()
        verifyCalibration()
        verifyMasterPower()
        verifyReflection()
        verifyTurntable()
        verifyRecordChange()
        let first = words.lines[0]
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let sweep = LyricSweep(first, font: font, width: 45)!
        precondition(sweep.edge(at: 0.99) == 0 && sweep.edge(at: 1) == 0)
        precondition(sweep.edge(at: 1.2) > 0 && sweep.edge(at: 1.8) < sweep.edge(at: 2))
        precondition(abs(sweep.edge(at: 1.5) - sweep.edge(at: 2) * 0.5) < 0.001)
        precondition(sweep.edge(at: 2.5) > sweep.edge(at: 2.4) && sweep.edge(at: 3) == 45)
        precondition(words.lead == 0.12 && lyrics.lead == 0)
        let estimated = LyricSweep(lyrics.lines[0], font: font, width: 45)!
        precondition(estimated.edge(at: 0.5) == 0 && estimated.edge(at: 1) == 0)
        precondition(abs(estimated.edge(at: 2.25) - 22.5) < 0.001 && estimated.edge(at: 3.5) == 45)
        precondition(estimated.edge(at: 1.12) > estimated.edge(at: 1.10))
        let afterGap = LyricSweep(lrcGap.lines[1], font: font, width: 28)!
        precondition(afterGap.edge(at: 4) == 0 && afterGap.edge(at: 7) == 14)
        let outro = LyricSweep(single.lines[0], font: font, width: 56)!
        precondition(outro.edge(at: 3) < 56 && outro.edge(at: 8) == 56)
        precondition(LyricSweep(lyrics.lines[0], font: font, width: 0) == nil)
        // A long line should start and finish still and leave 40% of the
        // window for the next syllables when the text is moving at full speed.
        let longSweep = LyricSweep(lyrics.lines[0], font: font, width: 600)!
        let pan: (CGFloat) -> CGFloat = { longSweep.scrollOffset(for: $0, overflow: 400) }
        precondition(pan(80) == 0 && pan(560) == 400)
        precondition(pan(100) - pan(90) < pan(150) - pan(140))
        precondition(pan(545) - pan(535) < pan(480) - pan(470))
        for x in 0...600 {
            let edge = CGFloat(x)
            let visibleX = edge - pan(edge)
            precondition((0...200).contains(visibleX) && pan(edge) >= pan(edge - 1))
            if (160...480).contains(x) { precondition(abs(visibleX - 120) < 0.01) }
        }
        print("OK long-line lead-in, 60% reading position and soft stop")
        let mixedTiming = TimedLyrics("", yrc: "[0,1000](0,1000,0)甲\n[1000,3000]乙丙", duration: 5)
        let phrase = TimedLyrics("[00:00]微风，🌙光\n[00:03]", duration: 3).lines[0]
        let cues = phrase.estimatedWords
        precondition(cues.count == 2 && cues[0].end < cues[1].start && cues[1].utf16End == 6)
        let phraseSweep = LyricSweep(phrase, font: font, width: 85)!
        precondition(abs(phraseSweep.edge(at: cues[0].end) - phraseSweep.edge(at: cues[1].start - 0.01)) < 0.01)
        let fast = TimedLyrics("[00:00]甲乙丙丁\n[00:02]春风微雨\n[00:14]甲乙丙丁\n[00:16]", duration: 16)
        let slow = TimedLyrics("[00:00]甲乙丙丁\n[00:04]春风微雨\n[00:16]甲乙丙丁\n[00:20]", duration: 20)
        precondition(fast.lines[1].estimatedWords.last?.end == 4 && slow.lines[1].estimatedWords.last?.end == 8)
        precondition(fast.presentation(at: 3.99).line?.text == "春风微雨")
        precondition(fast.presentation(at: 4).line?.text == "甲乙丙丁" && fast.presentation(at: 11).dots == 3)
        precondition(slow.presentation(at: 7.99).line?.text == "春风微雨")
        precondition(mixedTiming.lines[0].estimatedWords.isEmpty && mixedTiming.lines[1].words.isEmpty)
        print("OK measured word priority, estimated pauses, UTF-16 and local pacing")
        precondition(LyricSweep(mixedTiming.lines[1], font: font, width: 30)!.edge(at: 2.5) == 15)
        let combined = TimedLyrics("", yrc: "[1000,4000](1000,1000,0) 甲乙(3000,1000,0) 🐟(4000,500,0)é ", duration: 8).lines[0]
        precondition(combined.text == "甲乙 🐟é")
        precondition(combined.words.map(\.utf16End) == [2, 5, combined.text.utf16.count])
        let rest = LyricSweep(combined, font: font, width: 70)!
        precondition(rest.edge(at: 2) == rest.edge(at: 2.99) && rest.edge(at: 3.01) > rest.edge(at: 3))
        precondition(rest.edge(at: 4.5) == 70 && rest.edge(at: 1.25) < rest.edge(at: 1.75))
        let mixed = TimedLyrics("", yrc: "[0,2000](0,1000,0)i(1000,1000,0)W", duration: 3).lines[0]
        precondition(LyricSweep(mixed, font: font, width: 22)!.edge(at: 1) < 11)
        print("OK continuous intra-glyph sweep, rests, proportional widths, graphemes, timing lead and plain LRC")

        let event = """
        {"payload":{"bundleIdentifier":"com.netease.163music","title":"测试","artist":"测试",
        "timestampEpochMicros":10000000,"elapsedTimeMicros":2500000,"durationMicros":10000000,
        "playbackRate":1.5,"playing":true}}
        """
        let song = try JSONDecoder().decode(PlaybackUpdate.self, from: Data(event.utf8)).payload!
        precondition(song.position(at: 11) == 4)
        precondition(song.position(at: 20) == 10)
        let pause = event.replacingOccurrences(of: "true", with: "false")
        let paused = try JSONDecoder().decode(PlaybackUpdate.self, from: Data(pause.utf8)).payload!
        precondition(song.sameTrack(as: paused) && paused.position(at: 11) == 2.5)
        precondition(text(paused.position(at: 120)) == "第一行" && text(song.position(at: 11)) == "第二行")
        print("OK playback clock, speed, pause and duration")

        let area = CGRect(x: 0, y: 1074.5, width: 751, height: 37.5)
        let short = NotchLayout.frame(leftArea: area, menuWidth: 351, textWidth: 120)!
        let long = NotchLayout.frame(leftArea: area, menuWidth: 580, textWidth: 700)!
        precondition(short.maxX == 739 && long.maxX == short.maxX)
        precondition(long.minX >= 592 && long.width < 700)
        precondition(area.contains(short) && area.contains(long))
        precondition(NotchLayout.frame(leftArea: area, menuWidth: 690, textWidth: 200)?.width == 37)
        precondition(NotchLayout.frame(leftArea: area, menuWidth: 700, textWidth: 200) == nil)
        precondition(NotchLayout.frame(leftArea: area, menuWidth: 0, textWidth: 200) == nil)
        print("OK fixed right edge, menu clearance, narrow and unknown menu")
        let pushed = NotchLayout.frame(leftArea: area, menuWidth: 351, textWidth: 120, iconEdge: 574.5)!
        precondition(pushed.maxX == 562 && pushed.width == short.width && pushed.minX >= 363)
        precondition(NotchLayout.frame(leftArea: area, menuWidth: 351, textWidth: 120, iconEdge: 501)?.minX == 363)
        precondition(NotchLayout.frame(leftArea: area, menuWidth: 351, textWidth: 120, iconEdge: 500.9) == nil)
        precondition(NotchLayout.frame(leftArea: area, menuWidth: 351, textWidth: 120, iconEdge: 980) == short)
        precondition(NotchLayout.frame(leftArea: area, menuWidth: 351, textWidth: 120, iconEdge: nil) == short)
        print("OK expanded icons shift the full line, hide at collision, return on collapse")
        precondition(!NotchLayout.isIcon(role: "AXMenuBar", subrole: nil, ownProcess: false, menuOwner: false))
        precondition(!NotchLayout.isIcon(role: "AXWindow", subrole: nil, ownProcess: true, menuOwner: false))
        precondition(!NotchLayout.isIcon(role: "AXStaticText", subrole: nil, ownProcess: true, menuOwner: false))
        precondition(NotchLayout.isIcon(role: "AXButton", subrole: nil, ownProcess: true, menuOwner: false))
        precondition(NotchLayout.isIcon(role: "AXMenuBarItem", subrole: "AXMenuExtra", ownProcess: false, menuOwner: true))
        var obstruction = MenuObstruction()
        for t in [0.295, 0.307, 0.319, 0.331, 0.343, 0.355, 0.367, 0.379] {
            precondition(!obstruction.shouldHide(at: t))
        }
        obstruction.clear()
        precondition(!obstruction.shouldHide(at: 1.0))
        precondition(!obstruction.shouldHide(at: 1.09))
        precondition(obstruction.shouldHide(at: 1.16))
        print("OK ignore the lyric window, transient menu gaps and confirmed collision")
        if CommandLine.arguments.contains("--motion") {
            verifyMotion()
            verifyPlaybackBar()
        }
    }

    private static func verifySongLookup() throws {
        let files = FileManager.default
        let storage = files.temporaryDirectory.appendingPathComponent("DockWater-lookup-\(UUID())")
        let queue = storage.appendingPathComponent("file_storage/webdata/file/playingList")
        try files.createDirectory(at: queue.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: storage) }
        func lookup(_ bundle: String = NowPlaying.netEaseID) -> Int64? {
            let song = NowPlaying(bundleIdentifier: bundle, title: "测试", artist: "A / B", album: "专辑",
                                  durationMicros: 238_190_312, elapsedTimeMicros: 0, timestampEpochMicros: 0,
                                  playbackRate: 1, playing: true)
            return NetEaseLyrics.songID(for: song, storage: storage)
        }
        func entry(_ id: Any, title: String = "测试", artist: String = "a",
                   album: String = "专辑", duration: Int = 238143) -> [String: Any] {
            ["track": ["id": id, "name": title, "artists": [["name": artist], ["name": "B"]],
                       "album": ["name": album], "duration": duration]]
        }
        func write(_ entries: [Any]) throws {
            try JSONSerialization.data(withJSONObject: ["list": entries]).write(to: queue)
        }
        precondition(lookup() == nil)
        try write([NSNull(), entry("1", title: "别的歌"), entry("2", artist: "C"),
                   entry("3", album: "现场"), entry("4", duration: 241000), entry("0"),
                   entry("bad"), entry("3400000001"), entry(3400000001)])
        precondition(lookup() == 3400000001 && lookup("other.player") == nil)

        var db: OpaquePointer?
        let path = storage.appendingPathComponent("sqlite_storage.sqlite3").path
        let opened = sqlite3_open(path, &db)
        defer { sqlite3_close(db) }
        precondition(opened == SQLITE_OK)
        let sql = """
            CREATE TABLE dbTrack (id TEXT PRIMARY KEY, jsonStr TEXT);
            INSERT INTO dbTrack VALUES ('42', '{"name":"测试","artists":[{"name":"A"},{"name":"B"}],"album":{"name":"专辑"},"duration":238143}');
            """
        let created = sqlite3_exec(db, sql, nil, nil, nil)
        precondition(created == SQLITE_OK && lookup() == 3400000001)
        try write([entry("42"), entry("43")])
        precondition(lookup() == nil) // A partial cache cannot disambiguate the queue.
        try write([entry("7", title: "别的歌")])
        precondition(lookup() == 42)
        try Data("{".utf8).write(to: queue)
        precondition(lookup() == 42)
        try files.removeItem(at: queue)
        precondition(lookup() == 42)
        print("OK NetEase queue priority, track identity, duplicate IDs, ambiguity and local database fallback")
    }

    private static func verifyMasterPower() {
        let domain = "DockWater.power.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        // Use the public preference keys to cover upgrades as well as new installs.
        for (dock, lyrics) in [(true, true), (false, true), (true, false)] {
            defaults.setPersistentDomain([
                "isEnabled": dock, "showLyrics": lyrics, "selectedStyle": "albumWave",
                "opacity": 0.64, "lyricOffsetsMS": ["speaker": 150]
            ], forName: domain)
            let settings = SettingsStore(defaults: defaults)
            precondition(settings.isPoweredOn && settings.dockActive == dock && settings.lyricsActive == lyrics)
            settings.isPoweredOn = false
            settings.isPoweredOn = false
            precondition(!settings.dockActive && !settings.lyricsActive && !settings.isPoweredOn)
            precondition(settings.wantsDockEffects == dock && settings.wantsLyrics == lyrics)
            let restored = SettingsStore(defaults: defaults)
            precondition(restored.effectsSuspended && !restored.dockActive && !restored.lyricsActive)
            restored.isPoweredOn = true
            for _ in 0..<20 {
                restored.isPoweredOn.toggle()
                precondition(!restored.dockActive && !restored.lyricsActive)
                restored.isPoweredOn.toggle()
                precondition(restored.dockActive == dock && restored.lyricsActive == lyrics)
            }
            restored.selectLyricOutput(uid: "speaker", name: "Speaker")
            precondition(restored.lyricOffsetMS == 150 && restored.selectedStyle == .albumWave && restored.opacity == 0.64)
            let saved = SettingsStore(defaults: defaults)
            precondition(saved.isPoweredOn && saved.dockActive == dock && saved.lyricsActive == lyrics)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.wantsDockEffects = false
        settings.wantsLyrics = false
        precondition(!settings.isPoweredOn && !settings.effectsSuspended)
        settings.isPoweredOn = true
        precondition(settings.dockActive && !settings.lyricsActive)
        settings.wantsLyrics = true
        settings.wantsDockEffects = false
        settings.isPoweredOn = false
        settings.isPoweredOn = true
        precondition(!settings.dockActive && settings.lyricsActive)
        print("OK master power restores both, lyrics only or Dock only after rapid switching and relaunch, preserves offsets")
    }

    private static func verifyCalibration() {
        let domain = "DockWater.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = SettingsStore(defaults: defaults)
        settings.setLyricOffset(50)
        precondition(settings.lyricOffsetMS == 0)
        settings.selectLyricOutput(uid: "a", name: "Speaker")
        settings.setLyricOffset(50)
        settings.selectLyricOutput(uid: "b", name: "Speaker")
        precondition(settings.lyricOffsetMS == 0)
        settings.setLyricOffset(3050)
        precondition(settings.lyricOffsetMS == 3000)
        settings.setLyricOffset(-3050)
        let restored = SettingsStore(defaults: defaults)
        restored.selectLyricOutput(uid: "a", name: "Renamed")
        precondition(restored.lyricOffsetMS == 50)
        restored.setLyricOffset(0)
        restored.selectLyricOutput(uid: "b", name: "Speaker")
        precondition(restored.lyricOffsetMS == -3000)
        restored.selectLyricOutput(uid: "a", name: "Speaker")
        precondition(restored.lyricOffsetMS == 0)
        print("OK per-output offsets, bounds, rename, restore and isolated reset")
    }

    private static func verifyGradient() {
        let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func sample(_ top: NSColor, _ bottom: NSColor) -> AlbumGradient {
            ctx.setFillColor(top.cgColor)
            ctx.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
            ctx.setFillColor(bottom.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
            let artwork = AlbumArtwork.decode(data)
            precondition(artwork.cover != nil)
            return artwork.gradient
        }
        let sunset = sample(.red, .blue)
        let dawn = sample(.blue, .red)
        precondition(sunset.stops.count == 7 && sunset.stops[0].x > sunset.stops[0].z)
        precondition(sunset.stops[6].z > sunset.stops[6].x)
        precondition(sunset.stops[3].z > 0.3 && sunset.stops[3].x > 0.3)
        precondition(dawn.stops[0].z > dawn.stops[0].x && dawn.stops[6].x > dawn.stops[6].z)
        verifyWaterFill(sunset, previous: dawn)
        let earth = NSColor(srgbRed: 0.28, green: 0.16, blue: 0.08, alpha: 1)
        for c in [NSColor.white, .black, .red, .gray, earth] {
            let g = sample(c, c)
            precondition(g.stops.first != g.stops.last)
            for rgb in g.stops { precondition(rgb.min() >= 0 && rgb.max() <= 1 && rgb.max() > 0.80) }
        }
        for neutral in [NSColor.black, .white] {
            let g = sample(neutral, neutral)
            let top = g.stops.first!, bottom = g.stops.last!
            precondition(top.z - top.x > 0.42 && top.y - bottom.y > 0.30)
            precondition(bottom.z > 0.80 && bottom.z < top.z)
        }
        let violet = NSColor(srgbRed: 0.06, green: 0.02, blue: 0.13, alpha: 1)
        let deep = sample(violet, violet).stops[3]
        precondition(deep.z > deep.x && deep.x > deep.y && deep.z > 0.85)
        let firstArt = AlbumArtwork(cover: ctx.makeImage()!, gradient: sunset)
        let same = firstArt.updating(with: .empty, changingTrack: false)
        precondition(same.cover === firstArt.cover && same.gradient == sunset)
        let waiting = same.updating(with: .empty, changingTrack: true)
        precondition(waiting.cover == nil && waiting.gradient == sunset)
        let lateArt = AlbumArtwork(cover: ctx.makeImage()!, gradient: dawn)
        let received = waiting.updating(with: lateArt, changingTrack: false)
        precondition(received.cover === lateArt.cover && received.gradient == dawn)
        var color = AlbumTransition(sunset)
        color.change(to: waiting.gradient, at: 1)
        precondition(color.sample(at: 4) == sunset)
        color.change(to: received.gradient, at: 4)
        precondition(color.sample(at: 4) == sunset && color.sample(at: 6.5) == dawn)
        print("OK deep, pale and dark covers, single colour transition after delayed artwork")
        let warm = sample(earth, earth).stops[3]
        precondition(warm.x > warm.y && warm.y > warm.z)
        let ice = sample(.black, .gray).stops[3]
        precondition(ice.z > ice.y && ice.y > ice.x)
        let complementary = AlbumGradient.blend(.init(1, 0.5, 0), .init(0, 0.5, 1), fraction: 0.5)
        precondition(complementary.x > 0.70 && complementary.z > 0.70)
        print("OK dark artwork, amber tones, cool neutrals and bright complementary transitions")
        precondition(AlbumArtwork.decode(nil).gradient == .fallback && AlbumArtwork.decode(Data([0, 1])).cover == nil)
        var fade = AlbumTransition()
        fade.change(to: sunset, at: 5)
        precondition(fade.sample(at: 5) == .fallback && fade.sample(at: 7.5) == sunset)
        let mid = fade.sample(at: 6.25)
        precondition(mid != sunset && mid != .fallback)
        fade.change(to: sunset, at: 6.25)
        precondition(fade.sample(at: 7.5) == sunset)
        fade.change(to: dawn, at: 6.25)
        precondition(fade.sample(at: 6.25) == mid && fade.sample(at: 8.75) == dawn)
        print("OK vertical artwork order, blur, neutral covers, missing covers, interrupted transitions")
    }

    private static func verifyWaterFill(_ gradient: AlbumGradient, previous: AlbumGradient) {
        let fill = AlbumWaterFill()
        let w = 140, h = 100
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func pixel(_ x: Int, _ y: Int) -> SIMD3<Int> {
            let p = ctx.data!.assumingMemoryBound(to: UInt8.self) + 4 * ((h - 1 - y) * w + x)
            return SIMD3(Int(p[0]), Int(p[1]), Int(p[2]))
        }
        let front: [Float] = [0.25, 0.25, 0.25, 0.25, 0.75, 0.75, 0.75, 0.75]
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        fill.draw(in: ctx, bounds: bounds, front: front, back: front, gradient: gradient)
        // The colour halfway down a trough matches halfway down a crest,
        // while the same screen row has different colours under each.
        let middle = pixel(30, 12)
        precondition(middle == pixel(110, 37) && middle != pixel(110, 12))
        precondition(pixel(110, 1).z > 170)
        precondition(pixel(110, 62).x > pixel(110, 62).z && pixel(110, 12).z > pixel(110, 12).x)
        fill.draw(in: ctx, bounds: bounds, front: front, back: front.map { $0 * 0.65 }, gradient: gradient)
        precondition(middle != pixel(110, 37))
        fill.draw(in: ctx, bounds: bounds, front: front, back: front, gradient: previous)
        let old = pixel(110, 12)
        fill.draw(in: ctx, bounds: bounds, front: front, back: front, gradient: gradient,
                  ripple: AlbumRipple(previous: previous, front: 0.5))
        precondition(pixel(30, 12) == middle && pixel(110, 12) == old)
        fill.draw(in: ctx, bounds: bounds, front: front, back: front, gradient: gradient,
                  ripple: AlbumRipple(previous: previous, front: 1.2))
        precondition(pixel(110, 12) != old)
        let reversed = Array(front.reversed())
        fill.draw(in: ctx, bounds: bounds, front: reversed, back: reversed, gradient: gradient)
        precondition(middle == pixel(30, 37) && middle == pixel(110, 12))
        print("OK colour follows local depth, moving crests, troughs and rear-wave refraction")
    }

    private static func verifyReflection() {
        let face = TurntableFace()
        for disc in [face.current, face.outgoing] {
            let glint = disc.reflection
            let bitmap = glint.contents as! CGImage
            let n = bitmap.width
            let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(bitmap, in: CGRect(x: 0, y: 0, width: n, height: n))
            let pixels = ctx.data!.assumingMemoryBound(to: UInt8.self)
            var lit = 0
            for y in 0..<n {
                for x in 0..<n where pixels[(y * n + x) * 4 + 3] > 12 {
                    let distance = hypot(Double(x - n / 2), Double(y - n / 2))
                    let r = distance * Double(TurntableLayout.recordRadius * 2) / Double(n)
                    precondition(r > TurntableLayout.coverRadius + 2 && r < TurntableLayout.recordRadius - 1)
                    lit += 1
                }
            }
            precondition(lit > 500)
            func light(_ angle: CGFloat) -> CGFloat {
                disc.place(at: .zero, angle: angle, tilt: 0)
                return glint.affineTransform().b
            }
            let start = light(0)
            precondition(abs(light(-2 * .pi) - start) < 0.00001)
            precondition(abs(light(-.pi / 2) - light(.pi / 2)) > 0.4)
            precondition(light(0) == start && glint.animationKeys() == nil)
        }
        print("OK highlights stay on both groove rings and move continuously through a revolution")
    }

    private static func verifyTurntable() {
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let dock = CGRect(x: 207, y: 10, width: 1296, height: 73)
        let layout = TurntableLayout(dock: dock, screen: screen)
        precondition(layout.frame.maxX <= dock.minX && screen.contains(layout.frame))
        precondition(layout.contains(CGPoint(x: 188, y: 52), pull: 0))
        precondition(layout.contains(CGPoint(x: 220, y: 50), pull: 0))
        precondition(!layout.contains(CGPoint(x: 310, y: 24), pull: 1))
        precondition(layout.contains(CGPoint(x: 100, y: 80), pull: 1))
        let full = TurntableLayout(dock: dock.offsetBy(dx: -200, dy: 0), screen: screen)
        precondition(full.above && full.frame.minY >= dock.maxY && screen.contains(full.frame))
        precondition(full.contains(CGPoint(x: 68, y: 103), pull: 0))
        let face = TurntableFace()
        for placement in [layout, full] {
            let anchor = TurntableLayout.pivot(above: placement.above)
            let center = TurntableLayout.recordCenter(above: placement.above)
            let rest = TurntablePose(pull: 0, above: placement.above)
            let open = TurntablePose(pull: 1, above: placement.above)
            precondition(open.center == center && open.scale == 1)
            if placement.above {
                precondition(rest.center.y == placement.bounds.minY)
            } else {
                precondition(rest.center.x == placement.bounds.maxX)
                precondition(anchor.x == TurntableLayout.size.width - 10)
            }
            let pivot = CGPoint(x: placement.frame.minX + (anchor.x - placement.bounds.minX) * placement.scale,
                                y: placement.frame.minY + anchor.y * placement.scale)
            precondition(placement.contains(pivot, pull: 1))
            precondition(rest.scale * TurntableLayout.recordRadius == TurntableLayout.restingRadius)
            for frame in 0...100 {
                let pull = CGFloat(frame) / 100
                var lastDistance = TurntableLayout.recordRadius
                for step in 0...100 {
                    let progress = CGFloat(step) / 100
                    let pose = TurntablePose(pull: pull, above: placement.above, progress: progress)
                    let tip = TurntablePose.stylus.applying(pose.armTransform)
                    let distance = hypot(anchor.x + tip.x - pose.center.x, anchor.y + tip.y - pose.center.y) / pose.scale
                    precondition(distance < lastDistance && distance > TurntableLayout.coverRadius)
                    precondition(abs(distance - (0.90 - 0.25 * progress) * TurntableLayout.recordRadius) < 0.001)
                    precondition(abs(hypot(tip.x, tip.y) - hypot(TurntablePose.stylus.x, TurntablePose.stylus.y)) < 0.001)
                    lastDistance = distance
                }
            }
            // Inspect the actual layers, including mid-swing reversals. The
            // bearing and the centre of rotation must stay tied to the Dock.
            for fps in [30, 60, 120] {
                var test = TurntableMotion()
                face.display(test, layout: placement)
                precondition(!face.current.platter.isHidden && face.current.platter.position == rest.center)
                precondition(face.current.platter.affineTransform().a == rest.scale)
                let fixed = face.bearing.affineTransform()
                let parked = face.arm.affineTransform()
                for (frames, open) in [(fps / 5, true), (fps / 10, false), (fps, true), (fps, false)] {
                    for _ in 0..<frames {
                        test.advance(open: open, playing: true, reduced: false, dt: 1 / CGFloat(fps))
                        face.display(test, layout: placement)
                        precondition(face.bearing.position == anchor && face.arm.position == anchor)
                        precondition(face.bearing.affineTransform() == fixed)
                        precondition(face.arm.anchorPoint == CGPoint(x: 0.5, y: 0.5))
                    }
                    if frames == fps { precondition((face.arm.affineTransform() != parked) == open) }
                }
            }
            let radius = TurntableLayout.coverRadius
            let cover = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            precondition(CGRect(origin: .zero, size: TurntableLayout.size).contains(cover))
            precondition(center.y + TurntableLayout.recordRadius <= TurntableLayout.size.height)
            let hover = CGPoint(x: placement.frame.minX + (center.x - placement.bounds.minX) * placement.scale,
                                y: placement.frame.minY + cover.maxY * placement.scale)
            precondition(placement.contains(hover, pull: 1))
        }
        let other = TurntableLayout(dock: dock.offsetBy(dx: -1710, dy: 400), screen: screen.offsetBy(dx: -1710, dy: 400))
        precondition(other.frame == layout.frame.offsetBy(dx: -1710, dy: 400))
        for fps in [30, 60, 120] {
            var motion = TurntableMotion()
            func run(_ frames: Int, open: Bool, playing: Bool = true) {
                for _ in 0..<frames {
                    let before = motion.pull
                    motion.advance(open: open, playing: playing, reduced: false, dt: 1 / CGFloat(fps))
                    precondition((0...1).contains(motion.pull) && abs(motion.pull - before) < 0.21)
                }
            }
            run(fps / 5, open: true)
            run(fps / 10, open: false)
            run(fps, open: true)
            precondition(motion.pull == 1 && motion.angle < 0 && motion.moving)
            run(2 * fps, open: true, playing: false)
            precondition(!motion.moving && motion.pull == 1)
            let angle = motion.angle
            face.display(motion, layout: layout)
            let stoppedLight = face.current.reflection.affineTransform()
            run(fps / 2, open: true, playing: false)
            face.display(motion, layout: layout)
            precondition(face.current.reflection.affineTransform() == stoppedLight)
            run(fps / 2, open: true)
            face.display(motion, layout: layout)
            precondition(face.current.reflection.affineTransform() != stoppedLight)
            precondition(motion.angle != angle)
            run(fps, open: false)
            precondition(motion.moving && motion.pull == 0 && motion.needleHeight == 0)
            motion.advance(open: true, playing: true, reduced: true, dt: 0.01)
            precondition(motion.pull == 1 && !motion.moving)
        }
        print("OK fixed bearing and arm pivot at 30/60/120 FPS, groove contact, side and top layouts, reversal, spin and pause")
    }

    private static func verifyRecordChange() {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let covers = [NSColor.orange, .cyan, .purple].map { color -> CGImage in
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            return ctx.makeImage()!
        }
        func song(_ title: String, paused: Bool = false, time: Double = 0) -> NowPlaying {
            NowPlaying(bundleIdentifier: NowPlaying.netEaseID, title: title, artist: "Artist", album: "Album",
                       durationMicros: 180_000_000, elapsedTimeMicros: paused ? 90_000_000 : 0,
                       timestampEpochMicros: time * 1_000_000, playbackRate: paused ? 0 : 1, playing: !paused)
        }
        let a = song("A"), b = song("B"), c = song("C")
        let vocals = TimedLyrics("", yrc: "[9500,2200](10000,1600,0)甲\n[165000,7000](165000,3000,0)乙", duration: 180)
        precondition(a.albumDrive(at: 0, lyrics: vocals) == 0)
        precondition(a.albumDrive(at: 5, lyrics: vocals) == 0.5)
        precondition(a.albumDrive(at: 10, lyrics: vocals) == 1)
        precondition(a.albumDrive(at: 168, lyrics: vocals) == 1)
        precondition(a.albumDrive(at: 174, lyrics: vocals) == 0.5)
        precondition(a.albumDrive(at: 180, lyrics: vocals) == 0)
        precondition(a.albumDrive(at: 3.5, lyrics: nil) == 0.5 && a.albumDrive(at: 176, lyrics: nil) == 0.5)
        precondition(song("A", paused: true).albumDrive(at: 60, lyrics: vocals) == 0)
        print("OK playback-based intro and outro, first and last sung words, instrumental fallback and pause")
        for above in [false, true] {
            for fps in [30, 60, 120] {
                var arm = TurntableMotion()
                func tick(_ playing: Bool, _ hovered: Bool) {
                    arm.update(track: song("A", paused: !playing), cover: covers[0], direction: .next,
                               hovered: hovered, reduced: false, dt: 1 / CGFloat(fps), wallTime: 90)
                    precondition(!arm.landed && !arm.awaitingDrop && arm.flight == nil && arm.cue == 0)
                }
                tick(true, false)
                precondition(arm.needleHeight == 0 && arm.pull == 0)
                for open in [false, true, false] {
                    for _ in 0..<fps {
                        tick(true, open)
                        precondition(arm.needleHeight == 0)
                    }
                    let pull: CGFloat = open ? 1 : 0
                    let target = TurntablePose.stylus.applying(TurntablePose(pull: pull, above: above, progress: 0.5).armTransform)
                    for playing in [false, true] {
                        var intermediate = 0
                        for _ in 0..<(2 * fps) {
                            let before = arm.needleHeight
                            tick(playing, open)
                            precondition(arm.pull == pull && (playing ? arm.needleHeight <= before : arm.needleHeight >= before))
                            let pose = TurntablePose(pull: arm.pull, above: above, progress: arm.progress, needleHeight: arm.needleHeight)
                            let tip = TurntablePose.stylus.applying(pose.armTransform)
                            precondition(abs(hypot(tip.x, tip.y) - hypot(target.x, target.y)) <= 0.801)
                            let travel = hypot(tip.x - target.x, tip.y - target.y)
                            if arm.needleHeight == 1 { precondition((16...18).contains(travel)) }
                            if arm.needleHeight == 0 { precondition(travel < 0.001) }
                            if arm.needleHeight > 0 && arm.needleHeight < 1 { intermediate += 1 }
                        }
                        precondition(intermediate >= 3 && arm.needleHeight == (playing ? 0 : 1) && arm.moving == playing)
                    }
                }
                for _ in 0..<(fps * 2) { tick(false, false) }
                for open in [true, false] {
                    for _ in 0..<fps { tick(false, open); precondition(arm.needleHeight == 1) }
                    precondition(!arm.moving)
                }
                let stoppedAngle = arm.angle
                var readyFrame: Int?
                for f in 1...fps {
                    arm.update(track: song("A", paused: true), cover: covers[0], direction: .next,
                               hovered: false, reduced: false, dt: 1 / CGFloat(fps), preparingPlay: true, wallTime: 90)
                    if arm.readyForPlayback && readyFrame == nil { readyFrame = f }
                    precondition(arm.needleHeight > 0 && arm.angle == stoppedAngle && !arm.landed)
                }
                precondition((0.12...0.16).contains(Double(readyFrame!) / Double(fps)))
                precondition(arm.needleHeight < 0.07)
                for _ in 0..<max(1, fps / 40) { tick(true, false) }
                precondition(arm.needleHeight == 0 && arm.angle != stoppedAngle)
                for _ in 0..<fps { tick(false, false) }
                tick(true, false)
                let h = arm.needleHeight
                tick(false, true)
                precondition(arm.needleHeight > h && arm.pull > 0)
            }
        }
        print("OK half-visible record, fixed-length swing, 130 ms play cue, wait for confirmation, no hover lift, interrupted drop")
        for direction in [TrackDirection.next, .previous] {
            for fps in [30, 60, 120] {
                var m = TurntableMotion()
                let dt = 1 / CGFloat(fps)
                func step(_ track: NowPlaying, hovered: Bool = true) {
                    m.update(track: track, cover: covers[0], direction: direction, hovered: hovered,
                             reduced: false, dt: dt, wallTime: 90)
                }
                for _ in 0..<(2 * fps) { step(a, hovered: false) }
                precondition(m.angle != 0 && m.steadySpin && m.pull == 0)
                let beforeIdle = m.angle
                m.update(track: a, cover: covers[0], direction: direction, hovered: false,
                         reduced: false, dt: 0.1, wallTime: 90.1)
                precondition(abs(beforeIdle - m.angle - 0.03 * .pi) < 0.0001)
                for _ in 0..<(2 * fps) { step(a) }
                var outgoing = m.angle
                var firstIncoming: CGFloat = 0, lastIncoming: CGFloat = 0
                for _ in 0..<(3 * fps) {
                    let wasFlying = m.flight != nil
                    let before = m.angle
                    step(b)
                    if m.flight == 0 {
                        precondition(abs((before - m.outgoingAngle) / dt - .pi * 0.30) < 0.025)
                        outgoing = m.outgoingAngle
                    } else if wasFlying {
                        let oldSpeed = (outgoing - m.outgoingAngle) / dt
                        let newSpeed = (before - m.angle) / dt
                        precondition(oldSpeed > 0.60 && oldSpeed < 1 && newSpeed > 0.95 && newSpeed < 1.40)
                        outgoing = m.outgoingAngle
                        if firstIncoming == 0 { firstIncoming = newSpeed }
                        lastIncoming = newSpeed
                    }
                }
                precondition(firstIncoming > lastIncoming && lastIncoming > 1)
                let before = m.angle
                step(b)
                precondition(abs((before - m.angle) / dt - .pi * 0.30) < 0.01)
            }
        }
        print("OK half-visible spinning disc, outgoing momentum, incoming spin and steady 9 rpm in both directions")
        var clock = TurntableMotion()
        clock.update(track: a, cover: covers[0], direction: .next, hovered: true, reduced: false, dt: 0.02, wallTime: 45)
        precondition(clock.progress == 0.25)
        clock.update(track: song("A", paused: true), cover: covers[0], direction: .next, hovered: true,
                     reduced: false, dt: 0.02, wallTime: 125)
        precondition(clock.progress == 0.5 && !clock.awaitingDrop)
        var nav = TrackNavigation()
        nav.observe(from: nil, to: a, at: 0)
        nav.request(.previous, at: 1)
        nav.observe(from: a, to: song("A", paused: true), at: 1.1)
        nav.observe(from: a, to: b, at: 1.2)
        precondition(nav.direction == .previous)
        nav.observe(from: b, to: c, at: 1.3)
        precondition(nav.direction == .next)
        nav.observe(from: c, to: b, at: 2)
        precondition(nav.direction == .previous)
        nav.observe(from: b, to: c, at: 3)
        nav.request(.next, at: 4)
        nav.observe(from: c, to: b, at: 4.1)
        precondition(nav.direction == .next)
        nav.observe(from: b, to: song("C", time: 180), at: 185)
        precondition(nav.direction == .next) // Automatic wrap in a two-song queue.
        nav.request(.previous, at: 186)
        nav.observe(from: c, to: a, at: 190)
        precondition(nav.direction == .next)
        nav.request(.previous, at: 191)
        nav.cancel(at: 191)
        nav.observe(from: a, to: b, at: 191.5)
        precondition(nav.direction == .next)
        nav.mediaKey(Int(NX_KEYTYPE_REWIND) << 16 | 0x0a00, at: 192)
        nav.mediaKey(Int(NX_KEYTYPE_FAST) << 16 | 0x0b00, at: 192.1)
        nav.observe(from: b, to: c, at: 192.2)
        precondition(nav.direction == .previous)
        nav.mediaKey(Int(NX_KEYTYPE_NEXT) << 16 | 0x0a00, at: 193)
        nav.observe(from: c, to: b, at: 193.1)
        precondition(nav.direction == .next)
        print("OK explicit previous/next, timeouts, failed command, media keys, playback history and natural wrap")
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
        let dock = CGRect(x: 218, y: 10, width: 1274, height: 72)
        let face = TurntableFace()
        let panel = CALayer()
        panel.addSublayer(face.root)
        for fps in [30, 60, 120] {
            let dt = 1 / CGFloat(fps)
            for inset in [0, 128, 218, 480] {
                let layout = TurntableLayout(dock: dock.offsetBy(dx: CGFloat(inset) - dock.minX, dy: 0), screen: screen)
                let seat = TurntableLayout.recordCenter(above: layout.above)
                let pivot = TurntableLayout.pivot(above: layout.above)
                panel.bounds = CGRect(origin: .zero, size: layout.frame.size)
                for (direction, hovered) in [(TrackDirection.next, false), (.next, true), (.previous, false), (.previous, true)] {
                    let reverse = direction == .previous
                    var motion = TurntableMotion()
                    for _ in 0..<fps {
                        motion.update(track: a, cover: covers[0], direction: .next, hovered: hovered, reduced: false, dt: dt)
                    }
                    precondition(motion.pull == (hovered ? 1 : 0))
                    var drops = 0
                    var lifted = false, together = false, landed = false
                    var oldX = seat.x, newX: CGFloat = reverse ? -.infinity : .infinity
                    var armRaised: CGAffineTransform?
                    for _ in 0..<(4 * fps) {
                        let before = motion.pull
                        motion.update(track: b, cover: covers[1], direction: direction, hovered: hovered, reduced: false, dt: dt)
                        if motion.landed {
                            drops += 1
                            precondition(!motion.awaitingDrop && motion.cue == 0 && motion.needleHeight == 0 && motion.flight == nil)
                        }
                        panel.bounds.size = (motion.needsRightSpace ? layout.rightFlightFrame : layout.frame).size
                        face.display(motion, layout: layout)
                        precondition(abs(before - motion.pull) < 0.21)
                        precondition(face.bearing.position == pivot && face.arm.position == pivot)
                        let pin = panel.convert(pivot, from: face.root)
                        precondition(abs(pin.x - (pivot.x - layout.bounds.minX) * layout.scale) < 0.001)
                        if face.current.cover === covers[0] {
                            if motion.cue > 0.9 && motion.pull > 0.95 { lifted = true }
                        } else if motion.flight != nil {
                            precondition(lifted && motion.pull == 1 && motion.cue == 1)
                            if armRaised == nil { armRaised = face.arm.affineTransform() }
                            precondition(face.arm.affineTransform() == armRaised)
                            precondition(face.outgoing.cover === covers[0] && face.current.cover === covers[1])
                            precondition(!face.outgoing.platter.isHidden && !face.current.platter.isHidden)
                            let old = face.outgoing.platter.position, new = face.current.platter.position
                            precondition(motion.direction == direction && motion.needsRightSpace == reverse)
                            if reverse {
                                precondition(old.x >= oldX && new.x >= newX && new.x <= seat.x)
                                if newX.isInfinite { precondition(old == seat && new.x + 70 <= layout.bounds.minX) }
                                // Check the scaled disc against the Dock corner, even before its centre crosses.
                                let transform = face.outgoing.platter.affineTransform()
                                let radius = TurntableLayout.recordRadius * hypot(transform.a, transform.b)
                                precondition(hypot(max(0, layout.bounds.maxX - old.x), max(0, old.y - layout.dockTop)) >= radius)
                            } else {
                                precondition(old.x <= oldX && new.x <= newX && new.x >= seat.x)
                                if newX.isInfinite { precondition(old == seat && new.x - 70 >= layout.bounds.maxX) }
                            }
                            oldX = old.x
                            newX = new.x
                            if old.y > seat.y + 30 && face.root.bounds.contains(old) && layout.bounds.contains(new) && face.outgoing.platter.opacity > 0.5 {
                                together = true
                            }
                        } else {
                            precondition(together && abs(newX - seat.x) < 3)
                            precondition(reverse ? oldX > layout.bounds.maxX + 40 : oldX < layout.bounds.minX - 40)
                            precondition(face.outgoing.platter.isHidden && face.current.cover === covers[1])
                            if !landed {
                                precondition(motion.pull == 1 && face.current.platter.position == seat)
                                landed = motion.needleHeight == 0 && motion.angle < 0
                            }
                        }
                    }
                    precondition(landed && drops == 1 && motion.pull == (hovered ? 1 : 0) && motion.moving && motion.needleHeight == 0)
                }
            }

            var m = TurntableMotion()
            func run(_ track: NowPlaying?, _ art: CGImage?, _ frames: Int, reduced: Bool = false) {
                for _ in 0..<frames {
                    m.update(track: track, cover: art, direction: .next, hovered: false, reduced: reduced, dt: dt)
                }
            }
            run(a, covers[0], fps)
            run(song("A", paused: true), covers[1], fps / 2)
            precondition(m.needleHeight == 1 && m.pull == 0 && m.cover === covers[1] && m.flight == nil)
            run(b, covers[1], fps / 2) // Another track with the very same label.
            precondition(m.moving && m.pull > 0.95)
            run(c, nil, fps / 2)
            run(c, covers[2], fps)
            precondition(m.cover === covers[2] && m.pull == 1)
            run(a, covers[0], fps / 3)
            run(b, covers[1], 1, reduced: true)
            precondition(m.cover === covers[1] && m.pull == 0 && !m.moving && m.cue == 0)
            // The missing-cover grace period extends the cycle by up to 320 ms.
            run(c, nil, fps * 5 / 2)
            precondition(m.pull == 1 && m.cover == nil)
            run(c, covers[2], 1)
            precondition(m.pull == 1 && m.cover === covers[2] && m.cue == 0)
            run(nil, nil, fps)
            run(a, covers[0], fps / 2)
            precondition(m.moving && m.pull == 0 && m.needleHeight == 0)
            run(b, covers[1], fps)
            precondition(m.flight != nil && m.direction == .next)
            var reversed = false
            for _ in 0..<(2 * fps) {
                m.update(track: a, cover: covers[0], direction: .previous, hovered: false, reduced: false, dt: dt)
                precondition(m.pull == 1)
                if m.flight != nil && m.direction == .previous {
                    precondition(m.outgoingCover === covers[1] && m.cover === covers[0])
                    reversed = true
                }
            }
            precondition(reversed && m.cover === covers[0] && m.cue == 0)
        }
        print("OK both flight directions, fixed arm, single return, midflight reversal, skips and delayed art at 30/60/120 FPS")
    }

    @MainActor private static func verifyPlaybackBar() {
        let bar = LyricPlaybackBar()
        let lyric = CGRect(x: 148, y: 0, width: 230, height: 22)
        var commands = [String]()
        bar.onCommand = { commands.append($0.rawValue) }
        func move(_ x: CGFloat, _ now: Double, _ line: CGRect, playing: Bool = true) {
            bar.update(pointer: CGPoint(x: x, y: 10), lyric: line, isPlaying: playing, now: now, animated: false)
        }
        move(80, 0, lyric)
        move(250, 1, lyric)
        move(250, 1.149, lyric)
        precondition(!bar.active && bar.alphaValue == 0)
        move(80, 1.15, lyric)
        move(151, 2, lyric)
        move(151, 2.15, lyric)
        let initial = bar.frame
        let buttons = bar.subviews.compactMap { $0 as? NSButton }
        precondition(bar.active && bar.alphaValue == 1 && initial.midX == lyric.midX && commands.isEmpty)
        precondition(bar.layer?.backgroundColor == nil && buttons.count == 3)
        move(initial.midX, 2.24, lyric)
        for button in buttons {
            precondition(button.acceptsFirstMouse(for: nil) && button.image != nil)
            precondition(!button.isBordered && button.layer?.backgroundColor == nil)
            precondition(bar.hitTest(CGPoint(x: initial.minX + button.frame.midX, y: 11)) === button)
            button.performClick(nil)
        }
        precondition(commands == ["previous-track", "toggle-play-pause", "next-track"])
        let short = CGRect(x: 342, y: 0, width: 36, height: 22)
        move(250, 2.5, short, playing: false)
        precondition(bar.frame == initial && bar.active && buttons[1].accessibilityLabel() == "播放")
        move(401, 2.7, short)
        precondition(!bar.active && bar.alphaValue == 0)
        move(375, 3, short)
        move(375, 3.15, short)
        precondition(bar.active && bar.frame.maxX == short.maxX)
        move(35, 3.5, CGRect(x: 2, y: 0, width: 48, height: 22))
        precondition(!bar.active && commands.count == 3)
        print("OK 150 ms hover, anchored borderless icons only, click, resume, narrow menus and exit")
    }

    // Use an empty, transparent window to sample the real compositor without
    // interacting with the user's menu bar or changing the active application.
    @MainActor private static func verifyMotion() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let panel = NSPanel(contentRect: CGRect(x: 400, y: 240, width: 420, height: 22),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        let strip = LyricStrip()
        panel.contentView?.wantsLayer = true
        panel.contentView?.addSubview(strip)
        let layer = strip.line.layer!
        for n in [3, 2, 1, 0] {
            strip.countdown(n, color: .white, animated: false)
            precondition(layer.sublayers?.filter { $0.opacity > 0 }.count == n)
        }
        let text = NSTextField(labelWithString: "测试")
        text.font = .systemFont(ofSize: 14, weight: .medium)
        text.wantsLayer = true
        text.frame = CGRect(x: 0, y: 1, width: 32, height: 20)
        text.textColor = .clear
        strip.line.addSubview(text)
        func place(_ edge: CGFloat, animated: Bool = true, restoring: Bool = false) {
            strip.place(CGRect(x: edge - 184, y: 0, width: 184, height: 22), animated: animated, restoring: restoring)
            CATransaction.flush()
            precondition(strip.frame.width == 420 && strip.layer?.masksToBounds == true)
            precondition(strip.line.frame.maxX == edge)
        }
        func sample(_ count: Int, fading: Bool = false) -> [CGFloat] {
            (0..<count).map { _ in
                RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
                let visible = layer.presentation()!.frame
                let clip = strip.layer!.presentation()!.bounds
                precondition(abs(visible.width - 184) < 0.01)
                precondition(visible.minX >= clip.minX - 0.01 && visible.maxX <= clip.maxX + 0.01)
                precondition(panel.isVisible && !strip.isHidden && !strip.line.isHidden)
                if !fading { precondition(layer.presentation()?.opacity == 1 && panel.alphaValue == 1) }
                return visible.maxX
            }
        }
        place(420, animated: false)
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        // Observe the spinning layer on a transparent, off-panel platter.
        // It should turn at 9 rpm even with the display link idling at 10 Hz.
        let disc = TurntableFace().current
        panel.contentView?.layer?.addSublayer(disc.platter)
        func spin(_ angle: CGFloat, steady: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            disc.place(at: CGPoint(x: -160, y: -160), angle: angle, tilt: 0, steady: steady)
            CATransaction.commit()
            CATransaction.flush()
        }
        spin(-0.25, steady: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        let start = CACurrentMediaTime()
        let firstAngle = disc.rotating.presentation()!.affineTransform().b
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        spin(-0.35, steady: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let endAngle = disc.rotating.presentation()!.affineTransform().b
        let distance = asin(firstAngle) - asin(endAngle)
        precondition(abs(distance - (CACurrentMediaTime() - start) * 0.3 * .pi) < 0.045)
        spin(-0.5, steady: false)
        precondition(disc.rotating.animation(forKey: "spin") == nil)
        disc.platter.removeFromSuperlayer()
        print("OK compositor spin keeps 9 rpm during idle and stops on handoff")
        place(235)
        let left = sample(18)
        place(420)
        let right = sample(20)
        precondition(left == left.sorted(by: >) && left.last == 235 && Set(left).count > 4)
        precondition(right == right.sorted() && right.last == 420 && Set(right).count > 4)
        for edge in [390.0, 350.0, 279.0, 235.0] {
            place(edge)
            _ = sample(2)
        }
        precondition(sample(15).last == 235)
        place(420, animated: false)
        place(250)
        let partial = sample(4).last!
        place(420)
        let offset = (layer.animation(forKey: "slide") as! CABasicAnimation).fromValue as! CGFloat
        precondition(partial > 250 && partial < 420 && abs(420 + offset - partial) < 3)
        precondition(sample(20).last == 420)
        place(235, animated: false)
        precondition(layer.animation(forKey: "slide") == nil)
        place(420, restoring: true)
        precondition(layer.animation(forKey: "restore") != nil && sample(20, fading: true).last == 420)
        print("OK full line inside clip throughout expansion, collapse, successive edges, reversal and recovery")
        let cue = TimedLyrics("", yrc: "[1000,1800](1000,800,0)测(2200,600,0)试", duration: 4).lines[0]
        let sweep = LyricSweep(cue, font: text.font!, width: text.frame.width)!
        let host = text.layer!
        let original = host.frame
        strip.revealLine(host, animated: true)
        precondition(abs((host.animation(forKey: "lineChange")?.duration ?? 0) - 0.1) < 0.001)
        sweep.install(on: host, position: 1, rate: 1)
        CATransaction.flush()
        var edges = [CGFloat]()
        for _ in 0..<16 {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
            let shown = host.presentation()!
            precondition(shown.opacity > 0.40 && shown.frame == original)
            edges.append(host.mask!.presentation()!.position.x)
        }
        precondition(host.presentation()!.opacity == 1)
        strip.revealLine(host, animated: false)
        precondition(host.animation(forKey: "lineChange") == nil)
        print("OK 100 ms anchored line change without an empty frame, reduced motion and live sweep")
        precondition(Set(edges).count >= 8 && edges == edges.sorted() && edges.last! < sweep.edge(at: 1.8))
        sweep.install(on: host, position: 1.4, rate: 0)
        precondition(host.mask?.animation(forKey: "sweep") == nil && host.mask?.position.x == sweep.edge(at: 1.4))
        sweep.install(on: host, position: 2, rate: 2, overflow: 12)
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        precondition(abs(host.mask!.presentation()!.position.x - sweep.edge(at: 2)) < 0.1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.16))
        precondition(host.mask!.presentation()!.position.x > sweep.edge(at: 2))
        let scrollOffset = host.presentation()!.transform.m41
        let expected = 12 - sweep.scrollOffset(for: host.mask!.presentation()!.position.x, overflow: 12)
        precondition(abs(scrollOffset - expected) < 0.5)
        print("OK compositor sweep within one character, pause, seek through a rest, synchronized scroll and double speed")
        let plain = TimedLyrics("[00:01]测试\n[00:03]", duration: 10).lines[0]
        let estimated = LyricSweep(plain, font: text.font!, width: text.frame.width)!
        host.removeAnimation(forKey: "scroll")
        estimated.install(on: host, position: 1.5, rate: 1, overflow: 12)
        CATransaction.flush()
        edges.removeAll()
        for _ in 0..<16 {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
            let edge = host.mask!.presentation()!.position.x
            edges.append(edge)
            let offset = estimated.scrollOffset(for: edge, overflow: 12)
            precondition(abs(host.presentation()!.transform.m41 - (12 - offset)) < 0.5)
        }
        precondition(Set(edges).count >= 8 && edges == edges.sorted() && edges.first! >= estimated.edge(at: 1.5))
        host.removeAnimation(forKey: "scroll")
        estimated.install(on: host, position: 2.5, rate: 0)
        precondition(host.mask?.animation(forKey: "sweep") == nil && host.mask?.position.x == estimated.edge(at: 2.5))
        print("OK estimated LRC sweep moves continuously, scrolls with the text and freezes on pause")

        let controls = LyricPlaybackBar()
        controls.subviews.forEach { $0.isHidden = true }
        panel.contentView?.addSubview(controls)
        let line = CGRect(x: 230, y: 0, width: 184, height: 22)
        func hover(_ inside: Bool, now: Double, frames: Int) {
            let pointer = CGPoint(x: inside ? line.midX : 0, y: 11)
            controls.update(pointer: pointer, lyric: line, isPlaying: true, now: now, animated: true)
            strip.fadeForHover(visible: !controls.active, animated: true)
            CATransaction.flush()
            for _ in 0..<frames {
                RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
                let total = controls.layer!.presentation()!.opacity + strip.layer!.presentation()!.opacity
                precondition(abs(total - 1) < 0.06, "Hover brightness dip: \(total)")
            }
        }
        hover(true, now: 0, frames: 3)
        hover(true, now: 0.16, frames: 4)
        hover(false, now: 0.23, frames: 12)
        hover(true, now: 1, frames: 1)
        hover(true, now: 1.16, frames: 12)
        precondition(controls.active && controls.layer!.presentation()!.opacity == 1)
        hover(false, now: 1.4, frames: 12)
        precondition(!controls.active && strip.layer!.presentation()!.opacity == 1)
        print("OK synchronized opacity through hover, reversal and exit")
    }
}
