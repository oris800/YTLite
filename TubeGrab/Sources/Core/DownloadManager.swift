import Foundation
import Combine
import UIKit

@MainActor
final class DownloadItem: ObservableObject, Identifiable {
    enum State: Equatable {
        case queued, preparing, downloading, merging, finished, failed(String), cancelled

        var isActive: Bool { self == .preparing || self == .downloading || self == .merging }
    }

    let id = UUID()
    let request: DownloadRequest
    fileprivate(set) var cachedInfo: VideoInfo?
    fileprivate(set) var cachedAt: Date

    @Published var state: State = .queued
    @Published var progress: Double = 0
    @Published var bytesDone: Int64 = 0
    @Published var bytesTotal: Int64?
    @Published var speed: Double = 0
    @Published var outputURL: URL?
    @Published var note: String?

    fileprivate var task: Task<Void, Never>?
    private var speedSamples: [(Date, Int64)] = []

    init(request: DownloadRequest, info: VideoInfo?) {
        self.request = request
        cachedInfo = info
        cachedAt = Date()
    }

    fileprivate func update(done: Int64, total: Int64?) {
        bytesDone = done
        bytesTotal = total
        if let total, total > 0 { progress = min(1, Double(done) / Double(total)) }
        let now = Date()
        speedSamples.append((now, done))
        speedSamples.removeAll { now.timeIntervalSince($0.0) > 3 }
        if let first = speedSamples.first, let last = speedSamples.last, last.0 > first.0 {
            speed = Double(last.1 - first.1) / last.0.timeIntervalSince(first.0)
        }
    }

    var statusText: String {
        switch state {
        case .queued: return "ממתין בתור…"
        case .preparing: return "מכין קישורים…"
        case .downloading:
            var s = "\(Int(progress * 100))%"
            if speed > 0 { s += " · \(formatBytes(Int64(speed)))/ש׳" }
            s += " · \(formatBytes(bytesDone)) / \(formatBytes(bytesTotal))"
            if speed > 0, let total = bytesTotal, total > bytesDone {
                let secs = Int(Double(total - bytesDone) / speed)
                s += " · נותרו \(formatDuration(secs))"
            }
            return s
        case .merging: return "מחבר וידאו ואודיו… \(Int(progress * 100))%"
        case .finished: return "הושלם ✓" + (note.map { " · \($0)" } ?? "")
        case .failed(let msg): return "נכשל: \(msg)"
        case .cancelled: return "בוטל"
        }
    }
}

@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var items: [DownloadItem] = []

    private let settings = AppSettings.shared
    private var tmpRoot: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TubeGrab", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var activeCount: Int { items.filter { $0.state.isActive || $0.state == .queued }.count }

    func enqueue(_ request: DownloadRequest, info: VideoInfo?) {
        let item = DownloadItem(request: request, info: info)
        items.insert(item, at: 0)
        AppLog.log("queued \(request.videoID) \(request.label)")
        pump()
    }

    func cancel(_ item: DownloadItem) {
        item.task?.cancel()
        if item.state == .queued { item.state = .cancelled }
        pump()
    }

    func retry(_ item: DownloadItem) {
        guard !item.state.isActive else { return }
        item.cachedInfo = nil   // stream URLs may have expired; fetch fresh ones
        item.state = .queued
        item.progress = 0
        item.speed = 0
        pump()
    }

    func remove(_ item: DownloadItem) {
        item.task?.cancel()
        items.removeAll { $0.id == item.id }
        pump()
    }

    func clearFinished() {
        items.removeAll { item in
            switch item.state {
            case .finished, .cancelled, .failed: return true
            default: return false
            }
        }
    }

    func cleanTemporaryFiles() {
        guard !items.contains(where: { $0.state.isActive }) else { return }
        try? FileManager.default.removeItem(at: tmpRoot)
    }

    private func pump() {
        let running = items.filter { $0.state.isActive }.count
        var slots = max(1, settings.maxSimultaneous) - running
        for item in items.reversed() where item.state == .queued && slots > 0 {
            slots -= 1
            item.state = .preparing
            item.task = Task { [weak self] in
                await self?.run(item)
            }
        }
        let active = items.contains { $0.state.isActive }
        BackgroundKeeper.shared.setActive(active, useAudio: settings.keepAliveInBackground, keepScreenOn: settings.keepScreenOn)
    }

    // MARK: - Pipeline

    private func run(_ item: DownloadItem) async {
        let req = item.request
        let work = tmpRoot.appendingPathComponent(item.id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: work)
            item.task = nil
            pump()
        }

        do {
            item.state = .preparing
            let info = try await freshInfo(for: item)
            let streams = try resolve(req, in: info)

            item.state = .downloading
            let output: URL
            switch req.mode {
            case .merged:
                guard let v = streams.video, let a = streams.audio else { throw DownloadError.incomplete }
                let vFile = work.appendingPathComponent("video.mp4")
                let aFile = work.appendingPathComponent("audio.m4a")
                try await downloadPair(item: item, video: v, videoFile: vFile, audio: a, audioFile: aFile)
                try Task.checkCancellation()

                item.state = .merging
                item.progress = 0
                output = LibraryStore.destination(title: req.title, suffix: req.label, ext: "mp4")
                let method = try await MediaMerger.merge(video: vFile, audio: aFile, output: output, codec: v.videoCodec) { p in
                    Task { @MainActor in item.progress = p }
                }
                if method == .fragments && v.videoCodec == .av1 { item.note = "AV1" }

            case .single:
                guard let s = streams.video ?? streams.audio else { throw DownloadError.incomplete }
                let file = work.appendingPathComponent("single.mp4")
                try await downloadOne(item: item, stream: s, file: file)
                output = LibraryStore.destination(title: req.title, suffix: req.label, ext: "mp4")
                try FileManager.default.moveItem(at: file, to: output)

            case .audioOnly:
                guard let a = streams.audio else { throw DownloadError.incomplete }
                let file = work.appendingPathComponent("audio.m4a")
                try await downloadOne(item: item, stream: a, file: file)
                item.state = .merging
                output = LibraryStore.destination(title: req.title, suffix: req.label, ext: "m4a")
                if !(await MediaMerger.remuxAudio(input: file, output: output)) {
                    try FileManager.default.moveItem(at: file, to: output)
                }
            }

            await saveThumbnail(videoID: req.videoID, fallback: req.thumbnailURL, for: output)
            item.outputURL = output
            item.progress = 1
            item.state = .finished
            AppLog.log("finished \(output.lastPathComponent)")
            LibraryStore.shared.reload()

            if settings.autoSaveToPhotos && req.mode != .audioOnly {
                do {
                    try await PhotoSaver.saveVideo(output)
                    item.note = (item.note.map { $0 + " · " } ?? "") + "נשמר בתמונות"
                } catch {
                    item.note = error.localizedDescription
                }
            }
        } catch is CancellationError {
            item.state = .cancelled
            AppLog.log("cancelled \(req.videoID)")
        } catch {
            if Task.isCancelled {
                item.state = .cancelled
            } else {
                item.state = .failed(error.localizedDescription)
                AppLog.log("failed \(req.videoID): \(error.localizedDescription)")
            }
        }
    }

    private func freshInfo(for item: DownloadItem) async throws -> VideoInfo {
        // googlevideo URLs live ~6h; refresh anything older than 2h.
        if let info = item.cachedInfo, Date().timeIntervalSince(item.cachedAt) < 2 * 3600 {
            return info
        }
        let info = try await YouTubeExtractor.shared.extract(videoID: item.request.videoID,
                                                              clientOrder: settings.clientOrderList)
        item.cachedInfo = info
        item.cachedAt = Date()
        return info
    }

    private func resolve(_ req: DownloadRequest, in info: VideoInfo) throws -> (video: MediaStream?, audio: MediaStream?) {
        func find(_ itag: Int?, trackID: String?) -> MediaStream? {
            guard let itag else { return nil }
            let matches = info.streams.filter { $0.itag == itag }
            if let trackID, let m = matches.first(where: { $0.audioTrackId == trackID && !$0.isDrc }) { return m }
            return matches.first(where: { !$0.isDrc }) ?? matches.first
        }
        let v = find(req.videoItag, trackID: nil)
        var a = find(req.audioItag, trackID: req.audioTrackId)
        if req.audioItag != nil && a == nil {
            a = FormatCatalog(info: info).bestAudio(trackID: req.audioTrackId)
        }
        if req.videoItag != nil && v == nil {
            throw ExtractionError.noStreams("האיכות שנבחרה (itag \(req.videoItag!)) כבר לא זמינה – בחר איכות אחרת.")
        }
        return (v, a)
    }

    private func makeDownloader(_ s: MediaStream, file: URL, connections: Int) -> ChunkedDownloader {
        ChunkedDownloader(url: s.url, destination: file, expectedSize: s.contentLength, userAgent: s.userAgent,
                          chunkSize: Int64(max(1, settings.chunkMB)) << 20, maxConcurrent: connections)
    }

    private func downloadOne(item: DownloadItem, stream: MediaStream, file: URL) async throws {
        let dl = makeDownloader(stream, file: file, connections: settings.connections)
        dl.onProgress = { done, total in
            Task { @MainActor in item.update(done: done, total: total) }
        }
        try await dl.run()
    }

    private func downloadPair(item: DownloadItem, video: MediaStream, videoFile: URL,
                              audio: MediaStream, audioFile: URL) async throws {
        let progress = PairProgress(videoTotal: video.contentLength, audioTotal: audio.contentLength)
        let conns = max(1, settings.connections)
        let vdl = makeDownloader(video, file: videoFile, connections: conns)
        let adl = makeDownloader(audio, file: audioFile, connections: max(1, conns / 2))
        vdl.onProgress = { done, total in
            let (d, t) = progress.set(video: done, total: total)
            Task { @MainActor in item.update(done: d, total: t) }
        }
        adl.onProgress = { done, total in
            let (d, t) = progress.set(audio: done, total: total)
            Task { @MainActor in item.update(done: d, total: t) }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await vdl.run() }
            group.addTask { try await adl.run() }
            do {
                try await group.waitForAll()
            } catch {
                group.cancelAll()
                vdl.cancel()
                adl.cancel()
                throw error
            }
        }
    }

    private func saveThumbnail(videoID: String, fallback: URL?, for file: URL) async {
        // Prefer the 16:9 maxres frame, then whatever the player response offered.
        var candidates: [URL] = []
        if let u = URL(string: "https://i.ytimg.com/vi/\(videoID)/maxresdefault.jpg") { candidates.append(u) }
        if let fallback { candidates.append(fallback) }
        if let u = URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg") { candidates.append(u) }
        for c in candidates {
            guard let (data, resp) = try? await URLSession.shared.data(from: c),
                  (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 2000,
                  let image = UIImage(data: data), let jpg = image.jpegData(compressionQuality: 0.8) else { continue }
            try? jpg.write(to: LibraryStore.thumbnailURL(for: file))
            return
        }
    }
}

/// Thread-safe sum of the two concurrent downloads' progress.
private final class PairProgress {
    private let lock = NSLock()
    private var v: Int64 = 0, a: Int64 = 0
    private var vt: Int64?, at: Int64?

    init(videoTotal: Int64?, audioTotal: Int64?) { vt = videoTotal; at = audioTotal }

    func set(video done: Int64, total: Int64?) -> (Int64, Int64?) {
        lock.lock(); defer { lock.unlock() }
        v = done; if total != nil { vt = total }
        return snapshot()
    }

    func set(audio done: Int64, total: Int64?) -> (Int64, Int64?) {
        lock.lock(); defer { lock.unlock() }
        a = done; if total != nil { at = total }
        return snapshot()
    }

    private func snapshot() -> (Int64, Int64?) {
        let total: Int64? = (vt != nil && at != nil) ? vt! + at! : nil
        return (v + a, total)
    }
}
