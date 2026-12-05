import Foundation

struct AudioTrackOption: Identifiable, Hashable {
    let id: String          // audioTrack.id, or "default"
    let name: String
    let isDefault: Bool
}

/// One row in the quality list.
struct VideoOption: Identifiable, Hashable {
    let video: MediaStream
    let audio: MediaStream?
    let estimatedSize: Int64?

    var id: String { "\(video.itag)-\(audio?.itag ?? 0)-\(audio?.audioTrackId ?? "")" }
    var codec: VideoCodecFamily { video.videoCodec }
    var height: Int { video.height ?? 0 }
    var fps: Int { video.fps ?? 30 }

    var title: String {
        let h = video.height ?? 0
        let w = video.width ?? 0
        let shortSide = min(h, w) > 0 ? min(h, w) : h
        var label = "\(shortSide)p"
        if fps > 30 { label += "\(fps)" }
        switch shortSide {
        case 2160...: label += " · 4K"
        case 1440..<2160: label += " · 2K"
        case 1080..<1440: label += " · Full HD"
        case 720..<1080: label += " · HD"
        default: break
        }
        return label
    }
}

/// Organises raw streams into what the UI offers.
struct FormatCatalog {
    let durationSeconds: Int
    let videoStreams: [MediaStream]   // MP4 video-only
    let audioStreams: [MediaStream]   // MP4 audio-only (AAC)
    let muxedStreams: [MediaStream]   // MP4 with audio+video in one file
    let audioTracks: [AudioTrackOption]

    init(info: VideoInfo) {
        durationSeconds = info.durationSeconds
        let mp4 = info.streams.filter { $0.isMP4 }
        videoStreams = mp4.filter { $0.kind == .videoOnly && $0.videoCodec != .other && $0.videoCodec != .vp9 }
        audioStreams = mp4.filter { $0.kind == .audioOnly }
        muxedStreams = mp4.filter { $0.kind == .muxed }.sorted { ($0.height ?? 0) > ($1.height ?? 0) }

        var tracks: [String: AudioTrackOption] = [:]
        for a in audioStreams {
            let id = a.audioTrackId ?? "default"
            if tracks[id] == nil {
                tracks[id] = AudioTrackOption(id: id, name: a.audioTrackName ?? "ברירת מחדל", isDefault: a.isDefaultAudioTrack)
            }
        }
        audioTracks = tracks.values.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name < rhs.name
        }
    }

    var defaultAudioTrackID: String? {
        audioTracks.first(where: { $0.isDefault })?.id ?? audioTracks.first?.id
    }

    var isEmpty: Bool { videoStreams.isEmpty && audioStreams.isEmpty && muxedStreams.isEmpty }

    /// Best AAC stream for a track: non-DRC first, then highest bitrate.
    func bestAudio(trackID: String?) -> MediaStream? {
        let wanted = trackID ?? defaultAudioTrackID
        let pool = audioStreams.filter { ($0.audioTrackId ?? "default") == (wanted ?? "default") }
        let candidates = pool.isEmpty ? audioStreams : pool
        return candidates.sorted { a, b in
            if a.isDrc != b.isDrc { return !a.isDrc }
            return (a.averageBitrate ?? a.bitrate ?? 0) > (b.averageBitrate ?? b.bitrate ?? 0)
        }.first
    }

    /// All audio-only choices for the chosen track, best first.
    func audioOptions(trackID: String?) -> [MediaStream] {
        let wanted = trackID ?? defaultAudioTrackID
        let pool = audioStreams.filter { ($0.audioTrackId ?? "default") == (wanted ?? "default") }
        return (pool.isEmpty ? audioStreams : pool).sorted { a, b in
            if a.isDrc != b.isDrc { return !a.isDrc }
            return (a.averageBitrate ?? a.bitrate ?? 0) > (b.averageBitrate ?? b.bitrate ?? 0)
        }
    }

    /// Video rows, best first. One row per (resolution, fps, codec).
    func videoOptions(trackID: String?) -> [VideoOption] {
        let audio = bestAudio(trackID: trackID)
        var bestPerKey: [String: MediaStream] = [:]
        for v in videoStreams {
            let key = "\(v.height ?? 0)-\(v.fps ?? 0)-\(v.videoCodec.rawValue)"
            if let existing = bestPerKey[key] {
                if (v.bitrate ?? 0) > (existing.bitrate ?? 0) { bestPerKey[key] = v }
            } else {
                bestPerKey[key] = v
            }
        }
        let rows = bestPerKey.values.map { v -> VideoOption in
            let size: Int64?
            if let vs = v.estimatedSize(durationSeconds: durationSeconds) {
                size = vs + (audio?.estimatedSize(durationSeconds: durationSeconds) ?? 0)
            } else {
                size = nil
            }
            return VideoOption(video: v, audio: audio, estimatedSize: size)
        }
        return rows.sorted { a, b in
            if a.height != b.height { return a.height > b.height }
            if a.fps != b.fps { return a.fps > b.fps }
            return a.codec.qualityRank > b.codec.qualityRank
        }
    }

    /// The "best quality" button. `allowAV1` = device can decode AV1 (or user forced it).
    func best(trackID: String?, allowAV1: Bool) -> VideoOption? {
        let rows = videoOptions(trackID: trackID)
        if allowAV1 { return rows.first }
        return rows.first(where: { $0.codec.isUniversallyCompatible }) ?? rows.first
    }
}
