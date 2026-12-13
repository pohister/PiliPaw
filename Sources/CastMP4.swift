import Foundation

/// Assemble a seekable fragmented movie from two clear, independently indexed
/// single-track MP4s. mdat and all sample timing are copied byte-for-byte.
/// A virtual offset table lets the renderer request any byte without downloading
/// or transcoding the whole title first.
struct CastMovie {
    struct Source {
        let url: URL
        let prefixLength: Int
    }
    struct Fragment {
        let input: URL
        let range: Range<Int>
        let time: Double
        let duration: Int
        let track: Int
        var offset = 0
        var sequence = 0
        var end: Int { offset + range.count }
    }
    let header: Data
    let fragments: [Fragment]
    var length: Int { fragments.last?.end ?? header.count }

    init(video: (URL, Data), audio: (URL, Data)) throws {
        let picture = try Track(video.0, prefix: video.1, kind: "vide", id: 1)
        let sound = try Track(audio.0, prefix: audio.1, kind: "soun", id: 2)
        guard abs(picture.duration - sound.duration) < 2.0 else {
            throw ClientError("投屏音画轨道时长不匹配")
        }
        let moov = Atom.box(
            "moov",
            picture.movieHeader + picture.track + sound.track
                + Atom.box("mvex", picture.extends + sound.extends))
        var ordering = [Fragment]()
        // One new SIDX reference per video GOP. Group nearby audio by its
        // presentation time, even when AAC boundaries differ from video cuts.
        var index = picture.sidxHeader
        var a = 0
        for (i, v) in picture.segments.enumerated() {
            ordering.append(v)
            var size = v.range.count
            let end = i + 1 == picture.segments.count ? Double.infinity : picture.segments[i + 1].time
            while a < sound.segments.count && sound.segments[a].time < end - 0.025 {
                size += sound.segments[a].range.count
                ordering.append(sound.segments[a])
                a += 1
            }
            guard size <= Int(Int32.max) else { throw Atom.invalid }
            index.append(Atom.word(size))
            index.append(Atom.word(v.duration))
            index.append(Atom.word(picture.sap[i]))
        }
        header = picture.brand + moov + Atom.box("sidx", index)
        var offset = header.count
        for i in ordering.indices {
            ordering[i].offset = offset
            ordering[i].sequence = i + 1
            offset += ordering[i].range.count
        }
        fragments = ordering
    }

    /// Stream only the intersecting fragments. Each chunk is acknowledged by
    /// the renderer before the next one is fetched, keeping memory bounded.
    func read(
        _ range: Range<Int>,
        load: (URL, Range<Int>) async throws -> Data,
        write: (Data) async throws -> Void
    ) async throws {
        guard range.lowerBound >= 0, range.upperBound <= length else { throw Atom.invalid }
        if range.lowerBound < header.count { try await write(header[range.clamped(to: 0..<header.count)]) }
        var lo = 0
        var hi = fragments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if fragments[mid].end <= range.lowerBound { lo = mid + 1 } else { hi = mid }
        }
        for fragment in fragments[lo...] {
            if fragment.offset >= range.upperBound { break }
            try Task.checkCancellation()
            let start = max(0, range.lowerBound - fragment.offset)
            let end = min(fragment.range.count, range.upperBound - fragment.offset)
            // Read at most one bounded chunk ahead. Always validate the moof
            // header before serving even a middle-of-mdat seek.
            let bytes = min(fragment.range.count, max(262144, min(end, 2 * 1024 * 1024)))
            let base = fragment.range.lowerBound
            var first = try await load(fragment.input, base..<(base + bytes))
            guard first.count == bytes else { throw Atom.invalid }
            try Self.rewrite(&first, fragment)
            if start < bytes { try await write(first[start..<min(bytes, end)]) }
            var cursor = max(bytes, start)
            while cursor < end {
                try Task.checkCancellation()
                let next = min(end, cursor + 2 * 1024 * 1024)
                let data = try await load(fragment.input, (base + cursor)..<(base + next))
                guard data.count == next - cursor else { throw Atom.invalid }
                try await write(data)
                cursor = next
            }
        }
    }

    private static func rewrite(_ data: inout Data, _ part: Fragment) throws {
        // This profile has one moof and one following mdat per SIDX entry.
        // Base-relative trun offsets stay valid because the moof size is fixed.
        var start = 0
        while start + 8 <= data.count {
            let kind = try data.kind(start + 4)
            if kind == "moof" { break }
            guard ["styp", "free", "emsg", "prft"].contains(kind) else { throw Atom.invalid }
            let size = try data.integer(start)
            guard size >= 8 else { throw Atom.invalid }
            start += size
        }
        let size = try data.integer(start)
        guard size >= 8, start + size + 8 <= data.count,
            try data.kind(start + 4) == "moof", try data.kind(start + size + 4) == "mdat",
            try data.integer(start + size) == part.range.count - start - size
        else { throw Atom.invalid }
        let moof = try Atom.list(data, in: (start + 8)..<(start + size))
        let mfhd = try moof.one("mfhd")
        let children = try moof.one("traf").children(data)
        let tfhd = try children.one("tfhd")
        guard !children.contains(where: { ["senc", "saiz", "saio"].contains($0.kind) }),
            mfhd.count >= 16, tfhd.count >= 16
        else { throw Atom.invalid }
        let flags = try data.integer(tfhd.start + 8)
        if flags & 1 != 0 {
            guard tfhd.count >= 24, try data.integer(tfhd.start + 16, 8) == part.range.lowerBound + start else {
                throw Atom.invalid
            }
            data.setWord(part.offset + start, at: tfhd.start + 16, width: 8)
        }
        data.setWord(part.track, at: tfhd.start + 12)
        data.setWord(part.sequence, at: mfhd.start + 12)
    }

    private struct Track {
        var brand: Data
        var movieHeader: Data
        var track: Data
        var extends: Data
        var sidxHeader: Data
        var segments = [Fragment]()
        var sap = [Int]()
        var duration: Double

        init(_ source: URL, prefix data: Data, kind: String, id: Int) throws {
            guard data.count <= 2 * 1024 * 1024 else { throw Atom.invalid }
            let list = try Atom.list(data, in: 0..<data.count)
            brand = try list.one("ftyp").copy(data)
            let movie = try list.one("moov").children(data)
            guard !movie.contains(where: { $0.kind == "pssh" }) else { throw Atom.invalid }
            movieHeader = try movie.one("mvhd").copy(data)
            guard movieHeader.count >= 108 else { throw Atom.invalid }
            movieHeader.setWord(3, at: movieHeader.count - 4)
            let trak = try movie.one("trak")
            let children = try trak.children(data)
            let media = try children.one("mdia").children(data)
            let handler = try media.one("hdlr")
            guard handler.count >= 20, try data.kind(handler.start + 16) == kind else { throw Atom.invalid }
            let formats = try media.one("minf").children(data).one("stbl").children(data).one("stsd")
            guard formats.count >= 24, try data.integer(formats.start + 12) == 1 else { throw Atom.invalid }
            let codec = try data.kind(formats.start + 20)
            guard
                (kind == "vide" ? ["avc1", "avc3", "hev1", "hvc1", "av01"] : ["mp4a", "ac-3", "ec-3", "fLaC"])
                    .contains(codec)
            else { throw ClientError("不支持加密或此编码的投屏轨道") }
            track = trak.copy(data)
            let tkhd = try children.one("tkhd")
            guard tkhd.count >= 36 else { throw Atom.invalid }
            track.setWord(id, at: tkhd.start - trak.start + (data[tkhd.start + 8] == 1 ? 28 : 20))
            extends = try movie.one("mvex").children(data).one("trex").copy(data)
            guard extends.count >= 32 else { throw Atom.invalid }
            extends.setWord(id, at: 12)
            let sidx = try list.one("sidx")
            guard sidx.count >= 32, sidx.end == data.count else { throw Atom.invalid }
            let version = data[sidx.start + 8]
            let n = version == 1 ? 8 : 4
            let scale = try data.integer(sidx.start + 16)
            let countOffset = sidx.start + 20 + n * 2 + 2
            let count = try data.integer(countOffset, 2)
            let startOffset = try data.integer(sidx.start + 20 + n, n)
            guard version <= 1, scale > 0, count > 0, count <= 24000, startOffset < 1024 * 1024,
                countOffset + 2 + count * 12 == sidx.end
            else { throw Atom.invalid }
            var offset = sidx.end + startOffset
            sidxHeader = Data(data[sidx.start + 8..<countOffset + 2])
            sidxHeader.setWord(id, at: 4)
            sidxHeader.setWord(0, at: 12 + n, width: n)
            var time = 0
            for i in 0..<count {
                let at = countOffset + 2 + i * 12
                let size = try data.integer(at)
                let delta = try data.integer(at + 4)
                guard size >= 16, size <= 256 * 1024 * 1024, delta > 0 else { throw Atom.invalid }
                segments.append(
                    Fragment(
                        input: source, range: offset..<(offset + size),
                        time: Double(time) / Double(scale), duration: delta, track: id))
                sap.append(try data.integer(at + 8))
                time += delta
                offset += size
            }
            duration = Double(time) / Double(scale)
        }
    }
}

private struct Atom {
    static let invalid = ClientError("仅支持未加密、含标准分段索引的单轨 DASH 音画")
    let start: Int
    let end: Int
    let kind: String
    var count: Int { end - start }
    func copy(_ data: Data) -> Data { Data(data[start..<end]) }
    func children(_ data: Data) throws -> [Atom] { try Self.list(data, in: (start + 8)..<end) }
    static func list(_ data: Data, in range: Range<Int>) throws -> [Atom] {
        var cursor = range.lowerBound
        var result = [Atom]()
        while cursor < range.upperBound {
            let size = try data.integer(cursor)
            guard size >= 8, size <= range.upperBound - cursor, result.count < 256 else { throw invalid }
            result.append(Atom(start: cursor, end: cursor + size, kind: try data.kind(cursor + 4)))
            cursor += size
        }
        return result
    }
    static func word(_ number: Int) -> Data {
        withUnsafeBytes(of: UInt32(number).bigEndian) { Data($0) }
    }
    static func box(_ type: String, _ payload: Data) -> Data {
        word(payload.count + 8) + Data(type.utf8) + payload
    }
}

extension Array where Element == Atom {
    fileprivate func one(_ type: String) throws -> Atom {
        let matches = filter { $0.kind == type }
        guard matches.count == 1 else { throw Atom.invalid }
        return matches[0]
    }
}

extension Data {
    fileprivate func integer(_ start: Int, _ count: Int = 4) throws -> Int {
        guard start >= startIndex, start + count <= endIndex else { throw Atom.invalid }
        let value = self[start..<(start + count)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard let result = Int(exactly: value) else { throw Atom.invalid }
        return result
    }
    fileprivate func kind(_ offset: Int) throws -> String {
        guard offset >= startIndex, offset + 4 <= endIndex else { throw Atom.invalid }
        return String(decoding: self[offset..<offset + 4], as: UTF8.self)
    }
    fileprivate mutating func setWord(_ value: Int, at offset: Int, width: Int = 4) {
        for n in 0..<width { self[offset + n] = UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - n))) }
    }
}
