import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TranscriptFormat: String, CaseIterable {
    case srt, txt
}

/// Downloads a caption track from YouTube's timedtext endpoint and saves it as SRT and/or TXT.
enum TranscriptFetcher {
    private static let userAgent =
        "Mozilla/5.0 (iPad; CPU OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"

    static func cues(for option: TranscriptOption) async throws -> [Cue] {
        var lastError: Error = TranscriptError.empty
        // json3 first; srv3 (XML) as a second chance if YouTube returns something odd.
        for format in ["json3", "srv3"] {
            guard let url = TranscriptCatalog.downloadURL(for: option, format: format) else { continue }
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
            request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    lastError = code == 429 ? ExtractionError.botCheck("HTTP 429 (timedtext)") : DownloadError.http(code)
                    AppLog.log("transcript \(option.fileTag) \(format): HTTP \(code)")
                    continue
                }
                let cues = try TranscriptConverter.parse(data)
                AppLog.log("transcript \(option.fileTag) \(format): \(cues.count) cues")
                return cues
            } catch {
                lastError = error
                AppLog.log("transcript \(option.fileTag) \(format) failed: \(error.localizedDescription)")
            }
        }
        throw lastError
    }

    /// Writes the requested formats next to the videos (Documents/Downloads). Returns the files written.
    @discardableResult
    static func save(_ cues: [Cue], title: String, option: TranscriptOption,
                     formats: [TranscriptFormat], in directory: URL) throws -> [URL] {
        var written: [URL] = []
        for format in formats {
            let url = uniqueURL(directory: directory, title: title, tag: option.fileTag, ext: format.rawValue)
            var data = Data()
            switch format {
            case .srt:
                data.append(contentsOf: [0xEF, 0xBB, 0xBF])   // UTF-8 BOM for TVs / Windows players
                data.append(Data(TranscriptConverter.srt(cues).utf8))
            case .txt:
                data.append(Data(TranscriptConverter.plainText(cues).utf8))
            }
            try data.write(to: url, options: .atomic)
            written.append(url)
        }
        return written
    }

    private static func uniqueURL(directory: URL, title: String, tag: String, ext: String) -> URL {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t").union(.controlCharacters)
        var clean = title.components(separatedBy: bad).joined(separator: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix(".") { clean = "_" + clean }
        if clean.isEmpty { clean = "transcript" }
        if clean.count > 120 { clean = String(clean.prefix(120)) }
        let base = "\(clean) [\(tag)]"
        var url = directory.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return url
    }
}
