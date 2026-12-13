import Darwin
import Foundation

struct Receiver: Identifiable, Hashable {
    let name: String
    let endpoint: URL
    let service: String
    var id: String { endpoint.absoluteString }

    static func parse(_ bytes: Data, at url: URL) throws -> Receiver {
        let doc = try XMLDocument(data: bytes, options: [.nodeLoadExternalEntitiesNever])
        let name = try doc.nodes(forXPath: "//*[local-name()='friendlyName']").first?.stringValue
        for element in try doc.nodes(forXPath: "//*[local-name()='service']") {
            let type = try element.nodes(forXPath: "./*[local-name()='serviceType']").first?.stringValue
            let path = try element.nodes(forXPath: "./*[local-name()='controlURL']").first?.stringValue
            if let type,
                ["urn:schemas-upnp-org:service:AVTransport:1", "urn:schemas-upnp-org:service:AVTransport:2"].contains(
                    type),
                let path,
                let action = URL(
                    string: path.hasPrefix("_urn:schemas-upnp-org:service:") ? "./" + path : path, relativeTo: url)?
                    .absoluteURL, action.host == url.host,
                action.scheme == "http", action.user == nil, action.password == nil
            {
                return Receiver(name: name ?? url.host ?? "DLNA", endpoint: action, service: type)
            }
        }
        throw ClientError("此设备未声明可用的 AVTransport 服务")
    }

    static func isLAN(_ sender: String) -> Bool {
        let fields = sender.split(separator: ".", omittingEmptySubsequences: false)
        let parts = fields.compactMap { UInt8($0) }
        guard parts.count == 4, fields.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 169 && parts[1] == 254)
    }

    static func location(_ packet: String, from sender: String) -> URL? {
        guard isLAN(sender) else { return nil }
        for row in packet.components(separatedBy: "\r\n") {
            let pair = row.split(separator: ":", maxSplits: 1)
            if pair.count == 2 && pair[0].lowercased() == "location",
                let address = URL(string: pair[1].trimmingCharacters(in: .whitespaces)),
                address.scheme == "http", address.host == sender, address.user == nil, address.password == nil
            {
                return address
            }
        }
        return nil
    }

    static func discover() throws -> Set<URL> {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw ClientError("无法创建投屏发现服务") }
        defer { Darwin.close(fd) }
        var dest = sockaddr_in()
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_port = UInt16(1900).bigEndian
        dest.sin_addr.s_addr = inet_addr("239.255.255.250")
        let query =
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
        let sent = withUnsafePointer(to: &dest) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                query.withCString { bytes in
                    sendto(fd, bytes, query.utf8.count, 0, addr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent > 0 else { throw ClientError("未能查找设备，请检查本地网络权限") }
        var found = Set<URL>()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let end = Date().addingTimeInterval(2.6)
        while Date() < end && found.count < 24 {
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&item, 1, 200) <= 0 { continue }
            var source = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received = withUnsafeMutablePointer(to: &source) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                    buffer.withUnsafeMutableBytes { recvfrom(fd, $0.baseAddress, $0.count, 0, addr, &length) }
                }
            }
            guard received > 0 else { continue }
            let ipv4 = String(cString: inet_ntoa(source.sin_addr))
            if let url = location(String(decoding: buffer.prefix(received), as: UTF8.self), from: ipv4) {
                found.insert(url)
            }
        }
        return found
    }

    func command(_ action: String, values: [String: String] = [:]) -> URLRequest {
        let keys = action == "Seek" ? ["Unit", "Target"].filter { values[$0] != nil } : values.keys.sorted()
        let params = keys.map { key -> String in
            let value = values[key]!.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
                of: "<", with: "&lt;"
            ).replacingOccurrences(of: ">", with: "&gt;")
            return "<\(key)>\(value)</\(key)>"
        }.joined()
        let body = """
            <?xml version="1.0" encoding="utf-8"?>
            <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
              <s:Body><u:\(action) xmlns:u="\(service)"><InstanceID>0</InstanceID>\(params)</u:\(action)></s:Body>
            </s:Envelope>
            """
        var request = URLRequest(url: endpoint, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(body.utf8)
        return request
    }
}

enum CastMode: String, CaseIterable, Identifiable {
    case dash = "DASH 音画中转"
    case relay = "单文件中转"
    case direct = "单文件直投"
    var id: String { rawValue }
    var help: String {
        switch self {
        case .dash: "按需合并未加密音画，保留源画质和帧率。电视需支持分段 MP4 与当前编码。"
        case .relay: "由 Mac 补充媒体请求头，电视只会收到临时局域网地址。"
        case .direct: "将当前分集的临时媒体地址直接发送给所选电视，不通过 Mac 中转。"
        }
    }
}

enum CastAsset {
    case one(URL)
    case dash(CastMovie.Source, CastMovie.Source)

    static func permitted(_ info: Object) throws {
        let blocked = ["allow_project", "allow_projection", "can_project", "allow_cast"].contains {
            info[$0] != nil && info.int($0) != 1
        }
        guard !blocked, info.int("is_preview") == 0, info.int("is_drm") == 0, info.int("drm_type") == 0,
            info.int("dash_drm_type") == 0, info.text("pssh").isEmpty,
            ["", "0"].contains(info.text("drm_tech_type"))
        else {
            throw ClientError("站点未允许投屏，或音画含受保护内容")
        }
    }

    static func track(_ row: Object) throws -> CastMovie.Source {
        try permitted(row)
        let base = row.object("SegmentBase").isEmpty ? row.object("segment_base") : row.object("SegmentBase")
        let range = (base.text("indexRange").isEmpty ? base.text("index_range") : base.text("indexRange")).split(
            separator: "-")
        let location = row.text("baseUrl").isEmpty ? row.text("base_url") : row.text("baseUrl")
        guard let url = URL(string: https(location)), DLNARequest.mediaAllowed(url),
            range.count == 2, let start = Int(range[0]), let end = Int(range[1]),
            start > 0, end > start, end < 2 * 1024 * 1024
        else { throw ClientError("此音画流没有可用于投屏的分段索引") }
        return CastMovie.Source(url: url, prefixLength: end + 1)
    }
}

extension BiliService {
    func castStream(video: Video, part: Part, quality: Int, mode: CastMode, language: String) async throws
        -> CastAsset
    {
        var query = [
            "cid": "\(part.id)", "qn": "\(quality)", "fnval": mode == .dash ? "4048" : "1", "fnver": "0",
            "fourk": "1", "platform": "pc", "is_proj": "1",
        ]
        if !language.isEmpty { query["cur_language"] = language }
        let data: Object
        if let episode = part.episode {
            let root = try await request("/pgc/player/web/v2/playurl", query.merging(["ep_id": "\(episode)"]) { $1 })
            let response = root.object("result").isEmpty ? root.object("data") : root.object("result")
            try CastAsset.permitted(response)
            data = response.object("video_info")
        } else {
            guard (part.bvid ?? video.id).hasPrefix("BV") else { throw ClientError("此片源不支持投屏") }
            data = try await request(
                "/x/player/wbi/playurl", query.merging(["bvid": part.bvid ?? video.id]) { $1 }, signed: true
            )
            .object("data")
        }
        try CastAsset.permitted(data)
        try CastAsset.permitted(data.object("rights"))
        guard mode == .dash else {
            guard data.int("quality") == quality, data.items("durl").count == 1, let file = data.items("durl").first,
                let url = URL(string: https(file.text("url"))), DLNARequest.mediaAllowed(url)
            else {
                throw ClientError("当前画质没有可投屏的单文件，请尝试 DASH 音画中转。")
            }
            try CastAsset.permitted(file)
            return .one(url)
        }
        let dash = data.object("dash")
        try CastAsset.permitted(dash)
        let tracks = try parseStreams(data, preferHEVC: UserDefaults.standard.bool(forKey: "preferHEVC"))
        func address(_ item: Object) -> String {
            https(item.text("baseUrl").isEmpty ? item.text("base_url") : item.text("baseUrl"))
        }
        guard let source = tracks.first(where: { $0.id == quality }),
            let picture = dash.items("video").first(where: { address($0) == source.video }),
            let sound = Self.audioRows(dash).first(where: { address($0) == source.audio })
        else { throw ClientError("当前画质没有获准播放的 DASH 音画流。") }
        return .dash(try CastAsset.track(picture), try CastAsset.track(sound))
    }
}

extension Receiver {
    static func playbackTime(_ string: String) -> Double? {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, let h = Int(parts[0]), let m = Int(parts[1]), let s = Double(parts[2]),
            (0...9999).contains(h), (0..<60).contains(m), (0..<60).contains(s)
        else { return nil }
        return Double(h * 3600 + m * 60) + s
    }

    func seek(_ seconds: Double) -> URLRequest {
        let n = seconds.isFinite ? Int(max(0, min(35_999_999, seconds))) : 0
        let value = String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
        return command("Seek", values: ["Unit": "REL_TIME", "Target": value])
    }

    static func fields(_ response: Data, _ keys: [String]) throws -> [String: String] {
        guard response.count <= 512 * 1024 else { throw ClientError("投屏设备响应过大") }
        let xml = try XMLDocument(data: response, options: [.nodeLoadExternalEntitiesNever])
        var values = [String: String]()
        for key in keys {
            if let value = try xml.nodes(forXPath: "//*[local-name()='\(key)']").first?.stringValue {
                values[key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return values
    }
}

extension Receiver {
    static func metadata(title: String, url: String) -> String {
        func escaped(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
            <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">
              <item id="0" parentID="-1" restricted="1"><dc:title>\(escaped(title))</dc:title>
                <upnp:class>object.item.videoItem</upnp:class>
                <res protocolInfo="http-get:*:video/mp4:*">\(escaped(url))</res></item>
            </DIDL-Lite>
            """
    }
}
