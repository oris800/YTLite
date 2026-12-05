import Foundation
import Combine
import CoreMedia
import VideoToolbox

enum CodecPreference: String, CaseIterable, Identifiable {
    case auto, compatibility, maxQuality
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "אוטומטי (לפי המכשיר)"
        case .compatibility: return "תאימות מקסימלית (H.264)"
        case .maxQuality: return "איכות מקסימלית (AV1 עד 4K/8K)"
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    static let defaultConfigURL = "https://raw.githubusercontent.com/oris800/YTLite/main/TubeGrab/Resources/clients.json"

    private let d = UserDefaults.standard

    @Published var codecPreference: CodecPreference { didSet { d.set(codecPreference.rawValue, forKey: "codecPreference") } }
    @Published var connections: Int { didSet { d.set(connections, forKey: "connections") } }
    @Published var chunkMB: Int { didSet { d.set(chunkMB, forKey: "chunkMB") } }
    @Published var maxSimultaneous: Int { didSet { d.set(maxSimultaneous, forKey: "maxSimultaneous") } }
    @Published var autoSaveToPhotos: Bool { didSet { d.set(autoSaveToPhotos, forKey: "autoSaveToPhotos") } }
    @Published var keepAliveInBackground: Bool { didSet { d.set(keepAliveInBackground, forKey: "keepAliveInBackground") } }
    @Published var keepScreenOn: Bool { didSet { d.set(keepScreenOn, forKey: "keepScreenOn") } }
    @Published var clientOrder: String { didSet { d.set(clientOrder, forKey: "clientOrder") } }
    @Published var configURL: String { didSet { d.set(configURL, forKey: "configURL") } }
    @Published var autoUpdateConfig: Bool { didSet { d.set(autoUpdateConfig, forKey: "autoUpdateConfig") } }

    private init() {
        codecPreference = CodecPreference(rawValue: d.string(forKey: "codecPreference") ?? "") ?? .auto
        connections = d.object(forKey: "connections") as? Int ?? 4
        chunkMB = d.object(forKey: "chunkMB") as? Int ?? 10
        maxSimultaneous = d.object(forKey: "maxSimultaneous") as? Int ?? 2
        autoSaveToPhotos = d.object(forKey: "autoSaveToPhotos") as? Bool ?? false
        keepAliveInBackground = d.object(forKey: "keepAliveInBackground") as? Bool ?? true
        keepScreenOn = d.object(forKey: "keepScreenOn") as? Bool ?? true
        clientOrder = d.string(forKey: "clientOrder") ?? ""
        configURL = d.string(forKey: "configURL") ?? AppSettings.defaultConfigURL
        autoUpdateConfig = d.object(forKey: "autoUpdateConfig") as? Bool ?? true
    }

    var clientOrderList: [String] {
        clientOrder.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { !$0.isEmpty }
    }

    /// Whether the "best" choice may pick AV1.
    var allowAV1ForBest: Bool {
        switch codecPreference {
        case .auto: return DeviceCapabilities.av1HardwareDecode
        case .compatibility: return false
        case .maxQuality: return true
        }
    }

    // MARK: Remote client config

    func refreshConfigIfNeeded(force: Bool = false) async -> String {
        guard force || autoUpdateConfig else { return "עדכון אוטומטי כבוי" }
        let last = d.object(forKey: "configFetchedAt") as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) > 12 * 3600 else { return "עודכן לאחרונה לפני פחות מ-12 שעות" }
        guard let url = URL(string: configURL.trimmingCharacters(in: .whitespaces)) else { return "כתובת לא תקינה" }
        do {
            let cfg = try await InnerTubeConfigStore.shared.refresh(from: url)
            d.set(Date(), forKey: "configFetchedAt")
            AppLog.log("client config updated (\(cfg.updated ?? "?")), order: \(cfg.order.joined(separator: ","))")
            return "עודכן ✓ (\(cfg.updated ?? "ללא תאריך"))"
        } catch {
            AppLog.log("client config update failed: \(error.localizedDescription)")
            return "העדכון נכשל: \(error.localizedDescription)"
        }
    }
}

enum DeviceCapabilities {
    /// 'av01' – hardware AV1 decode exists on A17 Pro / M3 and newer.
    static let av1HardwareDecode: Bool = VTIsHardwareDecodeSupported(CMVideoCodecType(0x6176_3031))
}
