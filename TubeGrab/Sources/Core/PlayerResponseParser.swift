import Foundation

/// Turns an InnerTube /player JSON response into `MediaStream`s. Pure (no networking) so it can be unit tested.
enum PlayerResponseParser {
    struct Playability {
        let status: String
        let reason: String?
    }

    struct Details {
        let title: String
        let author: String
        let lengthSeconds: Int
        let isLive: Bool
        let thumbnailURL: URL?
    }

    static func playability(_ pr: [String: Any]) -> Playability {
        let ps = pr["playabilityStatus"] as? [String: Any] ?? [:]
        let status = ps["status"] as? String ?? "UNKNOWN"
        var reason = ps["reason"] as? String
        if reason == nil,
           let err = ps["errorScreen"] as? [String: Any],
           let renderer = err["playerErrorMessageRenderer"] as? [String: Any],
           let r = renderer["reason"] as? [String: Any] {
            reason = text(r)
        }
        if reason == nil, let messages = ps["messages"] as? [String] { reason = messages.joined(separator: " ") }
        return Playability(status: status, reason: reason)
    }

    static func details(_ pr: [String: Any], videoID: String) -> Details? {
        guard let vd = pr["videoDetails"] as? [String: Any] else { return nil }
        let thumbs = (vd["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]] ?? []
        let best = thumbs.max { (int($0["width"]) ?? 0) < (int($1["width"]) ?? 0) }
        var thumbURL = (best?["url"] as? String).flatMap(URL.init(string:))
        if thumbURL == nil { thumbURL = URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg") }
        return Details(
            title: vd["title"] as? String ?? videoID,
            author: vd["author"] as? String ?? "",
            lengthSeconds: int(vd["lengthSeconds"]) ?? 0,
            isLive: (vd["isLive"] as? Bool) ?? false,
            thumbnailURL: thumbURL)
    }

    static func hasStreamingData(_ pr: [String: Any]) -> Bool {
        pr["streamingData"] is [String: Any]
    }

    /// Number of formats that exist but carry no direct URL (ciphered or SABR-only).
    static func formatsWithoutURL(_ pr: [String: Any]) -> Int {
        guard let sd = pr["streamingData"] as? [String: Any] else { return 0 }
        let all = (sd["formats"] as? [[String: Any]] ?? []) + (sd["adaptiveFormats"] as? [[String: Any]] ?? [])
        return all.filter { $0["url"] == nil }.count
    }

    static func streams(_ pr: [String: Any], clientKey: String, userAgent: String?) -> [MediaStream] {
        guard let sd = pr["streamingData"] as? [String: Any] else { return [] }
        let muxed = (sd["formats"] as? [[String: Any]] ?? []).map { ($0, true) }
        let adaptive = (sd["adaptiveFormats"] as? [[String: Any]] ?? []).map { ($0, false) }

        var result: [MediaStream] = []
        for (f, isMuxedList) in muxed + adaptive {
            if f["drmFamilies"] != nil { continue }
            // Ciphered formats need the web player JS; the clients we use return direct URLs.
            guard let urlString = f["url"] as? String, let url = URL(string: urlString) else { continue }
            guard let itag = int(f["itag"]) else { continue }
            if isSuperResolution(urlString) { continue }

            let mime = f["mimeType"] as? String ?? ""
            let (type, container, codecs) = parseMime(mime)

            let kind: StreamKind
            if isMuxedList { kind = .muxed }
            else if type == "audio" { kind = .audioOnly }
            else { kind = .videoOnly }

            let track = f["audioTrack"] as? [String: Any]

            result.append(MediaStream(
                itag: itag,
                url: url,
                mimeType: mime,
                container: container,
                codecs: codecs,
                kind: kind,
                width: int(f["width"]),
                height: int(f["height"]),
                fps: int(f["fps"]),
                bitrate: int(f["bitrate"]),
                averageBitrate: int(f["averageBitrate"]),
                contentLength: int64(f["contentLength"]),
                approxDurationMs: int64(f["approxDurationMs"]),
                qualityLabel: f["qualityLabel"] as? String,
                audioQuality: f["audioQuality"] as? String,
                audioSampleRate: int(f["audioSampleRate"]),
                audioTrackId: track?["id"] as? String,
                audioTrackName: track?["displayName"] as? String,
                isDefaultAudioTrack: (track?["audioIsDefault"] as? Bool) ?? (track == nil),
                isDrc: (f["isDrc"] as? Bool) ?? false,
                client: clientKey,
                userAgent: userAgent))
        }
        return result
    }

    /// Caption tracks (manual and auto-generated) offered by this response.
    static func captionTracks(_ pr: [String: Any], clientKey: String) -> [CaptionTrack] {
        guard let captions = pr["captions"] as? [String: Any],
              let renderer = captions["playerCaptionsTracklistRenderer"] as? [String: Any],
              let tracks = renderer["captionTracks"] as? [[String: Any]] else { return [] }
        var result: [CaptionTrack] = []
        for t in tracks {
            guard let base = t["baseUrl"] as? String,
                  let url = URL(string: base, relativeTo: URL(string: "https://www.youtube.com"))?.absoluteURL else { continue }
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let exp = comps?.queryItems?.filter { $0.name == "exp" }.compactMap { $0.value } ?? []
            let needsPOT = exp.contains { $0.contains("xpe") || $0.contains("xpv") }
            let lang = (t["languageCode"] as? String) ?? comps?.queryItems?.first(where: { $0.name == "lang" })?.value ?? ""
            let nameObj = t["name"] as? [String: Any]
            result.append(CaptionTrack(
                baseURL: url,
                languageCode: lang,
                name: nameObj.flatMap { text($0) } ?? lang,
                vssId: t["vssId"] as? String ?? "",
                isAuto: (t["kind"] as? String) == "asr",
                isTranslatable: (t["isTranslatable"] as? Bool) ?? false,
                requiresPOToken: needsPOT,
                client: clientKey))
        }
        return result
    }

    /// "video/mp4; codecs=\"avc1.640028\"" -> ("video", "mp4", "avc1.640028")
    static func parseMime(_ mime: String) -> (String, String, String) {
        let parts = mime.split(separator: ";", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let typeParts = (parts.first ?? "").split(separator: "/").map(String.init)
        let type = typeParts.first ?? ""
        let container = typeParts.count > 1 ? typeParts[1] : ""
        var codecs = ""
        if parts.count > 1, let r = parts[1].range(of: "codecs=") {
            codecs = String(parts[1][r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        }
        return (type, container, codecs)
    }

    /// AI-upscaled duplicates carry xtags=...sr=1 in the URL.
    static func isSuperResolution(_ url: String) -> Bool {
        guard let comps = URLComponents(string: url),
              let xtags = comps.queryItems?.first(where: { $0.name == "xtags" })?.value else { return false }
        return xtags.components(separatedBy: ":").contains("sr=1")
    }

    static func text(_ obj: [String: Any]) -> String? {
        if let s = obj["simpleText"] as? String { return s }
        if let runs = obj["runs"] as? [[String: Any]] {
            return runs.compactMap { $0["text"] as? String }.joined()
        }
        return nil
    }

    static func int(_ v: Any?) -> Int? {
        switch v {
        case let i as Int: return i
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        case let d as Double: return Int(d)
        default: return nil
        }
    }

    static func int64(_ v: Any?) -> Int64? {
        switch v {
        case let i as Int64: return i
        case let i as Int: return Int64(i)
        case let n as NSNumber: return n.int64Value
        case let s as String: return Int64(s)
        default: return nil
        }
    }
}
