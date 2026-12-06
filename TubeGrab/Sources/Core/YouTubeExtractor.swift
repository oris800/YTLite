import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ExtractionError: LocalizedError {
    case invalidURL
    case network(String)
    case live
    case botCheck(String)
    case unplayable(String)
    case noStreams(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "לא זוהה קישור יוטיוב תקין."
        case .network(let s):
            return "שגיאת רשת: \(s)"
        case .live:
            return "שידור חי שעדיין רץ לא נתמך. נסה שוב אחרי שהשידור יסתיים."
        case .botCheck(let s):
            return "יוטיוב חסם את הבקשה (\"אמת שאתה לא בוט\"). נסה לעבור בין Wi-Fi לסלולרי, לכבות VPN, או לעדכן את קובץ הלקוחות בהגדרות.\n\(s)"
        case .unplayable(let s):
            return "הסרטון לא זמין להורדה: \(s)"
        case .noStreams(let s):
            return "לא נמצאו קישורי הורדה ישירים. ייתכן שיוטיוב שינה משהו – עדכן את קובץ הלקוחות בהגדרות.\n\(s)"
        }
    }
}

/// Fetches stream URLs from YouTube's InnerTube /player API using clients that return
/// direct (non-ciphered) URLs, so no JavaScript player or PO token is needed.
final class YouTubeExtractor {
    static let shared = YouTubeExtractor()

    private let session: URLSession
    private let visitorKey = "tg.visitorData"
    private let visitorDateKey = "tg.visitorData.date"

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.httpAdditionalHeaders = ["Accept-Language": "en-US,en;q=0.9"]
        session = URLSession(configuration: cfg)
        Self.installConsentCookies()
    }

    /// Skips the EU consent interstitial (same trick yt-dlp uses).
    private static func installConsentCookies() {
        let props: [[HTTPCookiePropertyKey: Any]] = [
            [.domain: ".youtube.com", .path: "/", .name: "SOCS", .value: "CAI", .secure: "TRUE",
             .expires: Date().addingTimeInterval(3600 * 24 * 365)],
            [.domain: ".youtube.com", .path: "/", .name: "PREF", .value: "hl=en&tz=UTC",
             .expires: Date().addingTimeInterval(3600 * 24 * 365)],
        ]
        for p in props {
            if let c = HTTPCookie(properties: p) { HTTPCookieStorage.shared.setCookie(c) }
        }
    }

    func extract(videoID: String, clientOrder: [String] = []) async throws -> VideoInfo {
        let clients = InnerTubeConfigStore.shared.orderedClients(overrideOrder: clientOrder)
        guard !clients.isEmpty else { throw ExtractionError.noStreams("אין לקוחות מוגדרים") }

        let visitor = await visitorData()
        AppLog.log("Extract \(videoID) with clients: \(clients.map { $0.0 }.joined(separator: ", ")) visitor=\(visitor != nil)")

        // Ask every client at once; merge their formats in priority order.
        var responses: [(Int, String, InnerTubeClient, Result<[String: Any], Error>)] = []
        await withTaskGroup(of: (Int, String, InnerTubeClient, Result<[String: Any], Error>).self) { group in
            for (index, entry) in clients.enumerated() {
                group.addTask {
                    do {
                        let pr = try await self.player(videoID: videoID, client: entry.1, visitor: visitor)
                        return (index, entry.0, entry.1, .success(pr))
                    } catch {
                        return (index, entry.0, entry.1, .failure(error))
                    }
                }
            }
            for await r in group { responses.append(r) }
        }
        responses.sort { $0.0 < $1.0 }

        var streams: [MediaStream] = []
        var seen = Set<String>()
        var details: PlayerResponseParser.Details?
        var reasons: [String] = []
        var usedClients: [String] = []
        var captions: [CaptionTrack] = []
        var sawBotCheck = false
        var sawLive = false

        for (_, key, client, result) in responses {
            switch result {
            case .failure(let error):
                reasons.append("\(key): \(error.localizedDescription)")
                AppLog.log("\(key) failed: \(error.localizedDescription)")
            case .success(let pr):
                let play = PlayerResponseParser.playability(pr)
                if let ctx = pr["responseContext"] as? [String: Any], let v = ctx["visitorData"] as? String {
                    storeVisitor(v)
                }
                if details == nil { details = PlayerResponseParser.details(pr, videoID: videoID) }
                guard play.status == "OK" else {
                    let reason = play.reason ?? ""
                    reasons.append("\(key): \(play.status) \(reason)")
                    AppLog.log("\(key) status=\(play.status) reason=\(reason)")
                    if reason.localizedCaseInsensitiveContains("bot") || reason.localizedCaseInsensitiveContains("sign in to confirm") {
                        sawBotCheck = true
                    }
                    continue
                }
                if let d = PlayerResponseParser.details(pr, videoID: videoID), d.isLive { sawLive = true }
                mergeCaptions(PlayerResponseParser.captionTracks(pr, clientKey: key), into: &captions)
                let found = PlayerResponseParser.streams(pr, clientKey: key, userAgent: client.userAgent)
                let missing = PlayerResponseParser.formatsWithoutURL(pr)
                AppLog.log("\(key): \(found.count) direct streams, \(missing) without URL")
                if found.isEmpty {
                    reasons.append("\(key): אין קישורים ישירים (\(missing) פורמטים מוצפנים/SABR)")
                    continue
                }
                usedClients.append(key)
                for s in found where !seen.contains(s.id) {
                    seen.insert(s.id)
                    streams.append(s)
                }
            }
        }

        let summary = reasons.joined(separator: "\n")
        if streams.isEmpty {
            if sawLive { throw ExtractionError.live }
            if sawBotCheck { throw ExtractionError.botCheck(summary) }
            if !reasons.isEmpty, reasons.allSatisfy({ $0.contains("UNPLAYABLE") || $0.contains("LOGIN_REQUIRED") || $0.contains("ERROR") }) {
                throw ExtractionError.unplayable(summary)
            }
            throw ExtractionError.noStreams(summary)
        }

        if !captions.contains(where: { !$0.requiresPOToken }) {
            await fetchFallbackCaptions(videoID: videoID, visitor: visitor, into: &captions)
        }
        AppLog.log("captions: \(captions.filter { !$0.requiresPOToken }.map { $0.vssId }.joined(separator: " "))")

        let d = details
        var info = VideoInfo(
            id: videoID,
            title: d?.title ?? videoID,
            author: d?.author ?? "",
            durationSeconds: d?.lengthSeconds ?? Int((streams.compactMap { $0.approxDurationMs }.max() ?? 0) / 1000),
            thumbnailURL: d?.thumbnailURL ?? URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"),
            isLive: d?.isLive ?? false,
            streams: streams,
            clientsUsed: usedClients)
        info.captions = captions
        return info
    }

    // MARK: - Captions

    /// Keeps one entry per track, preferring a copy that does not need a PO token.
    private func mergeCaptions(_ new: [CaptionTrack], into list: inout [CaptionTrack]) {
        for t in new {
            if let i = list.firstIndex(where: { $0.id == t.id }) {
                if list[i].requiresPOToken && !t.requiresPOToken { list[i] = t }
            } else {
                list.append(t)
            }
        }
    }

    /// Asks extra clients (config `captionOrder`, default: tv) only for their caption list,
    /// for when the download clients returned none that are usable.
    private func fetchFallbackCaptions(videoID: String, visitor: String?, into list: inout [CaptionTrack]) async {
        let cfg = InnerTubeConfigStore.shared.config
        for key in cfg.captionOrder ?? ["tv"] {
            guard let client = cfg.clients[key] else { continue }
            do {
                let pr = try await player(videoID: videoID, client: client, visitor: visitor)
                let tracks = PlayerResponseParser.captionTracks(pr, clientKey: key)
                AppLog.log("caption fallback \(key): \(tracks.count) tracks")
                mergeCaptions(tracks, into: &list)
                if list.contains(where: { !$0.requiresPOToken }) { return }
            } catch {
                AppLog.log("caption fallback \(key) failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - InnerTube

    private func player(videoID: String, client: InnerTubeClient, visitor: String?) async throws -> [String: Any] {
        let host = client.host ?? "www.youtube.com"
        guard let url = URL(string: "https://\(host)/youtubei/v1/player?prettyPrint=false") else {
            throw ExtractionError.invalidURL
        }

        var clientContext: [String: Any] = [
            "clientName": client.clientName,
            "clientVersion": client.clientVersion,
            "hl": "en",
            "timeZone": "UTC",
            "utcOffsetMinutes": 0,
        ]
        if let v = client.userAgent { clientContext["userAgent"] = v }
        if let v = client.deviceMake { clientContext["deviceMake"] = v }
        if let v = client.deviceModel { clientContext["deviceModel"] = v }
        if let v = client.osName { clientContext["osName"] = v }
        if let v = client.osVersion { clientContext["osVersion"] = v }
        if let v = client.androidSdkVersion { clientContext["androidSdkVersion"] = v }
        if let visitor { clientContext["visitorData"] = visitor }

        var body: [String: Any] = [
            "context": ["client": clientContext],
            "videoId": videoID,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        if let p = client.playerParams { body["params"] = p }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://\(host)", forHTTPHeaderField: "Origin")
        request.setValue(String(client.clientNameId), forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let ua = client.userAgent { request.setValue(ua, forHTTPHeaderField: "User-Agent") }
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ExtractionError.network("no response") }
        guard http.statusCode == 200 else {
            if http.statusCode == 429 {
                throw ExtractionError.botCheck("HTTP 429 Too Many Requests")
            }
            throw ExtractionError.network("HTTP \(http.statusCode)")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtractionError.network("invalid JSON")
        }
        return json
    }

    // MARK: - Visitor data

    private func storeVisitor(_ v: String) {
        let d = UserDefaults.standard
        if d.string(forKey: visitorKey) != v {
            d.set(v, forKey: visitorKey)
            d.set(Date(), forKey: visitorDateKey)
        }
    }

    func resetVisitorData() {
        UserDefaults.standard.removeObject(forKey: visitorKey)
        UserDefaults.standard.removeObject(forKey: visitorDateKey)
    }

    /// A visitor ID makes requests look like a normal session. Cached for 6 hours.
    private func visitorData() async -> String? {
        let d = UserDefaults.standard
        if let v = d.string(forKey: visitorKey),
           let date = d.object(forKey: visitorDateKey) as? Date,
           Date().timeIntervalSince(date) < 6 * 3600 {
            return v
        }
        guard let url = URL(string: "https://www.youtube.com/?hl=en&persist_hl=1") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (iPad; CPU OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        do {
            let (data, _) = try await session.data(for: request)
            let html = String(decoding: data, as: UTF8.self)
            for pattern in ["\"VISITOR_DATA\":\"([^\"]+)\"", "\"visitorData\":\"([^\"]+)\""] {
                if let v = firstMatch(pattern, in: html) {
                    storeVisitor(v)
                    return v
                }
            }
            AppLog.log("visitorData not found in homepage")
        } catch {
            AppLog.log("visitorData fetch failed: \(error.localizedDescription)")
        }
        return nil
    }

    private func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else {
            return nil
        }
        return ns.substring(with: m.range(at: 1))
    }
}
