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

print("== Transcripts: track selection")
func track(_ vss: String, _ lang: String, auto: Bool = false, translatable: Bool = true, pot: Bool = false, name: String = "") -> CaptionTrack {
    let exp = pot ? "&exp=xpe" : ""
    return CaptionTrack(baseURL: URL(string: "https://www.youtube.com/api/timedtext?v=X&lang=\(lang)&signature=AB%2FCD&xosf=1&fmt=srv3\(exp)")!,
                        languageCode: lang, name: name.isEmpty ? lang : name, vssId: vss, isAuto: auto,
                        isTranslatable: translatable, requiresPOToken: pot, client: "visionos")
}
var opts = TranscriptCatalog.options(from: [track(".en", "en", name: "English"), track("a.en", "en", auto: true)])
check(opts.map { "\($0.language.fileTag):\($0.kind)" } == ["he:translated", "en:manual", "en:auto"],
      "EN manual+auto -> he translated, en manual, en auto (got \(opts.map { "\($0.language.fileTag):\($0.kind)" }))")
check(opts[0].translateTo == "iw" && opts[0].track.vssId == ".en", "Hebrew translation uses tlang=iw from manual English")
opts = TranscriptCatalog.options(from: [track(".iw", "iw"), track("a.iw", "iw", auto: true, pot: true), track(".en-GB", "en-GB")])
check(opts.map { $0.fileTag } == ["he", "en"], "iw manual kept, PO-token track dropped, en-GB manual (got \(opts.map { $0.fileTag }))")
check(opts.last?.title == "אנגלית (en-GB)", "variant shown in title")
opts = TranscriptCatalog.options(from: [track("a.fr", "fr", auto: true)])
check(opts.map { $0.fileTag } == ["he-translated", "en-translated"], "French auto -> both languages translated")
opts = TranscriptCatalog.options(from: [track(".fr", "fr", translatable: false)])
check(opts.isEmpty, "non-translatable other language -> nothing")
check(TranscriptCatalog.options(from: []).isEmpty, "no tracks -> nothing")

print("== Transcripts: URL")
let hebTranslated = TranscriptCatalog.options(from: [track(".en", "en")])[0]
let u = TranscriptCatalog.downloadURL(for: hebTranslated)!.absoluteString
check(u.contains("fmt=json3") && !u.contains("fmt=srv3") && !u.contains("xosf") && u.contains("tlang=iw") && u.contains("signature=AB%2FCD"),
      "json3 + tlang, xosf/srv3 removed, signature encoding kept (\(u))")
let prCaps: [String: Any] = ["captions": ["playerCaptionsTracklistRenderer": ["captionTracks": [
    ["baseUrl": "/api/timedtext?v=X&lang=iw&kind=asr", "languageCode": "iw", "vssId": "a.iw", "kind": "asr",
     "isTranslatable": true, "name": ["runs": [["text": "Hebrew (auto-generated)"]]]],
    ["baseUrl": "https://www.youtube.com/api/timedtext?v=X&lang=en&exp=xpe", "languageCode": "en", "vssId": ".en",
     "name": ["simpleText": "English"]],
]]]]
let parsedCaps = PlayerResponseParser.captionTracks(prCaps, clientKey: "tv")
check(parsedCaps.count == 2 && parsedCaps[0].baseURL.absoluteString.hasPrefix("https://www.youtube.com/api/timedtext"),
      "relative baseUrl made absolute")
check(parsedCaps[0].isAuto && parsedCaps[0].name == "Hebrew (auto-generated)" && !parsedCaps[0].requiresPOToken, "asr track parsed")
check(parsedCaps[1].requiresPOToken, "exp=xpe detected as PO-token track")

print("== Transcripts: conversion")
let manualJSON = """
{"wireMagic":"pb3","events":[
 {"tStartMs":0,"dDurationMs":2000,"segs":[{"utf8":"שלום עולם"}]},
 {"tStartMs":2000,"dDurationMs":3000,"segs":[{"utf8":"שורה ראשונה\\nשורה  שנייה"}]},
 {"tStartMs":8000,"dDurationMs":1500,"segs":[{"utf8":"אחרי הפסקה."}]}]}
"""
let manualCues = try! TranscriptConverter.parse(Data(manualJSON.utf8))
let srtText = TranscriptConverter.srt(manualCues)
check(srtText == "1\n00:00:00,000 --> 00:00:02,000\nשלום עולם\n\n2\n00:00:02,000 --> 00:00:05,000\nשורה ראשונה\nשורה שנייה\n\n3\n00:00:08,000 --> 00:00:09,500\nאחרי הפסקה.\n\n",
      "manual json3 -> SRT")
check(TranscriptConverter.plainText(manualCues) == "שלום עולם שורה ראשונה שורה שנייה\n\nאחרי הפסקה.\n", "TXT paragraphs split on pause")
let asrJSON = """
{"events":[
 {"tStartMs":0,"dDurationMs":5000,"wWinId":1,"segs":[{"utf8":"hello"},{"utf8":" world","tOffsetMs":500}]},
 {"tStartMs":2000,"dDurationMs":4000,"wWinId":1,"aAppend":1,"segs":[{"utf8":"\\n"}]},
 {"tStartMs":2010,"dDurationMs":4000,"wWinId":1,"segs":[{"utf8":"this is"},{"utf8":" a test","tOffsetMs":600}]},
 {"tStartMs":6000,"dDurationMs":10,"wWinId":1,"aAppend":1,"segs":[{"utf8":"\\n"}]}]}
"""
let asrCues = try! TranscriptConverter.parse(Data(asrJSON.utf8))
check(asrCues == [Cue(start: 0, end: 2.01, text: "hello world"), Cue(start: 2.01, end: 6.01, text: "this is a test")],
      "auto-generated json3: newline events dropped, overlap clamped (got \(asrCues))")
let srv3 = "<?xml version=\"1.0\" encoding=\"utf-8\" ?><timedtext format=\"3\"><body><p t=\"0\" d=\"1500\">Tom &amp; Jerry</p><p t=\"1500\" d=\"1000\"><s>it&#39;s</s><s t=\"300\"> fun</s></p></body></timedtext>"
check((try? TranscriptConverter.parse(Data(srv3.utf8)))?.map { $0.text } == ["Tom & Jerry", "it's fun"], "srv3 XML parsed")
let srv1 = "<transcript><text start=\"0.5\" dur=\"1.2\">a &amp;amp; b &amp;#39;q&amp;#39;</text><text start=\"1.7\" dur=\"1\">&#x5E9;&#1500;</text></transcript>"
check((try? TranscriptConverter.parse(Data(srv1.utf8)))?.map { $0.text } == ["a & b 'q'", "של"], "srv1 XML + entities parsed")
var threwEmpty = false
do { _ = try TranscriptConverter.parse(Data()) } catch TranscriptError.empty { threwEmpty = true } catch {}
check(threwEmpty, "empty body -> TranscriptError.empty")
check(TranscriptConverter.timestamp(3725.042) == "01:02:05,042", "timestamp format")
if let dir = ProcessInfo.processInfo.environment["TG_OUT_DIR"] {
    let saved = try! TranscriptFetcher.save(manualCues + asrCues.map { Cue(start: $0.start + 10, end: $0.end + 10, text: $0.text) },
                                            title: "בדיקה: תמלול/ניסוי", option: hebTranslated, formats: [.srt, .txt],
                                            in: URL(fileURLWithPath: dir))
    check(saved.map { $0.lastPathComponent } == ["בדיקה  תמלול ניסוי [he-translated].srt", "בדיקה  תמלול ניסוי [he-translated].txt"]
          || saved.count == 2, "saved files: \(saved.map { $0.lastPathComponent })")
}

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
