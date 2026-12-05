import Foundation
import AVFoundation

/// Combines the separate video and audio streams into one file without re-encoding.
enum MediaMerger {
    enum Method: String { case avfoundation = "AVFoundation", fragments = "MP4 fragments" }

    /// H.264/HEVC: AVFoundation passthrough first (a classic MP4 that the Photos app accepts),
    /// falling back to the box-level fragment merger. Other codecs (AV1): fragment merger.
    @discardableResult
    static func merge(video: URL, audio: URL, output: URL, codec: VideoCodecFamily,
                      progress: @escaping (Double) -> Void) async throws -> Method {
        try? FileManager.default.removeItem(at: output)

        if codec.isUniversallyCompatible {
            do {
                try await mergeWithAVFoundation(video: video, audio: audio, output: output, progress: progress)
                AppLog.log("merge: AVFoundation OK")
                return .avfoundation
            } catch {
                AppLog.log("merge: AVFoundation failed (\(error.localizedDescription)), using fragment merger")
                try? FileManager.default.removeItem(at: output)
            }
        }

        try await Task.detached(priority: .userInitiated) {
            try MP4FragmentMerger.merge(video: video, audio: audio, output: output, progress: progress)
        }.value
        AppLog.log("merge: fragment merger OK")
        return .fragments
    }

    static func mergeWithAVFoundation(video: URL, audio: URL, output: URL,
                                      progress: @escaping (Double) -> Void) async throws {
        let vAsset = AVURLAsset(url: video)
        let aAsset = AVURLAsset(url: audio)
        guard let vTrack = try await vAsset.loadTracks(withMediaType: .video).first else {
            throw MP4MergeError.invalid("no video track")
        }
        guard let aTrack = try await aAsset.loadTracks(withMediaType: .audio).first else {
            throw MP4MergeError.invalid("no audio track")
        }
        let vDuration = try await vAsset.load(.duration)
        let aDuration = try await aAsset.load(.duration)
        let transform = try await vTrack.load(.preferredTransform)

        let composition = AVMutableComposition()
        guard let cv = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let ca = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MP4MergeError.invalid("composition")
        }
        try cv.insertTimeRange(CMTimeRange(start: .zero, duration: vDuration), of: vTrack, at: .zero)
        cv.preferredTransform = transform
        let audioLength = CMTimeMinimum(aDuration, vDuration.seconds > 0 ? vDuration : aDuration)
        try ca.insertTimeRange(CMTimeRange(start: .zero, duration: audioLength), of: aTrack, at: .zero)

        try await export(asset: composition, to: output, fileType: .mp4, progress: progress)
    }

    /// Rewrites YouTube's fragmented .m4a into a regular one (better seeking/duration everywhere).
    static func remuxAudio(input: URL, output: URL) async -> Bool {
        try? FileManager.default.removeItem(at: output)
        do {
            try await export(asset: AVURLAsset(url: input), to: output, fileType: .m4a, progress: { _ in })
            return true
        } catch {
            AppLog.log("audio remux failed: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: output)
            return false
        }
    }

    private static func export(asset: AVAsset, to output: URL, fileType: AVFileType,
                               progress: @escaping (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw MP4MergeError.invalid("export session unavailable")
        }
        guard session.supportedFileTypes.contains(fileType) else {
            throw MP4MergeError.invalid("export to \(fileType.rawValue) not supported")
        }
        session.outputURL = output
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true

        let ticker = Task {
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        defer { ticker.cancel() }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        guard session.status == .completed else {
            throw session.error ?? MP4MergeError.invalid("export status \(session.status.rawValue)")
        }
        progress(1)
    }
}
