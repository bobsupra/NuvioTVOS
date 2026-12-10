import Foundation

/// A separate VOD media/audio source played alongside the primary video stream.
///
/// The primary stream continues to supply video (preserving Dolby Vision, HDR10+, and frame-rate
/// matching) and embedded subtitles, while `HLSVideoEngine` demuxes the chosen audio track from
/// `url` and aligns its timestamps onto the primary video timeline using `offsetSeconds`.
public struct ExternalAudioSource: Sendable, Equatable, CustomStringConvertible {
    /// Maximum supported alignment offset in either direction (seconds).
    public static let maxAbsOffsetSeconds: Double = 120.0

    /// Clamp a caller-provided offset into `±maxAbsOffsetSeconds`, replacing non-finite values with `0`.
    public static func clampOffset(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, -maxAbsOffsetSeconds), maxAbsOffsetSeconds)
    }

    public var url: URL
    public var httpHeaders: [String: String]
    /// Explicit audio stream index inside `url`, or `nil` to auto-select its default audio track.
    public var trackIndex: Int?
    /// Presentation offset in seconds relative to the primary video.
    /// Positive delays external audio (audio plays later relative to video); negative advances it.
    public var offsetSeconds: Double

    public init(
        url: URL,
        httpHeaders: [String: String] = [:],
        trackIndex: Int? = nil,
        offsetSeconds: Double = 0
    ) {
        self.url = url
        self.httpHeaders = httpHeaders
        self.trackIndex = trackIndex
        self.offsetSeconds = Self.clampOffset(offsetSeconds)
    }

    public var description: String {
        let sortedHeaders = httpHeaders
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "\u{1}")
        let track = trackIndex.map(String.init) ?? "auto"
        let offset = String(format: "%.4f", offsetSeconds)
        return "ExternalAudioSource(url=\(url.absoluteString),track=\(track),offset=\(offset),headers=\(sortedHeaders))"
    }
}
