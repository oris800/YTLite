import Foundation
import AVFoundation
import UIKit

/// Keeps downloads running while the app is in the background by playing silent audio
/// (mixable, so the user's own music is not interrupted) plus a UIKit background task.
/// Needs UIBackgroundModes = audio (set in Info.plist). Only active while downloads run.
final class BackgroundKeeper: NSObject {
    static let shared = BackgroundKeeper()

    private var player: AVAudioPlayer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var isActive = false

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(interruption(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
    }

    @MainActor
    func setActive(_ active: Bool, useAudio: Bool, keepScreenOn: Bool) {
        UIApplication.shared.isIdleTimerDisabled = active && keepScreenOn
        guard active != isActive else {
            if active && useAudio && player == nil { startAudio() }
            if (!useAudio || !active) && player != nil { stopAudio() }
            return
        }
        isActive = active
        if active {
            beginBackgroundTask()
            if useAudio { startAudio() }
        } else {
            stopAudio()
            endBackgroundTask()
        }
    }

    private func beginBackgroundTask() {
        guard bgTask == .invalid else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "TubeGrabDownloads") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    private func startAudio() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try s.setActive(true)
            let p = try AVAudioPlayer(data: Self.silentWAV())
            p.numberOfLoops = -1
            p.volume = 0
            p.prepareToPlay()
            p.play()
            player = p
            AppLog.log("background keep-alive on")
        } catch {
            AppLog.log("background keep-alive failed: \(error.localizedDescription)")
        }
    }

    private func stopAudio() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        AppLog.log("background keep-alive off")
    }

    @objc private func interruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw),
              type == .ended, let player else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }

    /// One second of 8 kHz mono 16-bit silence.
    private static func silentWAV() -> Data {
        let sampleRate: UInt32 = 8000
        let samples = Int(sampleRate)
        let dataSize = UInt32(samples * 2)
        var d = Data()
        func le32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func le16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); le32(36 + dataSize)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); le32(16); le16(1); le16(1)
        le32(sampleRate); le32(sampleRate * 2); le16(2); le16(16)
        d.append(contentsOf: Array("data".utf8)); le32(dataSize)
        d.append(Data(count: Int(dataSize)))
        return d
    }
}
