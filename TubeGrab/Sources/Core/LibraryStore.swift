import Foundation
import Combine
import Photos
import UIKit

struct LibraryEntry: Identifiable, Hashable {
    let url: URL
    let name: String
    let size: Int64
    let date: Date
    let isAudio: Bool
    let thumbnailURL: URL?
    var id: URL { url }
}

/// Finished files live in Documents/Downloads, which the Files app shows under
/// "On My iPad › TubeGrab" (UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace).
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var entries: [LibraryEntry] = []

    static var downloadsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var thumbnailsDirectory: URL {
        let dir = downloadsDirectory.appendingPathComponent(".thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func thumbnailURL(for file: URL) -> URL {
        thumbnailsDirectory.appendingPathComponent(file.lastPathComponent + ".jpg")
    }

    private init() { reload() }

    func reload() {
        let fm = FileManager.default
        let dir = Self.downloadsDirectory
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let media = ["mp4", "m4a", "mov", "m4v", "webm", "mp3"]
        var list: [LibraryEntry] = []
        for f in files where media.contains(f.pathExtension.lowercased()) {
            let v = try? f.resourceValues(forKeys: Set(keys))
            guard v?.isRegularFile ?? true else { continue }
            let thumb = Self.thumbnailURL(for: f)
            list.append(LibraryEntry(
                url: f,
                name: f.deletingPathExtension().lastPathComponent,
                size: Int64(v?.fileSize ?? 0),
                date: v?.contentModificationDate ?? .distantPast,
                isAudio: ["m4a", "mp3"].contains(f.pathExtension.lowercased()),
                thumbnailURL: fm.fileExists(atPath: thumb.path) ? thumb : nil))
        }
        entries = list.sorted { $0.date > $1.date }
    }

    var totalSize: Int64 { entries.reduce(0) { $0 + $1.size } }

    func delete(_ entry: LibraryEntry) {
        try? FileManager.default.removeItem(at: entry.url)
        if let t = entry.thumbnailURL { try? FileManager.default.removeItem(at: t) }
        reload()
    }

    /// A unique, filesystem-safe destination for a title.
    static func destination(title: String, suffix: String, ext: String) -> URL {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t").union(.controlCharacters)
        var clean = title.components(separatedBy: bad).joined(separator: " ")
        clean = clean.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix(".") { clean = "_" + clean }
        if clean.isEmpty { clean = "video" }
        if clean.count > 120 { clean = String(clean.prefix(120)) }
        let base = suffix.isEmpty ? clean : "\(clean) [\(suffix)]"
        let dir = downloadsDirectory
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) (\(n))").appendingPathExtension(ext)
            n += 1
        }
        return url
    }
}

enum PhotoSaver {
    static func saveVideo(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "TubeGrab", code: 1, userInfo: [NSLocalizedDescriptionKey: "אין הרשאה לשמור בתמונות. אפשר בהגדרות iPad › פרטיות › תמונות."])
        }
        guard UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) else {
            throw NSError(domain: "TubeGrab", code: 2, userInfo: [NSLocalizedDescriptionKey: "אפליקציית התמונות לא תומכת בקידוד של הקובץ הזה (כנראה AV1). הקובץ שמור באפליקציה ובאפליקציית קבצים."])
        }
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.shouldMoveFile = false
            req.addResource(with: .video, fileURL: url, options: opts)
        }
    }
}
