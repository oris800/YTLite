// Host-side tests for the platform-independent core (URL parsing, response parsing,
// format selection and the MP4 fragment merger). Run with Tools/run_linux_tests.sh.
import Foundation

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { print("  ok  \(msg)") } else { print("  FAIL \(msg)"); failures += 1 }
}

print("== VideoIDParser")
let idCases: [(String, String?)] = [
    ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("https://youtube.com/watch?feature=share&v=dQw4w9WgXcQ&t=10s", "dQw4w9WgXcQ"),
    ("https://youtu.be/dQw4w9WgXcQ?si=abc", "dQw4w9WgXcQ"),
    ("youtu.be/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("https://m.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=RD", "dQw4w9WgXcQ"),
    ("https://www.youtube.com/shorts/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("https://www.youtube.com/live/dQw4w9WgXcQ?feature=share", "dQw4w9WgXcQ"),
    ("https://www.youtube.com/embed/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("Look at this! https://youtu.be/dQw4w9WgXcQ so good", "dQw4w9WgXcQ"),
    ("tubegrab://add?url=https%3A%2F%2Fyoutu.be%2FdQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("tubegrab://www.youtube.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("https://example.com/watch?v=dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ("hello world", nil),
    ("https://www.youtube.com/", nil),
]
for (input, expected) in idCases {
    let got = VideoIDParser.videoID(from: input)
    check(got == expected, "\(input) -> \(got ?? "nil")")
}

print("== PlayerResponseParser + FormatCatalog")
let sampleJSON = """
{
 "responseContext": {"visitorData": "CgtWSVNJVE9S"},
 "playabilityStatus": {"status": "OK"},
 "videoDetails": {"videoId": "dQw4w9WgXcQ", "title": "Test Video", "author": "Someone", "lengthSeconds": "212",
   "isLive": false, "thumbnail": {"thumbnails": [{"url": "https://i.ytimg.com/a.jpg", "width": 120}, {"url": "https://i.ytimg.com/b.jpg", "width": 1280}]}},
 "streamingData": {
   "formats": [
     {"itag": 18, "url": "https://rr1.googlevideo.com/videoplayback?itag=18", "mimeType": "video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"", "width": 640, "height": 360, "qualityLabel": "360p", "bitrate": 500000, "fps": 30}
   ],
   "adaptiveFormats": [
     {"itag": 401, "url": "https://rr1.googlevideo.com/videoplayback?itag=401", "mimeType": "video/mp4; codecs=\\"av01.0.12M.08\\"", "width": 3840, "height": 2160, "fps": 30, "qualityLabel": "2160p", "bitrate": 18000000, "contentLength": "400000000"},
     {"itag": 313, "url": "https://rr1.googlevideo.com/videoplayback?itag=313", "mimeType": "video/webm; codecs=\\"vp9\\"", "width": 3840, "height": 2160, "fps": 30, "qualityLabel": "2160p", "bitrate": 20000000},
     {"itag": 137, "url": "https://rr1.googlevideo.com/videoplayback?itag=137", "mimeType": "video/mp4; codecs=\\"avc1.640028\\"", "width": 1920, "height": 1080, "fps": 30, "qualityLabel": "1080p", "bitrate": 4000000, "contentLength": "80000000"},
     {"itag": 399, "url": "https://rr1.googlevideo.com/videoplayback?itag=399", "mimeType": "video/mp4; codecs=\\"av01.0.08M.08\\"", "width": 1920, "height": 1080, "fps": 30, "qualityLabel": "1080p", "bitrate": 2500000, "contentLength": "50000000"},
     {"itag": 136, "url": "https://rr1.googlevideo.com/videoplayback?itag=136&xtags=sr%3D1", "mimeType": "video/mp4; codecs=\\"avc1.4d401f\\"", "width": 1280, "height": 720, "fps": 30, "qualityLabel": "720p", "bitrate": 2000000},
     {"itag": 140, "url": "https://rr1.googlevideo.com/videoplayback?itag=140", "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"", "bitrate": 130000, "averageBitrate": 129000, "contentLength": "3400000", "audioQuality": "AUDIO_QUALITY_MEDIUM"},
     {"itag": 139, "url": "https://rr1.googlevideo.com/videoplayback?itag=139", "mimeType": "audio/mp4; codecs=\\"mp4a.40.5\\"", "bitrate": 50000, "contentLength": "1300000"},
     {"itag": 251, "url": "https://rr1.googlevideo.com/videoplayback?itag=251", "mimeType": "audio/webm; codecs=\\"opus\\"", "bitrate": 160000},
     {"itag": 299, "signatureCipher": "s=abc&url=https%3A%2F%2Fx", "mimeType": "video/mp4; codecs=\\"avc1.64002a\\"", "height": 1080, "fps": 60}
   ]
 }
}
"""
let pr = try! JSONSerialization.jsonObject(with: Data(sampleJSON.utf8)) as! [String: Any]
check(PlayerResponseParser.playability(pr).status == "OK", "playability OK")
let det = PlayerResponseParser.details(pr, videoID: "dQw4w9WgXcQ")!
check(det.title == "Test Video" && det.lengthSeconds == 212, "details title/length")
check(det.thumbnailURL?.absoluteString == "https://i.ytimg.com/b.jpg", "largest thumbnail")
let streams = PlayerResponseParser.streams(pr, clientKey: "visionos", userAgent: "UA")
check(streams.count == 8, "8 direct non-upscaled streams (got \(streams.count))")
check(PlayerResponseParser.formatsWithoutURL(pr) == 1, "1 ciphered format counted")
check(streams.first(where: { $0.itag == 18 })?.kind == .muxed, "itag 18 muxed")
check(streams.first(where: { $0.itag == 140 })?.kind == .audioOnly, "itag 140 audio")
check(streams.first(where: { $0.itag == 401 })?.videoCodec == .av1, "itag 401 AV1")

let info = VideoInfo(id: "dQw4w9WgXcQ", title: det.title, author: det.author, durationSeconds: 212,
                     thumbnailURL: det.thumbnailURL, isLive: false, streams: streams, clientsUsed: ["visionos"])
let catalog = FormatCatalog(info: info)
check(catalog.videoStreams.count == 3, "3 MP4 video-only streams (webm excluded)")
check(catalog.audioStreams.count == 2, "2 AAC streams")
check(catalog.bestAudio(trackID: nil)?.itag == 140, "best audio = 140")
let rows = catalog.videoOptions(trackID: nil)
check(rows.map { $0.video.itag } == [401, 399, 137], "row order 401,399,137 (got \(rows.map { $0.video.itag }))")
check(catalog.best(trackID: nil, allowAV1: true)?.video.itag == 401, "best with AV1 = 401")
check(catalog.best(trackID: nil, allowAV1: false)?.video.itag == 137, "best without AV1 = 137")
check(rows.first?.title == "2160p · 4K", "title 4K (got \(rows.first?.title ?? ""))")
check(rows.first?.estimatedSize == 403_400_000, "size estimate video+audio")

print("== MP4FragmentMerger")
let args = CommandLine.arguments
if args.count >= 4 {
    let start = Date()
    do {
        try MP4FragmentMerger.merge(video: URL(fileURLWithPath: args[1]),
                                    audio: URL(fileURLWithPath: args[2]),
                                    output: URL(fileURLWithPath: args[3]))
        check(true, "merged in \(String(format: "%.2f", Date().timeIntervalSince(start)))s -> \(args[3])")
    } catch {
        check(false, "merge threw \(error)")
    }
} else {
    print("  (skipped: pass video audio output paths)")
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
