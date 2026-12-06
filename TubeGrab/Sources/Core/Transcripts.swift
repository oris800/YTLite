import Foundation

// MARK: - Which transcripts we offer (Hebrew and English only)

enum TranscriptLanguage: String, CaseIterable, Hashable {
    case hebrew, english

    var title: String { self == .hebrew ? "עברית" : "אנגלית" }
    /// Short tag used in file names.
    var fileTag: String { self == .hebrew ? "he" : "en" }
    /// Code YouTube expects in `tlang` (YouTube still uses the legacy "iw" for Hebrew).
    var translationCode: String { self == .hebrew ? "iw" : "en" }

    static func from(code: String) -> TranscriptLanguage? {
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        switch base {
        case "iw", "he": return .hebrew
        case "en": return .english
        default: return nil
        }
    }
}

struct TranscriptOption: Identifiable, Hashable {
    enum Kind: Int, Hashable { case manual = 0, auto = 1, translated = 2 }

    let language: TranscriptLanguage
    let kind: Kind
    let track: CaptionTrack
    /// `tlang` value when YouTube should machine-translate `track` into `language`.
    let translateTo: String?

    var id: String { "\(language.rawValue)|\(kind.rawValue)|\(track.id)|\(translateTo ?? "")" }

    var title: String {
        switch kind {
        case .manual:
            let variant = track.languageCode.contains("-") ? " (\(track.languageCode))" : ""
            return language.title + variant
        case .auto:
            return "\(language.title) · נוצר אוטומטית"
        case .translated:
            return "\(language.title) · תרגום אוטומטי של יוטיוב"
        }
    }

    var subtitle: String {
        switch kind {
        case .manual: return "כתוביות שהועלו ע\"י היוצר – הכי מדויק"
        case .auto: return "זיהוי דיבור של יוטיוב – ללא פיסוק מלא"
        case .translated: return "מתורגם מ\(track.isAuto ? "תמלול אוטומטי" : "כתוביות") ב-\(track.name)"
        }
    }

    /// Suffix for the saved file name, e.g. "he", "en-auto", "he-translated".
    var fileTag: String {
        switch kind {
        case .manual: return language.fileTag
        case .auto: return language.fileTag + "-auto"
        case .translated: return language.fileTag + "-translated"
        }
    }
}

enum TranscriptCatalog {
    /// Hebrew first, then English. Per language: uploaded captions, then auto-generated; when the
    /// video has neither, a YouTube machine translation from the best translatable track.
    static func options(from tracks: [CaptionTrack]) -> [TranscriptOption] {
        let usable = tracks.filter { !$0.requiresPOToken }
        var result: [TranscriptOption] = []
        for lang in TranscriptLanguage.allCases {
            let native = usable.filter { TranscriptLanguage.from(code: $0.languageCode) == lang }
            var seen = Set<String>()
            let manual = native.filter { !$0.isAuto }.sorted { $0.languageCode.count < $1.languageCode.count }
            for t in manual where seen.insert("m|\(t.languageCode)").inserted {
                result.append(TranscriptOption(language: lang, kind: .manual, track: t, translateTo: nil))
            }
            if let auto = native.first(where: { $0.isAuto }) {
                result.append(TranscriptOption(language: lang, kind: .auto, track: auto, translateTo: nil))
            }
            if native.isEmpty, let source = translationSource(usable, excluding: lang) {
                result.append(TranscriptOption(language: lang, kind: .translated, track: source,
                                               translateTo: lang.translationCode))
            }
        }
        return result
    }

    private static func translationSource(_ tracks: [CaptionTrack], excluding lang: TranscriptLanguage) -> CaptionTrack? {
        let candidates = tracks.filter { $0.isTranslatable && TranscriptLanguage.from(code: $0.languageCode) != lang }
        // Uploaded captions translate better than speech recognition; English sources translate best.
        return candidates.min { a, b in
            func rank(_ t: CaptionTrack) -> Int {
                (t.isAuto ? 2 : 0) + (TranscriptLanguage.from(code: t.languageCode) == .english ? 0 : 1)
            }
            return rank(a) < rank(b)
        }
    }

    /// timedtext URL for an option: JSON3 format, without position data (xosf), translated if needed.
    static func downloadURL(for option: TranscriptOption, format: String = "json3") -> URL? {
        guard var comps = URLComponents(url: option.track.baseURL, resolvingAgainstBaseURL: false) else { return nil }
        var items = (comps.percentEncodedQueryItems ?? []).filter { !["fmt", "xosf", "tlang"].contains($0.name) }
        items.append(URLQueryItem(name: "fmt", value: format))
        if let t = option.translateTo { items.append(URLQueryItem(name: "tlang", value: t)) }
        comps.percentEncodedQueryItems = items
        return comps.url
    }
}

// MARK: - Parsing timedtext and writing SRT / TXT

struct Cue: Equatable {
    var start: Double   // seconds
    var end: Double
    var text: String
}

enum TranscriptError: LocalizedError {
    case empty
    case unreadable

    var errorDescription: String? {
        switch self {
        case .empty: return "יוטיוב החזיר תמלול ריק. ייתכן שהתמלול הזה דורש התחברות או טוקן – נסה אפשרות אחרת."
        case .unreadable: return "לא הצלחתי לקרוא את קובץ התמלול שיוטיוב החזיר."
        }
    }
}

enum TranscriptConverter {
    /// Accepts json3 (preferred), srv3 (`<p t= d=>`) or srv1 (`<text start= dur=>`).
    static func parse(_ data: Data) throws -> [Cue] {
        let trimmed = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TranscriptError.empty }
        var cues: [Cue]
        if trimmed.hasPrefix("{") {
            cues = try parseJSON3(data)
        } else if trimmed.hasPrefix("<") {
            cues = parseXML(String(decoding: data, as: UTF8.self))
        } else {
            throw TranscriptError.unreadable
        }
        cues = normalize(cues)
        guard !cues.isEmpty else { throw TranscriptError.empty }
        return cues
    }

    static func parseJSON3(_ data: Data) throws -> [Cue] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = root["events"] as? [[String: Any]] else { throw TranscriptError.unreadable }
        var cues: [Cue] = []
        for e in events {
            guard let segs = e["segs"] as? [[String: Any]] else { continue }
            let text = segs.compactMap { $0["utf8"] as? String }.joined()
            let start = Double(PlayerResponseParser.int64(e["tStartMs"]) ?? 0) / 1000
            let dur = Double(PlayerResponseParser.int64(e["dDurationMs"]) ?? 0) / 1000
            cues.append(Cue(start: start, end: start + dur, text: text))
        }
        return cues
    }

    static func parseXML(_ xml: String) -> [Cue] {
        var cues: [Cue] = []
        // srv3: <p t="1234" d="2000">text or <s>words</s></p>
        if let re = try? NSRegularExpression(pattern: "<p\\b([^>]*)>(.*?)</p>", options: [.dotMatchesLineSeparators]) {
            let ns = xml as NSString
            for m in re.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
                let attrs = ns.substring(with: m.range(at: 1))
                guard let t = attribute("t", in: attrs).flatMap(Double.init) else { continue }
                let d = attribute("d", in: attrs).flatMap(Double.init) ?? 0
                cues.append(Cue(start: t / 1000, end: (t + d) / 1000, text: xmlText(ns.substring(with: m.range(at: 2)))))
            }
        }
        if !cues.isEmpty { return cues }
        // srv1: <text start="1.23" dur="2.0">text</text>
        if let re = try? NSRegularExpression(pattern: "<text\\b([^>]*)>(.*?)</text>", options: [.dotMatchesLineSeparators]) {
            let ns = xml as NSString
            for m in re.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
                let attrs = ns.substring(with: m.range(at: 1))
                guard let s = attribute("start", in: attrs).flatMap(Double.init) else { continue }
                let d = attribute("dur", in: attrs).flatMap(Double.init) ?? 0
                cues.append(Cue(start: s, end: s + d, text: xmlText(ns.substring(with: m.range(at: 2)))))
            }
        }
        return cues
    }

    /// Cleans text, drops empty cues (json3 uses "\n"-only events to break lines), removes overlaps
    /// (auto-generated captions keep two lines on screen at once) and merges exact repeats.
    static func normalize(_ input: [Cue]) -> [Cue] {
        var cues: [Cue] = input.compactMap { c in
            let lines = c.text
                .replacingOccurrences(of: "\u{200B}", with: "")
                .components(separatedBy: .newlines)
                .map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ") }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { return nil }
            return Cue(start: max(0, c.start), end: max(c.start, c.end), text: lines.joined(separator: "\n"))
        }
        cues.sort { $0.start < $1.start }

        var out: [Cue] = []
        for (i, var c) in cues.enumerated() {
            if i + 1 < cues.count, cues[i + 1].start > c.start, c.end > cues[i + 1].start {
                c.end = cues[i + 1].start
            }
            if c.end - c.start < 0.2 {
                c.end = c.start + (i + 1 < cues.count ? max(0.2, min(2.0, cues[i + 1].start - c.start)) : 2.0)
            }
            if var last = out.last, last.text == c.text, c.start - last.end < 0.05 {
                last.end = max(last.end, c.end)
                out[out.count - 1] = last
                continue
            }
            out.append(c)
        }
        return out
    }

    /// SubRip text. Callers write it as UTF-8 with a BOM so TVs/Windows players show Hebrew correctly.
    static func srt(_ cues: [Cue]) -> String {
        var s = ""
        for (i, c) in cues.enumerated() {
            s += "\(i + 1)\n\(timestamp(c.start)) --> \(timestamp(c.end))\n\(c.text)\n\n"
        }
        return s
    }

    /// Plain text: one paragraph per pause of 2s+ (or ~80 words ending a sentence).
    static func plainText(_ cues: [Cue]) -> String {
        var paragraphs: [String] = []
        var current: [String] = []
        var words = 0
        for (i, c) in cues.enumerated() {
            let line = c.text.replacingOccurrences(of: "\n", with: " ")
            current.append(line)
            words += line.split(separator: " ").count
            let gap = i + 1 < cues.count ? cues[i + 1].start - c.end : .infinity
            let sentenceEnd = line.last.map { ".!?…:\"״".contains($0) } ?? false
            if gap >= 2.0 || (words >= 80 && sentenceEnd) || words >= 160 {
                paragraphs.append(current.joined(separator: " "))
                current = []
                words = 0
            }
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
        return paragraphs.joined(separator: "\n\n") + "\n"
    }

    static func timestamp(_ seconds: Double) -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
    }

    private static func attribute(_ name: String, in attrs: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: "\\b\(name)=\"([^\"]*)\"") else { return nil }
        let ns = attrs as NSString
        guard let m = re.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func xmlText(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        // Entities (srv1 is double-escaped: &amp;#39;)
        for _ in 0..<2 {
            s = s.replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&nbsp;", with: " ")
        }
        if let re = try? NSRegularExpression(pattern: "&#(x?[0-9A-Fa-f]+);") {
            let ns = s as NSString
            var out = ""
            var last = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let code = ns.substring(with: m.range(at: 1))
                let value = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
                if let v = value, let scalar = Unicode.Scalar(v) { out.unicodeScalars.append(scalar) }
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            s = out
        }
        return s
    }
}
