import Foundation
import zlib

// Narrow protobuf codec for bilibili.app.listener.v1.Listener. The wire numbers
// mirror the original player's listener/v1.pbjson.dart, including packed sub_id.
struct AudioProto {
    static let malformed = ClientError("移动接口返回的消息格式不正确")
    static func varint(_ number: Int) -> Data {
        precondition(number >= 0)
        var result = Data()
        var value = number
        while value >= 128 {
            result.append(UInt8(value & 127) | 128)
            value >>= 7
        }
        result.append(UInt8(value))
        return result
    }
    static func field(_ id: Int, _ number: Int) -> Data {
        varint(id << 3) + varint(number)
    }
    static func field(_ id: Int, _ bytes: Data) -> Data {
        varint((id << 3) | 2) + varint(bytes.count) + bytes
    }
    static func field(_ id: Int, _ text: String) -> Data { field(id, Data(text.utf8)) }

    private var numbers = [Int: Int]()
    private var blobs = [Int: [Data]]()
    func value(_ field: Int) -> Int { numbers[field] ?? 0 }
    func repeated(_ field: Int) -> [Data] { blobs[field] ?? [] }
    func message(_ field: Int) throws -> AudioProto {
        guard let values = blobs[field], values.count == 1 else { throw Self.malformed }
        return try AudioProto(values[0])
    }
    func flag(_ field: Int) throws -> Bool {
        guard blobs[field] == nil, (0...1).contains(value(field)) else { throw Self.malformed }
        return value(field) == 1
    }
    init(_ bytes: Data) throws {
        var cursor = bytes.startIndex
        func number() throws -> UInt64 {
            var result: UInt64 = 0
            for bit in stride(from: 0, through: 63, by: 7) {
                guard cursor < bytes.endIndex else { throw Self.malformed }
                let byte = bytes[cursor]
                cursor += 1
                if bit == 63 && byte > 1 { throw Self.malformed }
                result |= UInt64(byte & 127) << bit
                if byte < 128 { return result }
            }
            throw Self.malformed
        }
        func read(_ len: UInt64) throws -> Data {
            guard len <= UInt64(bytes.endIndex - cursor) else { throw Self.malformed }
            defer { cursor += Int(len) }
            return bytes[cursor..<(cursor + Int(len))]
        }
        var count = 0
        while cursor < bytes.endIndex {
            count += 1
            let tag = try number()
            guard tag >= 8, tag <= UInt32.max, count <= 8192 else { throw Self.malformed }
            let key = Int(tag >> 3)
            switch tag & 7 {
            case 0: numbers[key] = Int(clamping: try number())
            case 1: _ = try read(8)
            case 2: blobs[key, default: []].append(try read(number()))
            case 5: _ = try read(4)
            default: throw Self.malformed
            }
        }
    }
}

struct AudioReactionState: Equatable {
    let liked: Bool
    let coined: Bool
    let favorited: Bool
    var complete: Bool { liked && coined && favorited }
    var summary: String {
        [liked ? "已点赞" : "未点赞", coined ? "已投币" : "未投币", favorited ? "已收藏" : "未收藏"].joined(separator: " · ")
    }
}

enum AudioListenerCall: Equatable {
    case playlist, like, unlike, triple

    var method: String {
        switch self {
        case .playlist: return "Playlist"
        case .like, .unlike: return "ThumbUp"
        case .triple: return "TripleLike"
        }
    }
    var title: String {
        switch self {
        case .playlist: return "核对音频状态"
        case .like: return "点赞"
        case .unlike: return "取消赞"
        case .triple: return "三连"
        }
    }
    func payload(sid: Int) throws -> Data {
        guard sid > 0 else { throw ClientError("AU 编号无效") }
        typealias P = AudioProto
        let item = P.field(1, 3) + P.field(3, sid) + P.field(4, P.varint(sid))
        switch self {
        case .playlist:
            // AUDIO_CARD uses the AU itself as the list id and anchor.
            let args = P.field(1, 80) + P.field(3, 4048) + P.field(4, 2) + P.field(5, 1)
            let order = P.field(1, 1)  // SortOption.order = ORDER_NORMAL
            return P.field(1, 3) + P.field(2, sid) + P.field(3, item) + P.field(5, args)
                + P.field(7, order) + P.field(8, P.field(1, 20))
        case .like, .unlike: return P.field(1, item) + P.field(2, self == .like ? 0 : 1)
        case .triple: return P.field(1, item)
        }
    }

    static func current(_ response: AudioProto, sid: Int) throws -> AudioReactionState {
        for row in response.repeated(4) {
            let detail = try AudioProto(row)
            let item = try detail.message(1)
            guard item.value(1) == 3, item.value(3) == sid else { continue }
            let stat = try detail.message(5)
            return try .init(liked: stat.flag(7), coined: stat.flag(8), favorited: stat.flag(9))
        }
        throw ClientError("未能核对该 AU 的互动状态")
    }
    static func tripleReceipt(_ response: AudioProto) throws -> AudioReactionState {
        try .init(liked: response.flag(2), coined: response.flag(3), favorited: response.flag(4))
    }
    func outcome(before: AudioReactionState, after: AudioReactionState, receipt: AudioReactionState?) -> String {
        switch self {
        case .playlist: return after.summary
        case .like, .unlike:
            return after.liked == (self == .like) ? "音频\(title)成功" : "未确认\(title)成功。\(after.summary)"
        case .triple:
            guard let receipt else { return "已重新查询。\(after.summary)" }
            let accepted =
                (before.liked || receipt.liked) && (before.coined || receipt.coined)
                && (before.favorited || receipt.favorited)
            if after.complete && accepted { return "音频三连成功" }
            return "三连未全部确认。\(after.summary)"
        }
    }

    static func frame(_ proto: Data) -> Data {
        let length = UInt32(proto.count).bigEndian
        return Data([0]) + withUnsafeBytes(of: length) { Data($0) } + proto
    }
    static func response(_ bytes: Data, http: HTTPURLResponse) throws -> AudioProto {
        guard http.statusCode == 200, http.mimeType == "application/grpc" || http.mimeType == "application/grpc+proto"
        else { throw ClientError("移动服务不可用（HTTP \(http.statusCode)）") }
        guard let status = http.value(forHTTPHeaderField: "grpc-status").flatMap(Int.init) else {
            throw ClientError("移动服务没有返回可核验的处理状态")
        }
        guard status == 0 else {
            // Listener reports missing authentication with gRPC UNKNOWN and
            // a numeric application code. Never display raw server headers.
            let code = http.value(forHTTPHeaderField: "grpc-message").flatMap(Int.init)
            if status == 16 || code == -101 { throw ClientError("移动服务未识别当前登录，请重新授权") }
            if status == 7 || code == -403 { throw ClientError("当前应用或账号未获此操作权限") }
            throw ClientError("操作未获服务确认（gRPC \(status)）")
        }
        guard bytes.count >= 5, bytes.count <= AudioTransport.limit,
            bytes.dropFirst().prefix(4).reduce(0, { $0 * 256 + Int($1) }) == bytes.count - 5
        else { throw AudioProto.malformed }
        let payload = bytes.dropFirst(5)
        if bytes.first == 0 { return try AudioProto(payload) }
        guard bytes.first == 1, http.value(forHTTPHeaderField: "grpc-encoding") == "gzip" else {
            throw AudioProto.malformed
        }
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw AudioProto.malformed
        }
        defer { inflateEnd(&stream) }
        var buffer = Data(count: AudioTransport.limit)
        let result = payload.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            buffer.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(src.count)
                stream.next_out = dest.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(dest.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard result == Z_STREAM_END, stream.avail_in == 0 else { throw AudioProto.malformed }
        return try AudioProto(buffer.prefix(Int(stream.total_out)))
    }
}
