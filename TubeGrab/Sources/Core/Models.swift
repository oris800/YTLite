import Foundation

/// Metadata and streams of a single YouTube video.
struct VideoInfo: Identifiable, Hashable {
    let id: String
    let title: String
    let author: String
    let durationSeconds: Int
    let thumbnailURL: URL?
    let isLive: Bool
    let streams: [MediaStream]
    let clientsUsed: [String]
    var captions: [CaptionTrack] = []
}

enum StreamKind: String, Codable, Hashable {
    case muxed
    case videoOnly
    case audioOnly
}

enum VideoCodecFamily: String, Hashable {
    case h264 = "H.264"
    case hevc = "HEVC"
    case av1 = "AV1"
    case vp9 = "VP9"
    case other = "?"

    /// Higher is better quality per bit.
    var qualityRank: Int {
        switch self {
        case .av1: return 4
        case .vp9: return 3
        case .hevc: return 2
        case .h264: return 1
        case .other: return 0
        }
    }

    /// Codecs every iPad can decode and the Photos app accepts.
    var isUniversallyCompatible: Bool { self == .h264 || self == .hevc }
}

struct MediaStream: Identifiable, Hashable {
    var id: String { "\(itag)|\(audioTrackId ?? "-")|\(isDrc ? 1 : 0)" }

    let itag: Int
    let url: URL
    let mimeType: String
    let container: String
    let codecs: String
    let kind: StreamKind
    let width: Int?
    let height: Int?
    let fps: Int?
    let bitrate: Int?
    let averageBitrate: Int?
    let contentLength: Int64?
    let approxDurationMs: Int64?
    let qualityLabel: String?
    let audioQuality: String?
    let audioSampleRate: Int?
    let audioTrackId: String?
    let audioTrackName: String?
    let isDefaultAudioTrack: Bool
    let isDrc: Bool
    let client: String
    let userAgent: String?

    var videoCodec: VideoCodecFamily {
        let c = codecs.lowercased()
        if c.hasPrefix("avc1") || c.hasPrefix("avc3") { return .h264 }
        if c.hasPrefix("av01") { return .av1 }
        if c.hasPrefix("vp9") || c.hasPrefix("vp09") { return .vp9 }
        if c.hasPrefix("hev1") || c.hasPrefix("hvc1") { return .hevc }
        return .other
    }

    var isMP4: Bool { container == "mp4" }

    /// Best-effort size in bytes (exact when YouTube reports contentLength).
    func estimatedSize(durationSeconds: Int) -> Int64? {
        if let contentLength { return contentLength }
        let rate = averageBitrate ?? bitrate
        guard let rate, durationSeconds > 0 else { return nil }
        return Int64(rate) * Int64(durationSeconds) / 8
    }

    var resolutionLabel: String {
        if let qualityLabel, !qualityLabel.isEmpty { return qualityLabel }
        if let height { return "\(height)p" + ((fps ?? 0) > 30 ? "\(fps!)" : "") }
        return "?"
    }

    var audioKbps: Int? {
        guard let rate = averageBitrate ?? bitrate else { return nil }
        return Int((Double(rate) / 1000).rounded())
    }
}

/// What the user chose to download.
struct DownloadRequest: Hashable, Codable {
    enum Mode: String, Codable { case merged, single, audioOnly }

    let videoID: String
    let title: String
    let author: String
    let thumbnailURL: URL?
    let mode: Mode
    let videoItag: Int?
    let audioItag: Int?
    let audioTrackId: String?
    let label: String
}

func formatBytes(_ bytes: Int64?) -> String {
    guard let bytes, bytes > 0 else { return "—" }
    let f = ByteCountFormatter()
    f.allowedUnits = [.useKB, .useMB, .useGB]
    f.countStyle = .file
    return f.string(fromByteCount: bytes)
}

func formatDuration(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// One caption track as listed in the player response (captions.playerCaptionsTracklistRenderer).
struct CaptionTrack: Identifiable, Hashable {
    var id: String { vssId.isEmpty ? "\(languageCode)|\(isAuto)" : vssId }

    let baseURL: URL
    let languageCode: String     // "en", "en-GB", "iw" (YouTube's code for Hebrew), ...
    let name: String
    let vssId: String            // ".en", "a.en" (a. = auto-generated)
    let isAuto: Bool             // kind == "asr"
    let isTranslatable: Bool
    let requiresPOToken: Bool    // exp=xpe / xpv in the URL -> not downloadable without a token
    let client: String
}
