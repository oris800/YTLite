import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
let size = Int64(CommandLine.arguments[1])!
let known = CommandLine.arguments[2] == "known"
let out = URL(fileURLWithPath: CommandLine.arguments[3])
let dl = ChunkedDownloader(url: URL(string: "http://127.0.0.1:8765/videoplayback?itag=137&x=1")!,
                           destination: out, expectedSize: known ? size : nil, userAgent: "test",
                           chunkSize: 3 << 20, maxConcurrent: 4)
var last: Int64 = 0
dl.onProgress = { d, t in last = d }
let sem = DispatchSemaphore(value: 0)
var failed = false
Task {
    do { try await dl.run(); print("done, last progress \(last)") }
    catch { print("ERROR \(error)"); failed = true }
    sem.signal()
}
sem.wait()
exit(failed ? 1 : 0)
