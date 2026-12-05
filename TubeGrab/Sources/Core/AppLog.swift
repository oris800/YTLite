import Foundation
#if canImport(Combine)
import Combine
#endif

/// Small in-app log (Settings → Log) so failures can be copied and reported.
final class AppLog {
    static let shared = AppLog()

    #if canImport(Combine)
    let objectWillChange = ObservableObjectPublisher()
    #endif

    private(set) var lines: [String] = []
    private let maxLines = 400
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static func log(_ message: String) {
        let line = "[\(shared.formatter.string(from: Date()))] \(message)"
        print("[TubeGrab] " + line)
        DispatchQueue.main.async {
            #if canImport(Combine)
            shared.objectWillChange.send()
            #endif
            shared.lines.append(line)
            if shared.lines.count > shared.maxLines {
                shared.lines.removeFirst(shared.lines.count - shared.maxLines)
            }
        }
    }

    func clear() {
        #if canImport(Combine)
        objectWillChange.send()
        #endif
        lines.removeAll()
    }

    var text: String { lines.joined(separator: "\n") }
}

#if canImport(Combine)
extension AppLog: ObservableObject {}
#endif
