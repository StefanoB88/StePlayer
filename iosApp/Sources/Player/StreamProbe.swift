import Foundation
import Shared

/// Looks at the first bytes of a VOD stream to learn what it REALLY is.
///
/// Streaming servers often label files ".mp4" that are actually MKV/AVI, or answer with an HTML/JSON
/// error page (expired account, too many connections) instead of the video. AVPlayer then fails
/// with a generic "format not supported". Probing first lets us route to the right engine and
/// show the real reason. The probe request asks for 4 KB only and is closed immediately, so it
/// never keeps a provider connection busy.
enum StreamProbe {
    enum Kind: Equatable {
        case mp4          // MP4 / MOV / M4V (ISO BMFF)
        case matroska     // MKV / WebM
        case avi
        case mpegTS
        case flv
        case hls          // HLS manifest text
        case serverError(httpStatus: Int?, snippet: String)  // HTML/JSON/text instead of media
        case unknown
    }

    struct Result: Equatable {
        let kind: Kind
        let httpStatus: Int?
    }

    /// Container hint that matches the bytes (nil when the probe can't tell).
    static func container(for kind: Kind) -> String? {
        switch kind {
        case .mp4: return "mp4"
        case .matroska: return "mkv"
        case .avi: return "avi"
        case .mpegTS: return "ts"
        case .flv: return "flv"
        case .hls: return "m3u8"
        default: return nil
        }
    }

    static func probe(url: URL, headers: [String: String], timeout: TimeInterval = 8) async -> Result? {
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 1
        config.timeoutIntervalForRequest = timeout
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() } // close the socket right away

        do {
            let (bytes, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 4096 { break }
            }
            if let status, status >= 400 {
                return Result(kind: .serverError(httpStatus: status, snippet: snippet(data)), httpStatus: status)
            }
            return Result(kind: classify(data), httpStatus: status)
        } catch {
            return nil // network problems are handled by the player's normal error path
        }
    }

    /// Same classification for a downloaded file (the extension saved with it can be wrong too).
    static func probeFile(path: String) -> Result? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 4096), !data.isEmpty else { return nil }
        return Result(kind: classify(data), httpStatus: nil)
    }

    static func classify(_ d: Data) -> Kind {
        let b = [UInt8](d.prefix(4096))
        guard b.count >= 4 else { return .unknown }
        func ascii(_ from: Int, _ len: Int) -> String {
            guard b.count >= from + len else { return "" }
            return String(bytes: b[from..<(from + len)], encoding: .ascii) ?? ""
        }
        // ISO BMFF, also fragmented MP4 / CMAF ("styp", "sidx", "moof") and progressive-download hints ("pdin").
        if b.count >= 12, ["ftyp", "moov", "mdat", "free", "skip", "wide", "styp", "sidx", "moof", "pdin"].contains(ascii(4, 4)) {
            return .mp4
        }
        if b[0] == 0x1A, b[1] == 0x45, b[2] == 0xDF, b[3] == 0xA3 { return .matroska }
        if ascii(0, 4) == "RIFF", ascii(8, 3) == "AVI" { return .avi }
        if ascii(0, 3) == "FLV" { return .flv }
        if b[0] == 0x47, b.count > 188, b[188] == 0x47 { return .mpegTS }
        if b.count > 196, b[4] == 0x47, b[196] == 0x47 { return .mpegTS } // M2TS (192-byte packets)
        let text = String(decoding: b.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#EXTM3U") { return .hls }
        let lower = text.lowercased()
        if lower.hasPrefix("<") || lower.hasPrefix("{") || lower.hasPrefix("[") || lower.contains("<html") {
            return .serverError(httpStatus: nil, snippet: snippet(d))
        }
        return .unknown
    }

    private static func snippet(_ d: Data) -> String {
        String(decoding: d.prefix(160), as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// Finds the audio streams muxed inside the segments of an HLS stream that declares no audio renditions.
///
/// Xtream servers serve a live channel as HLS by cutting its MPEG-TS in pieces: every audio stream of the
/// channel (Italian, original language, audio description) is inside the segments, but nothing in the playlist
/// says so. AVPlayer then plays the first one only and offers no choice, while VLC (and ExoPlayer on Android)
/// list them all. Reading the programme map of one segment tells us what the channel really carries.
/// Two short requests (playlist + the first bytes of a segment), once per stream address and session.
@MainActor
enum MuxedAudioProbe {
    /// One audio elementary stream of the programme map.
    struct Stream: Sendable, Equatable {
        let pid: Int
        /// ISO 639 code from the stream's language descriptor ("ita"), nil when it has none.
        let language: String?
        /// "SDH" / "audio description" from the descriptor's audio type: read by the shared naming rules.
        let label: String?
    }

    private static var cache: [String: [TrackInfo]] = [:]
    nonisolated static let idPrefix = "pid:"

    /// What an earlier probe of this address found (nil = never probed).
    static func cached(_ url: String) -> [TrackInfo]? { cache[url] }

    /// Audio streams, lowest PID first (the one AVPlayer plays). Empty when the
    /// stream has audio renditions, isn't MPEG-TS, is encrypted, or can't be read.
    static func tracks(url: URL, headers: [String: String]) async -> [TrackInfo] {
        let key = url.absoluteString
        if let known = cache[key] { return known }
        guard let found = await probe(url: url, headers: headers) else { return [] } // network trouble: ask again next time
        let tracks = found.enumerated().map { n, a in
            TrackInfo(id: idPrefix + String(a.pid), language: a.language, label: a.label, channelCount: 0, isDefault: n == 0, isForced: false)
        }
        cache[key] = tracks
        return tracks
    }

    private nonisolated static func probe(url: URL, headers: [String: String]) async -> [Stream]? {
        guard url.scheme == "http" || url.scheme == "https" else { return [] }
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 1
        config.timeoutIntervalForRequest = 6
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        guard var playlist = await text(url, headers, session) else { return nil }
        guard playlist.text.hasPrefix("#EXTM3U") else { return [] }
        var base = playlist.url
        if playlist.text.contains("#EXT-X-STREAM-INF") {
            // Master playlist: with audio renditions AVPlayer already offers the choice.
            let lines = playlist.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if lines.contains(where: { $0.hasPrefix("#EXT-X-MEDIA") && $0.contains("TYPE=AUDIO") }) { return [] }
            guard let i = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }),
                  let uri = lines[(i + 1)...].first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
                  let variant = URL(string: uri, relativeTo: base)?.absoluteURL,
                  let media = await text(variant, headers, session) else { return nil }
            playlist = media
            base = media.url
        }
        let lines = playlist.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        // Fragmented MP4 or encrypted segments: no programme map to read.
        if lines.contains(where: { $0.hasPrefix("#EXT-X-MAP") || ($0.hasPrefix("#EXT-X-KEY") && !$0.contains("METHOD=NONE")) }) { return [] }
        let segments = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        let isLive = !lines.contains("#EXT-X-ENDLIST")
        guard let uri = isLive ? segments.last : segments.first,
              let segment = URL(string: uri, relativeTo: base)?.absoluteURL else { return [] }

        var request = URLRequest(url: segment, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("bytes=0-131071", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            if let status = (response as? HTTPURLResponse)?.statusCode, status >= 400 { return nil }
            var data = Data()
            data.reserveCapacity(32 * 1024)
            for try await byte in bytes {
                data.append(byte)
                // The programme map is repeated several times a second: it is in the first few hundred packets.
                if data.count % (188 * 64) == 0, let found = audioStreams(inTS: data) { return found }
                if data.count >= 128 * 1024 { break }
            }
            return audioStreams(inTS: data) ?? []
        } catch {
            return nil
        }
    }

    private nonisolated static func text(_ url: URL, _ headers: [String: String], _ session: URLSession) async -> (text: String, url: URL)? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        guard let (data, response) = try? await session.data(for: request),
              ((response as? HTTPURLResponse)?.statusCode ?? 200) < 400, data.count < 2_000_000 else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, response.url ?? url) // after redirects: relative segment addresses resolve against the final one
    }

    /// The audio elementary streams of the first programme of an MPEG-TS, read from its PAT and PMT.
    /// nil while the programme map hasn't been seen (or the bytes aren't MPEG-TS).
    nonisolated static func audioStreams(inTS data: Data) -> [Stream]? {
        let b = [UInt8](data)
        // Packet size and alignment: 188 bytes, or 192 (M2TS, 4 bytes of timecode first).
        var size = 188, start = -1
        search: for packet in [188, 192] {
            for offset in 0..<min(packet * 2, b.count) where b[offset] == 0x47 {
                if offset + packet * 2 < b.count, b[offset + packet] == 0x47, b[offset + packet * 2] == 0x47 {
                    size = packet; start = offset
                    break search
                }
            }
        }
        guard start >= 0 else { return nil }

        var pmtPid = -1
        var section: [UInt8] = []   // the PMT section being collected (it can span several packets)
        var needed = 0
        var p = start
        while p + 188 <= b.count {
            defer { p += size }
            guard b[p] == 0x47 else { continue }
            let pid = (Int(b[p + 1] & 0x1F) << 8) | Int(b[p + 2])
            let unitStart = b[p + 1] & 0x40 != 0
            let control = (b[p + 3] >> 4) & 0x3
            guard control & 0x1 != 0, pid == 0 || pid == pmtPid else { continue }
            var i = p + 4
            if control & 0x2 != 0 { i += 1 + Int(b[i]) }
            guard i < p + 188 else { continue }
            if unitStart {
                i += 1 + Int(b[i]) // pointer field
                guard i + 3 <= p + 188 else { continue }
                section = Array(b[i..<(p + 188)])
                needed = 3 + ((Int(section[1] & 0x0F) << 8) | Int(section[2]))
            } else if !section.isEmpty, section.count < needed {
                section += b[i..<(p + 188)]
            } else {
                continue
            }
            guard section.count >= needed, needed >= 12 else { continue }
            let s = Array(section[0..<needed])
            section = []
            if pid == 0, s[0] == 0x00 {
                var j = 8
                while j + 4 <= needed - 4 {
                    let program = (Int(s[j]) << 8) | Int(s[j + 1])
                    if program != 0 { pmtPid = (Int(s[j + 2] & 0x1F) << 8) | Int(s[j + 3]); break }
                    j += 4
                }
            } else if pid == pmtPid, s[0] == 0x02 {
                return audioStreams(inPMT: s)
            }
        }
        return nil
    }

    private nonisolated static func audioStreams(inPMT s: [UInt8]) -> [Stream] {
        var found: [Stream] = []
        let end = s.count - 4 // CRC
        var j = 12 + ((Int(s[10] & 0x0F) << 8) | Int(s[11]))
        while j + 5 <= end {
            let type = s[j]
            let pid = (Int(s[j + 1] & 0x1F) << 8) | Int(s[j + 2])
            let infoEnd = min(end, j + 5 + ((Int(s[j + 3] & 0x0F) << 8) | Int(s[j + 4])))
            // MPEG audio, AAC (ADTS / LATM), AC-3, E-AC-3; "private data" is audio when a descriptor says so.
            var isAudio = [0x03, 0x04, 0x0F, 0x11, 0x81, 0x87].contains(type)
            var language: String?
            var label: String?
            var d = j + 5
            while d + 2 <= infoEnd {
                let tag = s[d], length = Int(s[d + 1])
                let body = d + 2
                guard body + length <= infoEnd else { break }
                switch tag {
                case 0x0A where length >= 4: // ISO 639 language + audio type
                    language = String(bytes: s[body..<(body + 3)], encoding: .ascii)
                    switch s[body + 3] {
                    case 2: label = "SDH"
                    case 3: label = "audio description"
                    default: break
                    }
                case 0x6A, 0x7A, 0x7B, 0x7C: // AC-3, E-AC-3, DTS, AAC (DVB)
                    if type == 0x06 { isAudio = true }
                case 0x05 where length >= 4 && type == 0x06: // registration: "AC-3", "EAC3", "DTS1", "Opus"
                    let format = String(bytes: s[body..<(body + 4)], encoding: .ascii) ?? ""
                    if ["AC-3", "EAC3", "DTS1", "DTS2", "DTS3", "Opus"].contains(format) { isAudio = true }
                default: break
                }
                d = body + length
            }
            if isAudio { found.append(Stream(pid: pid, language: language, label: label)) }
            j = infoEnd
        }
        // Among several streams of one kind an HLS client plays the one with the lowest PID.
        return found.sorted { $0.pid < $1.pid }
    }
}
