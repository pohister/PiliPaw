import Foundation

struct LiveShield {
    var words = [String]()
    var users = [String: String]()
    func allows(_ row: RoomLine) -> Bool {
        users[String(row.uid)] == nil && !words.contains { row.text.localizedCaseInsensitiveContains($0) }
    }
}

extension BiliService {
    private func barrageData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw ClientError("弹幕请求失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        guard data.count <= 16 * 1024 * 1024 else { throw ClientError("弹幕分段过大") }
        if response.mimeType == "application/json" || data.first == 123 {
            let body = try JSONSerialization.jsonObject(with: data) as? Object
            throw ClientError("弹幕请求失败 · \(body?.text("message") ?? "返回格式异常")")
        }
        return data
    }

    func barrageSegment(cid: Int, aid: Int, index: Int) async throws -> [Bullet] {
        try BarrageDecoder.segment(await barrageBytes(cid: cid, aid: aid, index: index))
    }

    func barrageBytes(cid: Int, aid: Int, index: Int) async throws -> Data {
        var query = ["type": "1", "oid": String(cid), "segment_index": String(index)]
        if aid > 0 { query["pid"] = String(aid) }
        let req = try await prepared("/x/v2/dm/web/seg.so", query)
        return try await barrageData(req)
    }

    func barrageSpecials(cid: Int, aid: Int) async throws -> [Bullet] {
        let req = try await prepared("/x/v2/dm/web/view", ["type": "1", "oid": String(cid), "pid": String(aid)])
        let data = try await barrageData(req)
        let addresses = try BarrageDecoder.specials(data)
        var result = [Bullet]()
        for url in addresses {
            let bytes = try await barrageData(URLRequest(url: url))
            result += try BarrageDecoder.segment(bytes)
        }
        return result.sorted { $0.start < $1.start }
    }

    func streamRoom(_ room: String, user: Int, events: @escaping @MainActor ([RoomEvent]) -> Void) async throws {
        guard let number = Int(room), number > 0 else { throw ClientError("直播间号无效") }
        let data = try await request(
            "/xlive/web-room/v1/index/getDanmuInfo",
            ["id": room, "web_location": "444.8"], signed: true, host: "api.live.bilibili.com",
            referer: "https://live.bilibili.com/" + room
        ).object("data")
        let token = data.text("token")
        guard !token.isEmpty,
            let server = data.items("host_list").first(where: { row in
                let name = row.text("host")
                return name.hasSuffix(".bilibili.com")
                    && name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") })
                    && (1...65535).contains(row.int("wss_port"))
            }), let url = URL(string: "wss://\(server.text("host")):\(server.int("wss_port"))/sub")
        else {
            throw ClientError("未取得直播弹幕服务器地址")
        }
        var req = URLRequest(url: url)
        req.setValue("https://live.bilibili.com", forHTTPHeaderField: "Origin")
        req.httpShouldHandleCookies = false
        let auth = try JSONSerialization.data(
            withJSONObject: [
                "roomid": number, "uid": user, "protover": 3, "type": 2,
                "platform": "web", "key": token,
            ] as Object)
        let socket = session.webSocketTask(with: req)
        socket.maximumMessageSize = RoomWire.maxBytes
        try Task.checkCancellation()
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await withTaskCancellationHandler {
            try await socket.send(.data(RoomWire.packet(7, payload: auth)))
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    var sequence: UInt32 = 1
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(30))
                        try await socket.send(.data(RoomWire.packet(2, sequence: sequence)))
                        sequence &+= 1
                    }
                }
                group.addTask {
                    while !Task.isCancelled {
                        let frame = try await socket.receive()
                        guard case .data(let bytes) = frame else { throw ClientError("直播间返回了未知消息格式") }
                        let rows = try RoomWire.decode(bytes)
                        try Task.checkCancellation()
                        if !rows.isEmpty { await events(rows) }
                    }
                }
                defer {
                    socket.cancel(with: .goingAway, reason: nil)
                    group.cancelAll()
                }
                _ = try await group.next()
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    func roomHighlights(_ room: String) async throws -> [RoomLine] {
        try await request(
            "/av/v1/SuperChat/getMessageList", ["room_id": room],
            host: "api.live.bilibili.com", referer: "https://live.bilibili.com/" + room
        )
        .object("data").items("list").compactMap(RoomLine.superChat)
    }

    func liveShield(_ room: String) async throws -> LiveShield {
        let info = try await request(
            "/xlive/web-room/v1/index/getInfoByUser",
            ["room_id": room, "from": "0", "not_mock_enter_effect": "1", "web_location": "444.8"],
            signed: true, host: "api.live.bilibili.com", referer: "https://live.bilibili.com/" + room
        )
        .object("data").object("shield_info")
        var shield = LiveShield(words: info["keyword_list"] as? [String] ?? [])
        for entry in info.items("shield_user_list") where entry.int("uid") > 0 {
            shield.users[entry.text("uid")] = entry.text("uname")
        }
        return shield
    }
}

struct SegmentWindow {
    let index: Int
    let indices: [Int]
    init(at position: Double, duration: Double) {
        let current = Int(min(100_000, max(0, position / 360))) + 1
        index = current
        var targets = [current]
        if current > 1 { targets.append(current - 1) }
        if duration == 0 || Double(current) * 360 < duration { targets.append(current + 1) }
        indices = targets
    }
}

struct BarrageSegments {
    var xml: [Bullet]?
    var specials: [Bullet]?
    var segments = [Int: [Bullet]]()
    var warnings = [String]()

    nonisolated func combined() async -> [Bullet] {
        let fetched = segments.keys.sorted().flatMap { segments[$0] ?? [] }
        let extra = specials ?? []
        // XML and protobuf represent overlapping pools with different server filters.
        // Keep every BAS text node of one DM id, and prefer structured fields over XML.
        let specialIDs = Set(extra.map(\.id).filter { !$0.isEmpty })
        let ids = specialIDs.union(fetched.map(\.id).filter { !$0.isEmpty })
        let other = (xml ?? []).filter { !ids.contains($0.id) }
        let unique = fetched.filter { !specialIDs.contains($0.id) }
        return Bullet.placed(extra + unique + other)
    }

    mutating func fill(_ window: SegmentWindow, api: BiliService, cid: Int, aid: Int) async throws {
        warnings.removeAll()
        segments = segments.filter { window.indices.contains($0.key) }
        enum Pool {
            case xml, specials
            case segment(Int)
            var label: String {
                switch self {
                case .xml: "XML"
                case .specials: "高级弹幕"
                case .segment(let i): "第 \(i) 段"
                }
            }
        }
        var requests: [Pool] = window.indices.filter { segments[$0] == nil }.map(Pool.segment)
        if xml == nil { requests.append(.xml) }
        if specials == nil && aid > 0 { requests.append(.specials) }
        await withTaskGroup(of: (Pool, Result<[Bullet], Error>).self) { group in
            for source in requests {
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        let rows: [Bullet]
                        switch source {
                        case .xml: rows = try await api.danmaku(cid)
                        case .specials: rows = try await api.barrageSpecials(cid: cid, aid: aid)
                        case .segment(let index):
                            rows = try await api.barrageSegment(cid: cid, aid: aid, index: index)
                        }
                        return (source, .success(rows))
                    } catch { return (source, .failure(error)) }
                }
            }
            for await (source, result) in group {
                switch result {
                case .success(let rows):
                    switch source {
                    case .xml: xml = rows
                    case .specials: specials = rows
                    case .segment(let i): segments[i] = rows
                    }
                case .failure(let error): warnings.append(source.label + " · " + error.localizedDescription)
                }
            }
        }
        try Task.checkCancellation()
    }
}
