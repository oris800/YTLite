import Foundation

enum VideoIDParser {
    private static let idPattern = "[A-Za-z0-9_-]{11}"

    /// Extracts the 11-character YouTube video ID from any common URL form or a bare ID.
    /// Supports watch?v=, youtu.be/, /shorts/, /live/, /embed/, /v/, music.youtube.com,
    /// m.youtube.com, youtube-nocookie.com and tubegrab:// deep links.
    static func videoID(from rawInput: String) -> String? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }

        if input.range(of: "^\(idPattern)$", options: .regularExpression) != nil {
            return input
        }

        // Find the first URL inside arbitrary shared text ("Check this out https://youtu.be/...").
        let candidates = extractURLs(from: input)
        for candidate in candidates {
            if let id = videoID(fromURLString: candidate) { return id }
        }
        return nil
    }

    private static func extractURLs(from text: String) -> [String] {
        var results: [String] = []
        if let re = try? NSRegularExpression(pattern: "(?:https?|tubegrab)://[^\\s<>\"']+|(?:www\\.|m\\.|music\\.)?(?:youtube\\.com|youtu\\.be)/[^\\s<>\"']+",
                                             options: [.caseInsensitive]) {
            let ns = text as NSString
            for match in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                results.append(ns.substring(with: match.range))
            }
        }
        results.append(text)
        return results
    }

    private static func videoID(fromURLString string: String) -> String? {
        var s = string
        if !s.contains("://") { s = "https://" + s }
        guard let comps = URLComponents(string: s) else { return regexFallback(string) }

        // tubegrab://add?url=<encoded youtube url>
        if comps.scheme == "tubegrab" {
            if let inner = comps.queryItems?.first(where: { $0.name == "url" || $0.name == "u" })?.value {
                return videoID(from: inner)
            }
            if let v = comps.queryItems?.first(where: { $0.name == "v" || $0.name == "id" })?.value, isValid(v) {
                return v
            }
            let rest = s.replacingOccurrences(of: "tubegrab://", with: "")
            return rest == s ? nil : videoID(from: rest)
        }

        let host = (comps.host ?? "").lowercased()
        let path = comps.path

        if host.hasSuffix("youtu.be") {
            let first = path.split(separator: "/").first.map(String.init) ?? ""
            return isValid(first) ? first : nil
        }

        if host.contains("youtube.com") || host.contains("youtube-nocookie.com") {
            if let v = comps.queryItems?.first(where: { $0.name == "v" })?.value, isValid(v) {
                return v
            }
            let parts = path.split(separator: "/").map(String.init)
            if parts.count >= 2, ["shorts", "live", "embed", "v", "e", "watch"].contains(parts[0]), isValid(parts[1]) {
                return parts[1]
            }
            // Attribution links: /attribution_link?u=/watch%3Fv%3D...
            if let u = comps.queryItems?.first(where: { $0.name == "u" })?.value {
                return videoID(from: "https://www.youtube.com" + u)
            }
        }
        return regexFallback(string)
    }

    private static func regexFallback(_ s: String) -> String? {
        let patterns = [
            "(?:v=|/shorts/|/live/|/embed/|youtu\\.be/)(\(idPattern))",
        ]
        for p in patterns {
            if let r = s.range(of: p, options: .regularExpression) {
                let match = String(s[r])
                if let idRange = match.range(of: idPattern + "$", options: .regularExpression) {
                    return String(match[idRange])
                }
            }
        }
        return nil
    }

    private static func isValid(_ s: String) -> Bool {
        s.range(of: "^\(idPattern)$", options: .regularExpression) != nil
    }
}
