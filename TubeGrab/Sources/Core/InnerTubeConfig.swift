import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One InnerTube client identity (the same fields yt-dlp keeps in INNERTUBE_CLIENTS).
struct InnerTubeClient: Codable, Hashable {
    var clientName: String
    var clientNameId: Int
    var clientVersion: String
    var userAgent: String?
    var deviceMake: String?
    var deviceModel: String?
    var osName: String?
    var osVersion: String?
    var androidSdkVersion: Int?
    var host: String?
    var playerParams: String?
}

struct InnerTubeConfig: Codable {
    var schema: Int?
    var updated: String?
    var notes: String?
    var order: [String]
    /// Clients asked only for captions when the download clients return none (default: ["tv"]).
    var captionOrder: [String]?
    var clients: [String: InnerTubeClient]

    /// Config shipped inside the app bundle (Resources/clients.json), with a hard-coded last resort.
    static func bundled() -> InnerTubeConfig {
        if let url = Bundle.main.url(forResource: "clients", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let cfg = try? JSONDecoder().decode(InnerTubeConfig.self, from: data) {
            return cfg
        }
        return InnerTubeConfig(
            schema: 1, updated: nil, notes: nil,
            order: ["visionos", "ios_producer"],
            captionOrder: ["tv"],
            clients: [
                "visionos": InnerTubeClient(
                    clientName: "VISIONOS", clientNameId: 101, clientVersion: "1.02",
                    userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
                    deviceMake: "Apple", deviceModel: "RealityDevice17,1", osName: "visionOS", osVersion: "26.5.23O471"),
                "ios_producer": InnerTubeClient(
                    clientName: "IOS_PRODUCER", clientNameId: 92, clientVersion: "0.147.945",
                    userAgent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                    deviceMake: "Apple", deviceModel: "iPhone16,2", osName: "iPhone", osVersion: "18.3.2.22D82"),
                "tv": InnerTubeClient(
                    clientName: "TVHTML5", clientNameId: 7, clientVersion: "7.20260707.07.00",
                    userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)"),
            ])
    }
}

/// Holds the active client config: remote (cached on disk) > bundled.
final class InnerTubeConfigStore {
    static let shared = InnerTubeConfigStore()

    private let lock = NSLock()
    private var _config: InnerTubeConfig
    private let cacheURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cacheURL = dir.appendingPathComponent("clients.remote.json")
        if let data = try? Data(contentsOf: cacheURL),
           let cfg = try? JSONDecoder().decode(InnerTubeConfig.self, from: data),
           !cfg.clients.isEmpty {
            _config = cfg
        } else {
            _config = InnerTubeConfig.bundled()
        }
    }

    var config: InnerTubeConfig {
        lock.lock(); defer { lock.unlock() }
        return _config
    }

    var source: String {
        FileManager.default.fileExists(atPath: cacheURL.path) ? "remote" : "bundled"
    }

    /// Clients in the order they should be tried. `overrideOrder` (from Settings) wins when non-empty.
    func orderedClients(overrideOrder: [String]) -> [(String, InnerTubeClient)] {
        let cfg = config
        let order = overrideOrder.isEmpty ? cfg.order : overrideOrder
        return order.compactMap { key in cfg.clients[key].map { (key, $0) } }
    }

    /// Downloads the config from `url`; keeps the previous one if anything is wrong.
    @discardableResult
    func refresh(from url: URL) async throws -> InnerTubeConfig {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ExtractionError.network("config HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
        }
        let cfg = try JSONDecoder().decode(InnerTubeConfig.self, from: data)
        guard !cfg.clients.isEmpty, !cfg.order.isEmpty else {
            throw ExtractionError.network("config is empty")
        }
        try data.write(to: cacheURL, options: .atomic)
        setConfig(cfg)
        return cfg
    }

    private func setConfig(_ cfg: InnerTubeConfig) {
        lock.lock(); defer { lock.unlock() }
        _config = cfg
    }

    func resetToBundled() {
        try? FileManager.default.removeItem(at: cacheURL)
        setConfig(InnerTubeConfig.bundled())
    }
}
