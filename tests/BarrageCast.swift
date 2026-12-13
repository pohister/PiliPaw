import Foundation

/// Pass two local, clear, single-track MP4 fixtures with a global sidx and
/// the desired destination. No listeners, network requests or credentials.
@main struct BarrageCast {
    static func main() async throws {
        let files = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        guard files.count == 3 else { throw ClientError("用法：BarrageCast video.mp4 audio.mp4 result.mp4") }
        let video = try Data(contentsOf: files[0])
        let audio = try Data(contentsOf: files[1])
        func header(_ bytes: Data) throws -> Data {
            guard let marker = bytes.range(of: Data("moof".utf8)), marker.lowerBound >= 4 else {
                throw ClientError("缺少分段")
            }
            return bytes.prefix(marker.lowerBound - 4)
        }
        let v = try header(video)
        let a = try header(audio)
        let movie = try CastMovie(video: (files[0], v), audio: (files[1], a))
        func read(_ range: Range<Int>) async throws -> Data {
            var bytes = Data()
            try await movie.read(range) { source, requested in
                Data((source == files[0] ? video : audio)[requested])
            } write: {
                bytes.append($0)
            }
            return bytes
        }
        let full = try await read(0..<movie.length)
        guard full.count == movie.length, movie.fragments.count > 3 else { throw ClientError("音画分片丢失") }
        for position in [
            0, movie.header.count - 1, movie.fragments[2].offset - 21, movie.length / 2, movie.length - 100,
        ] {
            let range = position..<min(movie.length, position + 4096)
            let partial = try await read(range)
            guard partial == full[range] else { throw ClientError("任意区间回读不一致") }
        }
        do {
            _ = try CastMovie(video: (files[0], Data(v.dropLast())), audio: (files[1], a))
            throw ClientError("意外接受损坏索引")
        } catch let issue as ClientError where !issue.message.hasPrefix("意外") {}
        var protected = v
        if let format = v.range(of: Data("avc1".utf8), options: .backwards) {
            protected.replaceSubrange(format, with: Data("encv".utf8))
            do {
                _ = try CastMovie(video: (files[0], protected), audio: (files[1], a))
                throw ClientError("意外接受加密轨道")
            } catch let issue as ClientError where !issue.message.hasPrefix("意外") {}
        }
        try full.write(to: files[2], options: .atomic)
        print(
            "PASS · virtual MP4, \(movie.fragments.count) fragments, \(movie.length) bytes, sliced ranges, malformed and protected tracks"
        )
    }
}
