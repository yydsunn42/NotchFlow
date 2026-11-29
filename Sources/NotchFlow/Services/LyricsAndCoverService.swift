import AppKit
import Foundation

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: TimeInterval
    let text: String
    let translation: String?
}

struct EnrichedTrackMetadata {
    let artwork: NSImage?
    let duration: TimeInterval?
    let lyrics: [LyricLine]
}

/// Fetches HD album artwork and timestamped LRC lyrics (with translations)
/// via public NetEase Cloud Music, Apple iTunes Search, and LRCLIB APIs.
@MainActor
final class LyricsAndCoverService {
    private var cache: [String: EnrichedTrackMetadata] = [:]
    private var cacheOrder: [String] = []
    private let maxCacheEntries = 20

    func cachedMetadata(title: String, artist: String) -> EnrichedTrackMetadata? {
        cache[Self.cacheKey(title: title, artist: artist)]
    }

    private func storeInCache(_ result: EnrichedTrackMetadata, for key: String) {
        if cache[key] == nil && cacheOrder.count >= maxCacheEntries {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        } else {
            cacheOrder.removeAll { $0 == key }
        }
        cache[key] = result
        cacheOrder.append(key)
    }

    func fetchMetadata(title: String, artist: String, needsArtwork: Bool) async -> EnrichedTrackMetadata {
        let key = Self.cacheKey(title: title, artist: artist)
        if let existing = cache[key], (!needsArtwork || existing.artwork != nil) {
            return existing
        }

        let query = Self.buildQuery(title: title, artist: artist)
        guard !query.isEmpty else {
            return EnrichedTrackMetadata(artwork: nil, duration: nil, lyrics: [])
        }

        var artwork: NSImage? = cache[key]?.artwork
        var duration: TimeInterval? = cache[key]?.duration
        var lyrics: [LyricLine] = cache[key]?.lyrics ?? []

        // 1. Try NetEase Cloud Music public search + detail + lyric API
        if let neteaseMatch = await Self.searchNetEaseSong(title: title, artist: artist, query: query) {
            if duration == nil, let ms = neteaseMatch.durationMs, ms > 0 {
                duration = ms / 1000.0
            }
            if needsArtwork && artwork == nil {
                artwork = await Self.fetchNetEaseAlbumCover(songID: neteaseMatch.id)
            }
            if lyrics.isEmpty {
                lyrics = await Self.fetchNetEaseLyrics(songID: neteaseMatch.id)
            }
        }

        // 2. Fallback artwork via Apple iTunes Search API
        if needsArtwork && artwork == nil {
            artwork = await Self.fetchITunesArtwork(query: query)
        }

        // 3. Fallback lyrics via LRCLIB
        if lyrics.isEmpty {
            lyrics = await Self.fetchLRCLIBLyrics(title: title, artist: artist)
        }

        let result = EnrichedTrackMetadata(artwork: artwork, duration: duration, lyrics: lyrics)
        storeInCache(result, for: key)
        return result
    }

    // MARK: - LRC Parsing & Matching

    static func activeIndex(in lines: [LyricLine], at elapsed: TimeInterval) -> Int? {
        guard !lines.isEmpty else { return nil }
        var matched: Int?
        for (idx, line) in lines.enumerated() {
            if line.time <= elapsed + 0.15 {
                matched = idx
            } else {
                break
            }
        }
        return matched ?? 0
    }

    static func parseLRC(_ lrc: String, translation: String? = nil) -> [LyricLine] {
        let mainEntries = parseRawTimestamps(lrc)
        let transEntries = translation.map { parseRawTimestamps($0) } ?? []

        var lines: [LyricLine] = []
        for (idx, entry) in mainEntries.enumerated() {
            let matchedTrans = transEntries.first { abs($0.time - entry.time) <= 0.35 }?.text
            lines.append(
                LyricLine(
                    id: idx,
                    time: entry.time,
                    text: entry.text,
                    translation: matchedTrans
                )
            )
        }
        return lines
    }

    private static func parseRawTimestamps(_ raw: String) -> [(time: TimeInterval, text: String)] {
        let pattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var parsed: [(time: TimeInterval, text: String)] = []
        let rawLines = raw.components(separatedBy: .newlines)

        for line in rawLines {
            let nsLine = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last.map { $0.range.location + $0.range.length } ?? 0
            let lyricText = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricText.isEmpty else { continue }

            for m in matches {
                let minStr = nsLine.substring(with: m.range(at: 1))
                let secStr = nsLine.substring(with: m.range(at: 2))
                let fracStr = m.range(at: 3).location != NSNotFound ? nsLine.substring(with: m.range(at: 3)) : "0"

                guard let mins = Double(minStr), let secs = Double(secStr) else { continue }
                let fracVal = Double(fracStr) ?? 0
                let fracSeconds: TimeInterval
                switch fracStr.count {
                case 1: fracSeconds = fracVal / 10.0
                case 2: fracSeconds = fracVal / 100.0
                case 3: fracSeconds = fracVal / 1000.0
                default: fracSeconds = 0
                }
                parsed.append((time: mins * 60.0 + secs + fracSeconds, text: lyricText))
            }
        }

        return parsed.sorted { $0.time < $1.time }
    }

    // MARK: - NetEase Cloud Music Public API

    private struct NetEaseSearchMatch {
        let id: Int
        let durationMs: Double?
    }

    private nonisolated static func searchNetEaseSong(
        title: String,
        artist: String,
        query: String
    ) async -> NetEaseSearchMatch? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/search/get/web?s=\(encoded)&type=1&limit=5")
        else { return nil }

        guard let json = await fetchJSON(url: url, referer: "https://music.163.com/"),
              let result = json["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]],
              !songs.isEmpty
        else { return nil }

        let normTitle = normalize(title)
        let normArtist = normalize(artist)

        var bestSong: [String: Any] = songs[0]
        var bestScore = -1

        for song in songs {
            let sName = normalize((song["name"] as? String) ?? "")
            let artists = (song["artists"] as? [[String: Any]]) ?? []
            let aNames = artists.compactMap { $0["name"] as? String }.map(normalize).joined(separator: " ")

            var score = 0
            if sName == normTitle { score += 5 }
            else if !normTitle.isEmpty && (sName.contains(normTitle) || normTitle.contains(sName)) { score += 3 }

            if !normArtist.isEmpty && (aNames.contains(normArtist) || normArtist.contains(aNames)) {
                score += 4
            }

            if score > bestScore {
                bestScore = score
                bestSong = song
            }
        }

        guard let songID = bestSong["id"] as? Int else { return nil }
        let durMs = bestSong["duration"] as? Double
        return NetEaseSearchMatch(id: songID, durationMs: durMs)
    }

    private nonisolated static func fetchNetEaseAlbumCover(songID: Int) async -> NSImage? {
        guard let url = URL(string: "https://music.163.com/api/song/detail/?ids=%5B\(songID)%5D"),
              let json = await fetchJSON(url: url, referer: "https://music.163.com/"),
              let songs = json["songs"] as? [[String: Any]],
              let first = songs.first,
              let album = first["album"] as? [String: Any],
              let picUrlStr = album["picUrl"] as? String,
              let picURL = URL(string: "\(picUrlStr)?param=240y240")
        else { return nil }

        return await fetchImage(url: picURL)
    }

    private nonisolated static func fetchNetEaseLyrics(songID: Int) async -> [LyricLine] {
        guard let url = URL(string: "https://music.163.com/api/song/lyric?id=\(songID)&lv=1&tv=1"),
              let json = await fetchJSON(url: url, referer: "https://music.163.com/")
        else { return [] }

        let lrcDict = json["lrc"] as? [String: Any]
        let tlyricDict = json["tlyric"] as? [String: Any]
        guard let lrcText = lrcDict?["lyric"] as? String, !lrcText.isEmpty else {
            return []
        }
        let transText = tlyricDict?["lyric"] as? String
        return await MainActor.run {
            parseLRC(lrcText, translation: transText)
        }
    }

    // MARK: - Apple iTunes & LRCLIB Fallbacks

    private nonisolated static func fetchITunesArtwork(query: String) async -> NSImage? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&media=music&entity=song&limit=3"),
              let json = await fetchJSON(url: url, referer: nil),
              let results = json["results"] as? [[String: Any]],
              let first = results.first,
              let art100 = first["artworkUrl100"] as? String
        else { return nil }

        let hd = art100.replacingOccurrences(of: "100x100bb", with: "256x256bb")
        guard let imgURL = URL(string: hd) else { return nil }
        return await fetchImage(url: imgURL)
    }

    private nonisolated static func fetchLRCLIBLyrics(title: String, artist: String) async -> [LyricLine] {
        let q = buildQuery(title: title, artist: artist)
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://lrclib.net/api/search?q=\(encoded)")
        else { return [] }

        var req = URLRequest(url: url, timeoutInterval: 5)
        req.setValue("NotchFlow/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = items.first
        else { return [] }

        if let synced = first["syncedLyrics"] as? String, !synced.isEmpty {
            return await MainActor.run {
                parseLRC(synced, translation: nil)
            }
        }
        if let plain = first["plainLyrics"] as? String, !plain.isEmpty {
            let rawLines = plain
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return rawLines.enumerated().map { idx, text in
                LyricLine(id: idx, time: Double(idx) * 3.0, text: text, translation: nil)
            }
        }
        return []
    }

    // MARK: - HTTP & Normalization Helpers

    private nonisolated static func fetchJSON(url: URL, referer: String?) async -> [String: Any]? {
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        if let referer {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    private nonisolated static func fetchImage(url: URL) async -> NSImage? {
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let img = NSImage(data: data)
        else { return nil }
        return img
    }

    private static func cacheKey(title: String, artist: String) -> String {
        "\(normalize(title))|\(normalize(artist))"
    }

    private nonisolated static func buildQuery(title: String, artist: String) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist
            .replacingOccurrences(of: "播放中 ·", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty || cleanTitle == "网易云音乐" {
            return ""
        }
        if cleanArtist.isEmpty || cleanArtist.contains("辅助功能") || cleanArtist.contains("media-control") {
            return cleanTitle
        }
        return "\(cleanTitle) \(cleanArtist)"
    }

    private nonisolated static func normalize(_ str: String) -> String {
        str.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
    }
}
