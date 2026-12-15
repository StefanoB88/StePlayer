import SwiftUI
import UIKit
import Shared

/// Raw failure reported by an engine; mapped to a user-facing `PlaybackError` by the view model.
struct EngineFailure {
    var message: String
    /// HTTP status from the AVPlayer error log (or CoreMedia error code mapping), if known.
    var httpStatus: Int?
    var nsError: NSError?
    /// The container could not be decoded by this engine.
    var unsupported = false
    /// The engine never produced a single frame of this stream (it failed while opening).
    var neverPlayed = false
}

struct TrackOption: Identifiable, Hashable {
    let id: String
    let name: String
    let isSelected: Bool
}

/// Rendering + transport abstraction so the UI doesn't care which decoder is in use.
/// AVPlayer handles HLS/MP4 (with AirPlay & PiP); VLCKit (optional) handles MKV/AVI/TS.
@MainActor
protocol PlayerEngine: AnyObject {
    var view: UIView { get }
    var isPlaying: Bool { get }
    var isBuffering: Bool { get }
    /// Paused on purpose (not opening, seeking or buffering): lets the view model notice a pause/resume that came
    /// from outside the app's buttons (Picture in Picture controls, an AirPlay receiver's remote, end of the video).
    var isPaused: Bool { get }
    /// Seconds.
    var currentTime: Double { get }
    /// Seconds, 0 when unknown or live.
    var duration: Double { get }
    var hasFailed: Bool { get }
    /// True when the loaded stream carries a video track (false for audio-only radio).
    var hasVideoTrack: Bool { get }
    /// Monotonic count of rendered/displayed video frames when the engine exposes it (nil = unavailable).
    var renderedVideoFrames: Int64? { get }
    /// True when the engine's video surface/decoder is known to be stuck while audio plays on.
    var isVideoRendererStuck: Bool { get }

    var onEnded: (() -> Void)? { get set }
    var onError: ((EngineFailure) -> Void)? { get set }
    /// The item is ready (tracks known): time for automatic track selection.
    var onReady: (() -> Void)? { get set }
    /// Playback stalled (rebuffering).
    var onStall: (() -> Void)? { get set }
    /// Playing / buffering state changed (lets the UI react before the next 1 s tick).
    var onStateChange: (() -> Void)? { get set }
    /// The audio or subtitle tracks changed after `onReady` (MPEG-TS streams that show up later, a channel's
    /// extra audio streams found in its segments): the lists and the automatic selection are done again.
    var onTracksChanged: (() -> Void)? { get set }

    /// Applied on the next `load`.
    var bufferProfile: BufferProfile? { get set }
    var subtitleStyle: SubtitleStyle? { get set }
    /// Audio/subtitle delay applied on the next `load` (and live when supported).
    var supportsDelays: Bool { get }
    func setDelays(audioMs: Int64, subtitleMs: Int64)

    func load(_ stream: PlayableStream, startAt: Double, title: String, subtitle: String?)
    func play()
    func pause()
    func seek(to seconds: Double)
    /// The seek bar is being dragged: shows the frame at `seconds` (no sound), like Android's scrubbing mode.
    /// Uses the stream's own connection and asks for the next frame only once the previous one is done (rapid
    /// reconnections could trip the provider's connection limit). The first call silences playback.
    func scrub(to seconds: Double)
    /// Drag finished: stops previewing and restores play/pause as it was (the caller then seeks to the final spot).
    func endScrub()
    /// Full teardown: stop, drop the item/media, cancel loading, remove observers. Idempotent. Never blocks.
    func stop()
    /// Like `stop()`; when the decoder closes asynchronously, returns a task that completes once the stream
    /// connection is really gone (the caller releases the connection lease only then). nil = already closed.
    func stopAndWait() -> Task<Void, Never>?

    /// Tracks in the shared `TrackInfo` form, for automatic selection via `Tracks.shared`.
    func trackInfos() async -> (audio: [TrackInfo], subtitles: [TrackInfo])
    /// Monospace lines for the stats overlay.
    func statsLines() -> [String]

    func audioTracks() async -> [TrackOption]
    func subtitleTracks() async -> [TrackOption]
    /// The stream carries this audio track but this engine can't play it (AVPlayer: the other audio streams
    /// muxed in HLS segments, a codec it has no decoder for): the view model reopens the stream with VLC.
    func needsOtherEngine(forAudio id: String) -> Bool
    func selectAudio(_ id: String)
    func selectSubtitle(_ id: String?)
    /// How the picture sits in the player ("Formato", the pinch): `AspectMode` raw value. 0 the whole picture,
    /// 1 stretched to the screen, 2 cropped to fill it. Kept by the engine for the stream it opens next.
    func setAspect(_ mode: Int)

    #if os(iOS)
    /// Whether this engine's video can go to Picture in Picture, now or after a reopen.
    var pictureInPicture: PictureInPictureSupport { get }
    /// Picture in Picture is on (or starting) with this engine's video.
    var isPictureInPictureActive: Bool { get }
    /// Asked before `load`: the stream is drawn where Picture in Picture can take it (see `.afterReopen`).
    var rendersForPictureInPicture: Bool { get set }
    /// The first picture of a stream opened with `rendersForPictureInPicture` is on screen.
    var onPictureInPictureReady: (() -> Void)? { get set }
    /// The Picture in Picture window was closed with its ✕ (not brought back to the app): the player must close.
    var onPictureInPictureClosed: (() -> Void)? { get set }
    func startPictureInPicture()
    /// The player is closing for good: no Picture in Picture window is left behind.
    func endPictureInPicture()
    #endif
}

#if os(iOS)
enum PictureInPictureSupport {
    /// `startPictureInPicture()` works now.
    case ready
    /// The engine can, once the stream is opened again with `rendersForPictureInPicture` (the advanced player
    /// normally draws with VLC's own view, which Picture in Picture can't show).
    case afterReopen
    /// Not on this device, or not with this engine.
    case unavailable
}
#endif

extension PlayerEngine {
    func setAspect(_ mode: Int) {}
    var hasVideoTrack: Bool { false }
    var renderedVideoFrames: Int64? { nil }
    var isVideoRendererStuck: Bool { false }
}

/// The audio list as the player shows it: EVERY track the stream carries, named with the shared rules
/// ("Italiano", "Inglese · 5.1", "Traccia 3"). Nothing is merged: two Italian tracks (5.1 and stereo, film and
/// audio description, a track whose language tag is wrong) are two entries, told apart by their title or a number.
enum TrackListing {
    static func audio(_ infos: [TrackInfo], selectedId: String?) -> [TrackOption] {
        var names = infos.enumerated().map { n, t in Tracks.shared.displayName(track: t, index: Int32(n)) }
        for (name, indexes) in Dictionary(grouping: names.indices, by: { names[$0] }) where indexes.count > 1 {
            // Same name twice: the track's own title tells them apart ("Italiano · Dolby 5.1"), a number otherwise.
            var seen: [String: Int] = [:]
            for i in indexes.sorted() {
                let parts = name.lowercased().components(separatedBy: " · ")
                let own = title(infos[i]).flatMap { parts.contains($0.lowercased()) ? nil : $0 } // not "Audio · Audio"
                let base = own.map { "\(name) · \($0)" } ?? name
                let n = seen[base.lowercased(), default: 0] + 1
                seen[base.lowercased()] = n
                names[i] = n == 1 ? base : "\(base) (\(n))"
            }
        }
        return infos.enumerated().map { n, t in TrackOption(id: t.id, name: names[n], isSelected: t.id == selectedId) }
    }

    /// The track's own title when it says more than its language ("Dolby 5.1", not "Italiano" or "ITA").
    private static func title(_ t: TrackInfo) -> String? {
        guard let label = t.label?.trimmingCharacters(in: .whitespaces), !label.isEmpty,
              !isLanguageName(label) else { return nil }
        return label
    }

    /// "Italiano", "English", "ITA": a title that is just the name or the code of a language the shared rules know.
    static func isLanguageName(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        // One word of letters: "HE-AAC 2.0" is a codec, not Hebrew (a tag may have a region, "he-IL"; a name doesn't).
        guard t.count >= 3, t.allSatisfy(\.isLetter), let code = Tracks.shared.normalize(tag: t) else { return false }
        return code.count == 2 // unknown three-letter words stay as they are ("aac"), known ones become "it"
    }

    /// The language a track is in: its tag, unless its title is the plain name of another language. Files muxed
    /// without language tags come out as "eng" (Matroska's default) or "und" with titles like "Italiano" / "English".
    static func language(tag: String?, title: String?) -> String? {
        if let title, isLanguageName(title) { return title }
        return tag
    }
}

enum PlaybackURL {
    /// Kotlin returns "file://<path>" for downloads; the path may contain spaces ("Application Support").
    static func make(_ raw: String) -> URL? {
        if raw.hasPrefix("file://") { return URL(fileURLWithPath: String(raw.dropFirst("file://".count))) }
        return URL(string: raw) ?? URL(string: raw.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? raw)
    }
}

enum EngineRouting {
    /// Containers AVFoundation can open natively.
    static let avContainers: Set<String> = ["m3u8", "mp4", "m4v", "mov", "m4a", "mp3", "aac", "3gp"]

    static func prefersVLC(_ container: String?) -> Bool {
        guard let c = container?.lowercased(), !c.isEmpty else { return false }
        return !avContainers.contains(c)
    }

    /// Xtream servers also serve live and catch-up as HLS: "/live/.../1.ts" → "/live/.../1.m3u8".
    static func hlsVariant(of stream: PlayableStream) -> PlayableStream? {
        let url = stream.url
        guard url.hasSuffix(".ts"), url.contains("/live/") || url.contains("/timeshift/") else { return nil }
        return PlayableStream(url: String(url.dropLast(3)) + ".m3u8", headers: stream.headers, isLive: stream.isLive, container: "m3u8")
    }

    /// The other way round, for VLC (same format Android plays): "/live/.../1.m3u8" → "/live/.../1.ts".
    /// Also the way out when the server's HLS output is broken or disabled.
    static func tsVariant(of stream: PlayableStream) -> PlayableStream? {
        let url = stream.url
        guard url.hasSuffix(".m3u8"), url.contains("/live/") else { return nil }
        return PlayableStream(url: String(url.dropLast(5)) + ".ts", headers: stream.headers, isLive: stream.isLive, container: "ts")
    }

    /// Same stream with the container learned from its first bytes.
    static func with(container: String, _ stream: PlayableStream) -> PlayableStream {
        PlayableStream(url: stream.url, headers: stream.headers, isLive: stream.isLive, container: container)
    }

    /// AVFoundation picks the parser from the URL extension or the server's Content-Type; streaming servers often
    /// give neither ("/movie/1/2/3" served as text/plain). When the bytes told us the format, say it explicitly.
    static func overrideMIME(for stream: PlayableStream, url: URL) -> String? {
        guard !url.isFileURL else { return nil }
        let ext = url.pathExtension.lowercased()
        switch stream.container?.lowercased() {
        case "m3u8" where ext != "m3u8": return "application/vnd.apple.mpegurl"
        case "mp4" where !["mp4", "m4v", "mov"].contains(ext): return "video/mp4"
        default: return nil
        }
    }
}

/// Hosts an engine's rendering view in SwiftUI.
struct EngineView: UIViewRepresentable {
    let engine: PlayerEngine
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        embed(engine.view, in: container)
        return container
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        if engine.view.superview !== uiView {
            uiView.subviews.forEach { $0.removeFromSuperview() }
            embed(engine.view, in: uiView)
        }
    }
    private func embed(_ view: UIView, in container: UIView) {
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
    }
}

#if os(tvOS)
import AVKit
import CoreMedia

/// Frame-rate matching for engines that don't go through AVPlayerViewController (VLC).
/// Only takes effect if the user enabled "Adatta frequenza / gamma dinamica" in tvOS settings.
@MainActor
enum DisplayCriteria {
    static func apply(frameRate: Float?) {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.keyWindow else { return }
        let manager = window.avDisplayManager
        guard let fps = frameRate, fps > 0 else {
            manager.preferredDisplayCriteria = nil
            return
        }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: 1920, height: 1080,
                                       extensions: nil, formatDescriptionOut: &format)
        guard let format else { return }
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: fps, formatDescription: format)
    }

    static func reset() { apply(frameRate: nil) }
}
#endif
