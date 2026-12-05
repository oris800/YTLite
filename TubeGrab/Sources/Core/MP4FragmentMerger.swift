import Foundation

enum MP4MergeError: LocalizedError {
    case invalid(String)
    case notFragmented(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let s): return "קובץ MP4 לא תקין: \(s)"
        case .notFragmented(let s): return "הקובץ אינו MP4 מקוטע: \(s)"
        }
    }
}

/// Merges a video-only fragmented MP4 and an audio-only fragmented MP4 (the DASH files YouTube serves)
/// into one fragmented MP4 by rewriting boxes only. No decoding or re-encoding, so it works for every
/// codec (H.264, AV1, VP9-in-MP4, AAC, Opus-in-MP4), runs fast and keeps memory low (mdat is streamed).
final class MP4FragmentMerger {

    // MARK: - Public

    static func merge(video: URL, audio: URL, output: URL, progress: ((Double) -> Void)? = nil) throws {
        let v = try Input(url: video, label: "video")
        let a = try Input(url: audio, label: "audio")
        defer { v.close(); a.close() }

        guard v.handler == "vide" || v.handler.isEmpty else { throw MP4MergeError.invalid("video track handler is \(v.handler)") }
        guard a.handler == "soun" || a.handler.isEmpty else { throw MP4MergeError.invalid("audio track handler is \(a.handler)") }

        FileManager.default.createFile(atPath: output.path, contents: nil)
        guard let out = FileHandle(forWritingAtPath: output.path) else {
            throw MP4MergeError.invalid("cannot create output")
        }
        defer { try? out.close() }
        var outPos: UInt64 = 0

        func write(_ bytes: [UInt8]) throws {
            try out.write(contentsOf: Data(bytes))
            outPos += UInt64(bytes.count)
        }

        // ftyp
        try write(makeFtyp(videoCodec: v.sampleEntry))

        // moov
        try write(try makeMoov(video: v, audio: a))

        // Interleave fragments by decode time.
        let totalBytes = max(1, v.fragments.reduce(0) { $0 + $1.length } + a.fragments.reduce(0) { $0 + $1.length })
        var copied: UInt64 = 0
        var vi = 0, ai = 0
        var sequence: UInt32 = 1
        while vi < v.fragments.count || ai < a.fragments.count {
            let takeVideo: Bool
            if vi >= v.fragments.count { takeVideo = false }
            else if ai >= a.fragments.count { takeVideo = true }
            else { takeVideo = v.fragments[vi].startTime <= a.fragments[ai].startTime }

            let input = takeVideo ? v : a
            let frag = takeVideo ? v.fragments[vi] : a.fragments[ai]
            let trackID: UInt32 = takeVideo ? 1 : 2

            var moof = try input.read(at: frag.offset, count: Int(frag.moofSize))
            try patchMoof(&moof, sequence: sequence, trackID: trackID,
                          oldPosition: frag.offset, newPosition: outPos)
            try write(moof)
            let restLength = frag.length - frag.moofSize
            try input.copy(from: frag.offset + frag.moofSize, length: restLength, to: out)
            outPos += restLength

            sequence &+= 1
            copied += frag.length
            if takeVideo { vi += 1 } else { ai += 1 }
            progress?(Double(copied) / Double(totalBytes))
        }
        try out.synchronize()
    }

    // MARK: - Input parsing

    struct Fragment {
        let offset: UInt64
        let length: UInt64      // moof + following mdat/free boxes
        let moofSize: UInt64
        let startTime: Double   // seconds
        let duration: UInt64    // track timescale units
    }

    final class Input {
        let label: String
        let handle: FileHandle
        let fileSize: UInt64
        var moov: [UInt8] = []
        var mvhd: [UInt8] = []          // full box
        var trak: [UInt8] = []          // full box
        var trex: [UInt8]? = nil        // full box
        var timescale: UInt32 = 0       // media timescale (mdhd)
        var movieTimescale: UInt32 = 1000
        var handler: String = ""
        var sampleEntry: String = ""
        var defaultSampleDuration: UInt32 = 0
        var fragments: [Fragment] = []

        init(url: URL, label: String) throws {
            self.label = label
            guard let h = FileHandle(forReadingAtPath: url.path) else {
                throw MP4MergeError.invalid("cannot open \(label)")
            }
            handle = h
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            try parse()
        }

        func close() { try? handle.close() }

        func read(at offset: UInt64, count: Int) throws -> [UInt8] {
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else { throw MP4MergeError.invalid("\(label): short read") }
            return [UInt8](data)
        }

        func copy(from offset: UInt64, length: UInt64, to out: FileHandle) throws {
            try handle.seek(toOffset: offset)
            var remaining = length
            let chunk: UInt64 = 4 << 20
            while remaining > 0 {
                let n = Int(min(chunk, remaining))
                let data = try autoreleasepoolCompat { try handle.read(upToCount: n) ?? Data() }
                guard !data.isEmpty else { throw MP4MergeError.invalid("\(label): unexpected EOF") }
                try out.write(contentsOf: data)
                remaining -= UInt64(data.count)
            }
        }

        private struct TopBox { let type: String; let offset: UInt64; let size: UInt64; let headerSize: UInt64 }

        private func topBox(at offset: UInt64) throws -> TopBox? {
            guard offset + 8 <= fileSize else { return nil }
            let hdr = try read(at: offset, count: Int(min(16, fileSize - offset)))
            let size32 = be32(hdr, 0)
            let type = fourcc(hdr, 4)
            var size = UInt64(size32)
            var headerSize: UInt64 = 8
            if size32 == 1 {
                guard hdr.count >= 16 else { throw MP4MergeError.invalid("\(label): truncated largesize") }
                size = be64(hdr, 8)
                headerSize = 16
            } else if size32 == 0 {
                size = fileSize - offset
            }
            guard size >= headerSize, offset + size <= fileSize else {
                // A truncated last box: treat as end of file.
                return nil
            }
            return TopBox(type: type, offset: offset, size: size, headerSize: headerSize)
        }

        private func parse() throws {
            var boxes: [TopBox] = []
            var pos: UInt64 = 0
            while let b = try topBox(at: pos) {
                boxes.append(b)
                pos = b.offset + b.size
            }
            guard let moovBox = boxes.first(where: { $0.type == "moov" }) else {
                throw MP4MergeError.invalid("\(label): no moov")
            }
            guard moovBox.size < 64 << 20 else { throw MP4MergeError.invalid("\(label): moov too large") }
            moov = try read(at: moovBox.offset, count: Int(moovBox.size))
            try parseMoov()

            // Group each moof with the media boxes that follow it.
            var i = 0
            var runningTime: UInt64 = 0
            while i < boxes.count {
                let b = boxes[i]
                guard b.type == "moof" else { i += 1; continue }
                var length = b.size
                var j = i + 1
                while j < boxes.count, ["mdat", "free", "skip"].contains(boxes[j].type) {
                    length += boxes[j].size
                    j += 1
                }
                let moofBytes = try read(at: b.offset, count: Int(b.size))
                let info = try parseMoof(moofBytes)
                let decodeTime = info.baseDecodeTime ?? runningTime
                runningTime = decodeTime + info.duration
                let ts = Double(max(timescale, 1))
                fragments.append(Fragment(offset: b.offset, length: length, moofSize: b.size,
                                          startTime: Double(decodeTime) / ts, duration: info.duration))
                i = j
            }
            guard !fragments.isEmpty else { throw MP4MergeError.notFragmented(label) }
        }

        private func parseMoov() throws {
            let kids = children(moov, start: 8, end: moov.count)
            guard let mvhdBox = kids.first(where: { $0.type == "mvhd" }) else { throw MP4MergeError.invalid("\(label): no mvhd") }
            mvhd = Array(moov[mvhdBox.start..<mvhdBox.end])
            let mvVersion = mvhd[8]
            movieTimescale = be32(mvhd, mvVersion == 1 ? 8 + 4 + 16 : 8 + 4 + 8)

            let traks = kids.filter { $0.type == "trak" }
            guard traks.count == 1, let trakBox = traks.first else {
                throw MP4MergeError.invalid("\(label): expected exactly one track, found \(traks.count)")
            }
            trak = Array(moov[trakBox.start..<trakBox.end])

            if let mdia = find(trak, path: ["mdia"]) {
                if let mdhd = findChild(trak, in: mdia, type: "mdhd") {
                    let version = trak[mdhd.payload]
                    timescale = be32(trak, mdhd.payload + (version == 1 ? 4 + 16 : 4 + 8))
                }
                if let hdlr = findChild(trak, in: mdia, type: "hdlr") {
                    handler = fourcc(trak, hdlr.payload + 8)
                }
                if let minf = findChild(trak, in: mdia, type: "minf"),
                   let stbl = findChild(trak, in: minf, type: "stbl"),
                   let stsd = findChild(trak, in: stbl, type: "stsd"),
                   stsd.payload + 16 <= stsd.end {
                    sampleEntry = fourcc(trak, stsd.payload + 12)
                }
            }
            guard timescale > 0 else { throw MP4MergeError.invalid("\(label): no media timescale") }

            if let mvex = kids.first(where: { $0.type == "mvex" }) {
                let mvexKids = children(moov, start: mvex.payload, end: mvex.end)
                if let t = mvexKids.first(where: { $0.type == "trex" }) {
                    trex = Array(moov[t.start..<t.end])
                    // trex: header(8) version/flags(4) track_ID(4) desc_index(4) duration(4) size(4) flags(4)
                    defaultSampleDuration = be32(moov, t.start + 20)
                }
            }
        }

        private struct MoofInfo { let baseDecodeTime: UInt64?; let duration: UInt64 }

        private func parseMoof(_ moof: [UInt8]) throws -> MoofInfo {
            var baseTime: UInt64? = nil
            var duration: UInt64 = 0
            for traf in children(moof, start: 8, end: moof.count) where traf.type == "traf" {
                var defaultDuration = defaultSampleDuration
                for box in children(moof, start: traf.payload, end: traf.end) {
                    let p = box.payload
                    switch box.type {
                    case "tfhd":
                        let flags = be24(moof, p + 1)
                        var q = p + 8
                        if flags & 0x01 != 0 { q += 8 }
                        if flags & 0x02 != 0 { q += 4 }
                        if flags & 0x08 != 0 { defaultDuration = be32(moof, q) }
                    case "tfdt":
                        let version = moof[p]
                        let t = version == 1 ? be64(moof, p + 4) : UInt64(be32(moof, p + 4))
                        baseTime = baseTime.map { min($0, t) } ?? t
                    case "trun":
                        let flags = be24(moof, p + 1)
                        let count = Int(be32(moof, p + 4))
                        var q = p + 8
                        if flags & 0x001 != 0 { q += 4 }
                        if flags & 0x004 != 0 { q += 4 }
                        var stride = 0
                        if flags & 0x100 != 0 { stride += 4 }
                        if flags & 0x200 != 0 { stride += 4 }
                        if flags & 0x400 != 0 { stride += 4 }
                        if flags & 0x800 != 0 { stride += 4 }
                        if flags & 0x100 != 0 {
                            for s in 0..<count {
                                let at = q + s * stride
                                guard at + 4 <= box.end else { break }
                                duration += UInt64(be32(moof, at))
                            }
                        } else {
                            duration += UInt64(count) * UInt64(defaultDuration)
                        }
                    default:
                        break
                    }
                }
            }
            return MoofInfo(baseDecodeTime: baseTime, duration: duration)
        }
    }

    // MARK: - Output boxes

    private static func makeFtyp(videoCodec: String) -> [UInt8] {
        var payload: [UInt8] = []
        payload += Array("isom".utf8)
        payload += u32(0x200)
        var brands = ["isom", "iso6", "iso2", "mp41"]
        if videoCodec.hasPrefix("avc") { brands.append("avc1") }
        if videoCodec == "av01" { brands.append("av01") }
        for b in brands { payload += Array(b.utf8) }
        return box("ftyp", payload)
    }

    private static func makeMoov(video v: Input, audio a: Input) throws -> [UInt8] {
        // mvhd from the video file, next_track_ID = 3 (last 4 bytes of the box).
        var mvhd = v.mvhd
        put32(&mvhd, mvhd.count - 4, 3)

        var vTrak = v.trak
        try setTrackID(&vTrak, 1)
        var aTrak = a.trak
        try setTrackID(&aTrak, 2)

        // mvex: mehd (total duration) + trex for both tracks.
        var mvexPayload: [UInt8] = []
        let vSeconds = Double(v.fragments.reduce(0) { $0 + $1.duration }) / Double(v.timescale)
        let aSeconds = Double(a.fragments.reduce(0) { $0 + $1.duration }) / Double(a.timescale)
        let total = max(vSeconds, aSeconds)
        if total > 0 {
            let fragDuration = UInt64((total * Double(v.movieTimescale)).rounded())
            mvexPayload += box("mehd", [1, 0, 0, 0] + u64(fragDuration))
        }
        mvexPayload += makeTrex(from: v.trex, trackID: 1)
        mvexPayload += makeTrex(from: a.trex, trackID: 2)

        return box("moov", mvhd + vTrak + aTrak + box("mvex", mvexPayload))
    }

    private static func makeTrex(from original: [UInt8]?, trackID: UInt32) -> [UInt8] {
        if var t = original, t.count >= 32 {
            put32(&t, 12, trackID)
            return t
        }
        // version/flags, track_ID, sample_description_index=1, defaults 0
        return box("trex", [0, 0, 0, 0] + u32(trackID) + u32(1) + u32(0) + u32(0) + u32(0))
    }

    /// Sets tkhd.track_ID inside a full trak box and enables the track.
    private static func setTrackID(_ trak: inout [UInt8], _ id: UInt32) throws {
        guard let tkhd = children(trak, start: 8, end: trak.count).first(where: { $0.type == "tkhd" }) else {
            throw MP4MergeError.invalid("no tkhd")
        }
        let p = tkhd.payload
        let version = trak[p]
        // flags: track_enabled | track_in_movie
        trak[p + 3] |= 0x03
        let idOffset = p + 4 + (version == 1 ? 16 : 8)
        put32(&trak, idOffset, id)
    }

    /// Rewrites mfhd.sequence_number and tfhd.track_ID; fixes absolute base_data_offset if present.
    private static func patchMoof(_ moof: inout [UInt8], sequence: UInt32, trackID: UInt32,
                                  oldPosition: UInt64, newPosition: UInt64) throws {
        for b in children(moof, start: 8, end: moof.count) {
            if b.type == "mfhd" {
                put32(&moof, b.payload + 4, sequence)
            } else if b.type == "traf" {
                for t in children(moof, start: b.payload, end: b.end) where t.type == "tfhd" {
                    let flags = be24(moof, t.payload + 1)
                    put32(&moof, t.payload + 4, trackID)
                    if flags & 0x01 != 0 {
                        let at = t.payload + 8
                        let old = be64(moof, at)
                        let delta = Int64(bitPattern: newPosition) - Int64(bitPattern: oldPosition)
                        put64(&moof, at, UInt64(bitPattern: Int64(bitPattern: old) + delta))
                    }
                }
            }
        }
    }
}

// MARK: - Byte helpers

struct ChildBox {
    let type: String
    let start: Int      // box start (header)
    let payload: Int    // first payload byte
    let end: Int        // one past last byte
}

func children(_ b: [UInt8], start: Int, end: Int) -> [ChildBox] {
    var result: [ChildBox] = []
    var pos = start
    while pos + 8 <= end {
        var size = Int(be32(b, pos))
        let type = fourcc(b, pos + 4)
        var header = 8
        if size == 1 {
            guard pos + 16 <= end else { break }
            size = Int(be64(b, pos + 8))
            header = 16
        } else if size == 0 {
            size = end - pos
        }
        guard size >= header, pos + size <= end else { break }
        result.append(ChildBox(type: type, start: pos, payload: pos + header, end: pos + size))
        pos += size
    }
    return result
}

/// Finds a nested child of a full box (bytes start with the box header) by path.
func find(_ b: [UInt8], path: [String]) -> ChildBox? {
    var current = ChildBox(type: "", start: 0, payload: 8, end: b.count)
    for name in path {
        guard let next = children(b, start: current.payload, end: current.end).first(where: { $0.type == name }) else {
            return nil
        }
        current = next
    }
    return current
}

func findChild(_ b: [UInt8], in parent: ChildBox, type: String) -> ChildBox? {
    children(b, start: parent.payload, end: parent.end).first(where: { $0.type == type })
}

func be24(_ b: [UInt8], _ i: Int) -> UInt32 {
    UInt32(b[i]) << 16 | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2])
}

func be32(_ b: [UInt8], _ i: Int) -> UInt32 {
    UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
}

func be64(_ b: [UInt8], _ i: Int) -> UInt64 {
    UInt64(be32(b, i)) << 32 | UInt64(be32(b, i + 4))
}

func fourcc(_ b: [UInt8], _ i: Int) -> String {
    guard i + 4 <= b.count else { return "" }
    return String(decoding: b[i..<i + 4], as: UTF8.self)
}

func put32(_ b: inout [UInt8], _ i: Int, _ v: UInt32) {
    b[i] = UInt8(v >> 24 & 0xff); b[i + 1] = UInt8(v >> 16 & 0xff)
    b[i + 2] = UInt8(v >> 8 & 0xff); b[i + 3] = UInt8(v & 0xff)
}

func put64(_ b: inout [UInt8], _ i: Int, _ v: UInt64) {
    put32(&b, i, UInt32(v >> 32))
    put32(&b, i + 4, UInt32(v & 0xffff_ffff))
}

func u32(_ v: UInt32) -> [UInt8] { var b = [UInt8](repeating: 0, count: 4); put32(&b, 0, v); return b }
func u64(_ v: UInt64) -> [UInt8] { var b = [UInt8](repeating: 0, count: 8); put64(&b, 0, v); return b }

func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
    u32(UInt32(8 + payload.count)) + Array(type.utf8) + payload
}

@inline(__always)
func autoreleasepoolCompat<T>(_ body: () throws -> T) rethrows -> T {
    #if canImport(ObjectiveC)
    return try autoreleasepool { try body() }
    #else
    return try body()
    #endif
}
