import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum DownloadError: LocalizedError {
    case http(Int)
    case cannotCreateFile
    case incomplete

    var errorDescription: String? {
        switch self {
        case .http(403):
            return "יוטיוב חסם את קישור ההורדה (HTTP 403). נסה שוב – הקישור יחודש אוטומטית."
        case .http(let code):
            return "שגיאת שרת HTTP \(code)"
        case .cannotCreateFile:
            return "לא ניתן ליצור קובץ במכשיר (אין מקום?)"
        case .incomplete:
            return "ההורדה לא הושלמה"
        }
    }
}

/// Downloads one googlevideo stream as many ~10 MB pieces in parallel.
/// YouTube throttles long single requests; pieces requested with the `range=` query parameter
/// (what yt-dlp does) download at full speed. Each piece is written straight to its offset in
/// the destination file and retried from where it stopped if the connection drops.
final class ChunkedDownloader: NSObject, URLSessionDataDelegate {
    private struct Part {
        let start: Int64
        let end: Int64?          // inclusive; nil = until EOF (size unknown)
        var written: Int64 = 0
        var attempts = 0
        var isComplete: Bool { end.map { start + written > $0 } ?? false }
    }

    let url: URL
    let destination: URL
    let expectedSize: Int64?
    let userAgent: String?
    let chunkSize: Int64
    let maxConcurrent: Int
    let maxRetries = 6

    /// (bytes written, total bytes if known). Called on a background queue, throttled.
    var onProgress: ((Int64, Int64?) -> Void)?

    private let queue: OperationQueue
    private var session: URLSession?
    private var handle: FileHandle?
    private var parts: [Part] = []
    private var pending: [Int] = []
    private var active: [Int: Int] = [:]          // task id -> part index
    private var statusCodes: [Int: Int] = [:]     // task id -> HTTP status
    private var waitingRetry = Set<Int>()         // parts sleeping before a retry
    private var totalWritten: Int64 = 0
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false
    private var lastProgress = Date.distantPast

    init(url: URL, destination: URL, expectedSize: Int64?, userAgent: String?,
         chunkSize: Int64 = 10 << 20, maxConcurrent: Int = 4) {
        self.url = url
        self.destination = destination
        self.expectedSize = (expectedSize ?? 0) > 0 ? expectedSize : nil
        self.userAgent = userAgent
        self.chunkSize = max(1 << 20, chunkSize)
        self.maxConcurrent = max(1, min(16, maxConcurrent))
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "tubegrab.downloader"
        super.init()
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                queue.addOperation { [self] in
                    continuation = cont
                    if finished {
                        // Cancelled before we started.
                        continuation = nil
                        cont.resume(throwing: CancellationError())
                        return
                    }
                    begin()
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        queue.addOperation { [self] in finish(CancellationError()) }
    }

    // MARK: - Scheduling (all on `queue`)

    private func begin() {
        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil),
              let h = FileHandle(forWritingAtPath: destination.path) else {
            finish(DownloadError.cannotCreateFile)
            return
        }
        handle = h

        if let size = expectedSize {
            var s: Int64 = 0
            while s < size {
                let e = min(s + chunkSize, size) - 1
                parts.append(Part(start: s, end: e))
                s = e + 1
            }
        } else {
            parts.append(Part(start: 0, end: nil))
        }
        pending = Array(parts.indices)

        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = maxConcurrent
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60 * 60 * 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
        pump()
    }

    private func pump() {
        guard !finished else { return }
        while active.count < maxConcurrent, !pending.isEmpty {
            startPart(pending.removeFirst())
        }
        if active.isEmpty && pending.isEmpty && waitingRetry.isEmpty {
            if let size = expectedSize, totalWritten < size {
                finish(DownloadError.incomplete)
            } else {
                finish(nil)
            }
        }
    }

    private func startPart(_ index: Int) {
        guard let session else { return }
        let p = parts[index]
        let from = p.start + p.written
        var request: URLRequest
        if let end = p.end {
            let sep = url.absoluteString.contains("?") ? "&" : "?"
            guard let u = URL(string: url.absoluteString + sep + "range=\(from)-\(end)") else {
                finish(DownloadError.http(0)); return
            }
            request = URLRequest(url: u)
        } else {
            request = URLRequest(url: url)
            if from > 0 { request.setValue("bytes=\(from)-", forHTTPHeaderField: "Range") }
        }
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        if let ua = userAgent { request.setValue(ua, forHTTPHeaderField: "User-Agent") }
        let task = session.dataTask(with: request)
        active[task.taskIdentifier] = index
        task.resume()
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        if let h = handle {
            try? h.synchronize()
            try? h.close()
            handle = nil
        }
        if error == nil {
            session?.finishTasksAndInvalidate()
        } else {
            session?.invalidateAndCancel()
        }
        session = nil
        reportProgress(force: true)
        if let cont = continuation {
            continuation = nil
            if let error { cont.resume(throwing: error) } else { cont.resume() }
        }
    }

    private func reportProgress(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastProgress) > 0.15 else { return }
        lastProgress = now
        onProgress?(totalWritten, expectedSize)
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        statusCodes[dataTask.taskIdentifier] = code
        completionHandler((200...299).contains(code) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished, let index = active[dataTask.taskIdentifier], let handle else { return }
        var p = parts[index]
        let offset = p.start + p.written
        var chunk = data
        if let end = p.end {
            let remaining = end - offset + 1
            if remaining <= 0 { return }
            if Int64(chunk.count) > remaining { chunk = chunk.prefix(Int(remaining)) }
        }
        do {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: chunk)
        } catch {
            finish(error)
            return
        }
        p.written += Int64(chunk.count)
        parts[index] = p
        totalWritten += Int64(chunk.count)
        reportProgress()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let index = active.removeValue(forKey: task.taskIdentifier) else { return }
        let code = statusCodes.removeValue(forKey: task.taskIdentifier) ?? 0
        guard !finished else { return }

        var p = parts[index]
        let httpOK = (200...299).contains(code)
        let done = p.end == nil ? (error == nil && httpOK) : p.isComplete
        if done {
            pump()
            return
        }

        p.attempts += (code == 403 || code == 410) ? 2 : 1
        parts[index] = p
        if p.attempts > maxRetries {
            finish(code >= 400 ? DownloadError.http(code) : (error ?? DownloadError.incomplete))
            return
        }
        let why = error?.localizedDescription ?? (code >= 300 ? "HTTP \(code)" : "short read")
        AppLog.log("piece \(index) retry #\(p.attempts): \(why)")
        let delay = min(8.0, 0.7 * Double(p.attempts * p.attempts))
        waitingRetry.insert(index)
        pump()   // keep the other connections busy meanwhile
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.queue.addOperation {
                self.waitingRetry.remove(index)
                guard !self.finished else { return }
                self.pending.insert(index, at: 0)
                self.pump()
            }
        }
    }
}
