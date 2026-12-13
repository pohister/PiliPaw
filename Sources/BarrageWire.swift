import Compression
import Foundation
import zlib

/// DmSegMobileReply / DmSegWebReply and DanmakuElem field numbers from
/// bilibili.community.service.dm.v1. Unknown fields are skipped by wire type.
struct BarrageDecoder {
    private var data: Data
    private var cursor: Int
    private static let malformed = ClientError("弹幕分段数据格式错误")

    init(_ bytes: Data) {
        data = bytes
        cursor = bytes.startIndex
    }

    private mutating func integer() throws -> UInt64 {
        var result: UInt64 = 0
        for bit in stride(from: 0, through: 63, by: 7) {
            guard cursor < data.endIndex else { throw Self.malformed }
            let current = data[cursor]
            cursor += 1
            if bit == 63 && current > 1 { throw Self.malformed }
            result |= UInt64(current & 127) << bit
            if current < 128 { return result }
        }
        throw Self.malformed
    }

    private mutating func part(_ count: Int) throws -> Data {
        guard count <= data.endIndex - cursor else { throw Self.malformed }
        defer { cursor += count }
        return data[cursor..<cursor + count]
    }

    private mutating func field() throws -> (Int, UInt64, Data)? {
        guard cursor < data.endIndex else { return nil }
        let tag = try integer()
        let number = Int(tag >> 3)
        guard number > 0 else { throw Self.malformed }
        switch tag & 7 {
        case 0: return (number, try integer(), Data())
        case 1: _ = try part(8)
        case 2:
            guard let length = Int(exactly: try integer()) else { throw Self.malformed }
            return (number, 0, try part(length))
        case 5: _ = try part(4)
        default: throw Self.malformed
        }
        return (-1, 0, Data())
    }

    private mutating func entry() throws -> [Bullet] {
        var time = 0
        var mode = 0
        var color = 0
        var weight = 0
        var size = 25
        var id = ""
        var owner = ""
        var text = ""
        while let (key, number, value) = try field() {
            switch key {
            case 1: if id.isEmpty { id = String(number) }
            case 2: time = Int(clamping: number)
            case 3: mode = Int(clamping: number)
            case 4: size = Int(clamping: number)
            case 5: color = Int(number & 0xffffff)
            case 6: owner = String(decoding: value, as: UTF8.self)
            case 7: text = String(decoding: value, as: UTF8.self)
            case 9: weight = Int(clamping: number)
            case 12: if !value.isEmpty { id = String(decoding: value, as: UTF8.self) }
            default: break
            }
        }
        guard (1...7).contains(mode) || mode == 9, !text.isEmpty, time <= Int(Int32.max) else { return [] }
        let bullet = Bullet(
            start: Double(time) / 1000, text: text, color: color, lane: 0, mode: mode < 4 ? 1 : mode,
            id: id, owner: owner, weight: weight)
        return BarrageMotion.points(for: bullet, font: Double(size))
    }

    static func segment(_ data: Data) throws -> [Bullet] {
        var message = Self(data)
        var rows = [Bullet]()
        while let (key, value, bytes) = try message.field() {
            if key == 2 && value == 1 { throw ClientError("该视频的弹幕已关闭") }
            if key == 1 {
                var element = Self(bytes)
                rows += try element.entry()
            }
        }
        return Bullet.placed(rows)
    }

    static func specials(_ data: Data) throws -> [URL] {
        var message = Self(data)
        var urls = [URL]()
        while let (key, _, bytes) = try message.field() {
            if key == 6, let address = String(data: bytes, encoding: .utf8),
                let url = URL(string: https(address)), url.scheme == "https",
                let host = url.host, host.hasSuffix(".hdslb.com") || host.hasSuffix(".bilibili.com"),
                url.user == nil, url.password == nil
            {
                urls.append(url)
            }
        }
        return urls
    }
}

struct RoomLine: Identifiable, Equatable {
    var id: String
    var uid: Int
    var author: String
    var text: String
    var color: Int
    var mode = 1
    var emote = ""
    var medal = ""
    var price = 0
    var expiry = 0
    var reportType: Int?
    var reportTime = ""
    var reportSign = ""
    var isHighlighted: Bool { price > 0 }
    static func superChat(_ object: Object) -> RoomLine? {
        guard !object.text("message").isEmpty, !object.text("id").isEmpty else { return nil }
        return RoomLine(
            id: "sc:" + object.text("id"), uid: object.int("uid"), author: object.object("user_info").text("uname"),
            text: object.text("message"), color: 0xffde93, mode: 5,
            medal: object.object("uinfo").object("medal").text("name"),
            price: object.int("price"), expiry: object.int("end_time"))
    }

    static func danmaku(_ info: [Any]) -> RoomLine? {
        guard info.count >= 3, let fields = info[0] as? [Any], let text = info[1] as? String, !text.isEmpty else {
            return nil
        }
        let basic = info[2] as? [Any] ?? []
        let details = (fields.count > 15 ? fields[15] as? Object : nil) ?? [:]
        let user = details.object("user")
        let owner = user.object("base").text("name")
        let legacyName = basic.count > 1 ? basic[1] as? String : nil
        let uid = user.int("uid") > 0 ? user.int("uid") : ((basic.first as? Int) ?? 0)
        let extra = (try? JSONSerialization.jsonObject(with: Data(details.text("extra").utf8)) as? Object) ?? [:]
        let id = extra.text("id_str")
        let check = (info.count > 9 ? info[9] as? Object : nil) ?? [:]
        let mode = extra.int("mode") > 0 ? extra.int("mode") : ((fields.count > 1 ? fields[1] as? Int : nil) ?? 1)
        let color =
            extra.int("color") > 0 ? extra.int("color") : ((fields.count > 3 ? fields[3] as? Int : nil) ?? 0xffffff)
        let medal = user.object("medal")
        let emoji = (fields.count > 13 ? fields[13] as? Object : nil) ?? [:]
        return RoomLine(
            id: id.isEmpty ? UUID().uuidString : id, uid: uid, author: owner.isEmpty ? (legacyName ?? "") : owner,
            text: text, color: color, mode: (4...6).contains(mode) ? mode : 1, emote: https(emoji.text("url")),
            medal: medal.int("is_light") == 1 ? medal.text("name") + " \(medal.int("level"))" : "",
            reportType: id.isEmpty ? nil : Int(extra.text("dm_type")),
            reportTime: check.text("ts"), reportSign: check.text("ct"))
    }
}

enum RoomEvent: Equatable {
    case authorized
    case message(RoomLine)
    case withdrawal(Set<String>)
}

enum RoomWire {
    private static let invalid = ClientError("直播弹幕数据包无效")
    static let maxBytes = 8 * 1024 * 1024

    static func packet(_ operation: UInt32, payload: Data = Data(), sequence: UInt32 = 1) -> Data {
        var data = Data()
        for part in [UInt32(16 + payload.count), 0x0010_0001, operation, sequence] {
            withUnsafeBytes(of: part.bigEndian) { data.append(contentsOf: $0) }
        }
        data.append(payload)
        return data
    }

    private static func inflate(_ compressed: Data, version: Int) throws -> Data {
        guard !compressed.isEmpty else { throw invalid }
        var capacity = min(maxBytes, max(16384, compressed.count * 4))
        while capacity <= maxBytes {
            var plain = Data(count: capacity)
            let count = try plain.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) throws -> Int in
                try compressed.withUnsafeBytes { (input: UnsafeRawBufferPointer) throws -> Int in
                    let src = input.bindMemory(to: UInt8.self).baseAddress!
                    let dst = output.bindMemory(to: UInt8.self).baseAddress!
                    if version == 3 {
                        return compression_decode_buffer(dst, capacity, src, input.count, nil, COMPRESSION_BROTLI)
                    }
                    var size = uLongf(capacity)
                    let status = uncompress(dst, &size, src, uLong(input.count))
                    if status == Z_BUF_ERROR { return capacity }
                    guard status == Z_OK else { throw invalid }
                    return Int(size)
                }
            }
            if count == 0 { throw invalid }
            if count < capacity { return plain.prefix(count) }
            capacity *= 2
        }
        throw ClientError("直播弹幕数据包过大")
    }

    static func decode(_ bytes: Data, compressed: Bool = false) throws -> [RoomEvent] {
        var result = [RoomEvent]()
        var offset = bytes.startIndex
        guard bytes.count <= maxBytes else { throw invalid }
        while offset < bytes.endIndex {
            guard bytes.endIndex - offset >= 16 else { throw invalid }
            func field(_ at: Int, _ length: Int) -> Int {
                bytes[(offset + at)..<(offset + at + length)].reduce(0) { ($0 << 8) + Int($1) }
            }
            let size = field(0, 4)
            let header = field(4, 2)
            let version = field(6, 2)
            let operation = field(8, 4)
            guard header >= 16, header <= size, size <= bytes.endIndex - offset else { throw invalid }
            let payload = bytes[(offset + header)..<(offset + size)]
            offset += size
            if operation == 3 { continue }
            if version == 2 || version == 3 {
                guard !compressed else { throw invalid }
                result += try decode(inflate(payload, version: version), compressed: true)
                continue
            }
            guard operation == 5 || operation == 8 else { continue }
            guard let object = try JSONSerialization.jsonObject(with: payload) as? Object else { throw invalid }
            if operation == 8 {
                guard object["code"] != nil, object.int("code") == 0 else { throw ClientError("直播弹幕认证失败") }
                result.append(.authorized)
                continue
            }
            let command = object.text("cmd").split(separator: ":").first
            switch command {
            case "DANMU_MSG":
                if let line = RoomLine.danmaku(object["info"] as? [Any] ?? []) { result.append(.message(line)) }
            case "SUPER_CHAT_MESSAGE":
                if let line = RoomLine.superChat(object.object("data")) { result.append(.message(line)) }
            case "SUPER_CHAT_MESSAGE_DELETE":
                let ids = object.object("data")["ids"] as? [Any] ?? []
                result.append(.withdrawal(Set(ids.map { "sc:\($0)" })))
            default: break
            }
        }
        return result
    }
}
