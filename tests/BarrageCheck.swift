import Compression
import Foundation
import Network
import zlib

@main struct BarrageCheck {
    static func check(_ valid: Bool, _ label: String) throws {
        if !valid { throw ClientError(label) }
    }
    @MainActor static func main() async {
        do { try await run() } catch {
            print("FAILED", error.localizedDescription)
            exit(1)
        }
    }
    static func relay() throws {
        let host = IPv4Address("192.168.1.8")!
        let media = URL(string: "https://cdn.bilivideo.com/demo.mp4?deadline=123&sign=a")!
        let relay = DLNARequest(media: media, receiver: host)
        let other = DLNARequest(media: media, receiver: host)
        try check(
            relay.path != other.path && relay.allows(.hostPort(host: .ipv4(host), port: 1234))
                && !relay.allows(.hostPort(host: .ipv4(IPv4Address("192.168.1.9")!), port: 1234)), "中转限制设备和会话路径")
        let get = "GET " + relay.path + " HTTP/1.1"
        let req = relay.upstream(get + "\r\nRange: bytes=2048-\r\nCookie: invalid\r\nAuthorization: invalid\r\n\r\n")
        try check(
            req?.url == media && req?.value(forHTTPHeaderField: "Range") == "bytes=2048-"
                && req?.value(forHTTPHeaderField: "Cookie") == nil
                && req?.value(forHTTPHeaderField: "Authorization") == nil
                && req?.httpShouldHandleCookies == false && req?.value(forHTTPHeaderField: "Referer") != nil, "中转请求头")
        try check(
            relay.upstream("HEAD " + relay.path + " HTTP/1.0")?.httpMethod == "HEAD"
                && relay.upstream("GET " + other.path + " HTTP/1.1") == nil
                && relay.upstream(get + "\r\nRange: bytes=1-2,3-4") == nil
                && relay.upstream("POST " + relay.path + " HTTP/1.1") == nil, "中转访问限制")
        for invalid in [
            "https://example.invalid/x", "http://a.bilivideo.com/demo.mp4",
            "https://a.bilivideo.com/demo.mp4?SESSDATA=no",
        ] {
            try check(!DLNARequest.mediaAllowed(URL(string: invalid)!), "无效中转地址")
        }
        let position = try Receiver.fields(Data("<root><RelTime>01:02:03.4</RelTime></root>".utf8), ["RelTime"])
        let receiver = Receiver(name: "test", endpoint: URL(string: "http://192.168.1.8/test")!, service: "test")
        let xml = String(decoding: receiver.seek(3723.6).httpBody!, as: UTF8.self)
        try check(
            position["RelTime"].flatMap(Receiver.playbackTime) == 3723.4
                && Receiver.playbackTime("NOT_IMPLEMENTED") == nil
                && xml.contains("<Unit>REL_TIME</Unit><Target>01:02:03</Target>"), "DLNA 进度与跳转")
        let valid = CastRange("bytes=5-23", length: 16)
        try check(
            valid.status == 206 && valid.body == 5..<16
                && String(decoding: valid.headers, as: UTF8.self).contains("Content-Range: bytes 5-15/16")
                && CastRange("bytes=-4", length: 16).body == 12..<16
                && CastRange("bytes=2-", length: 16).body == 2..<16
                && CastRange("bytes=16-", length: 16).status == 416
                && CastRange("bytes=9-3", length: 16).status == 416
                && CastRange("bytes=0-1,3-4", length: 16).status == 416, "虚拟 MP4 范围响应")
        let stream = try CastAsset.track(["base_url": media.absoluteString, "segment_base": ["index_range": "20-88"]])
        try check(stream.url == media && stream.prefixLength == 89, "DASH 分段头")
        for fields: Object in [["is_drm": 1], ["is_preview": 1], ["allow_project": 0], ["pssh": "protected"]] {
            do {
                try CastAsset.permitted(fields)
                throw ClientError("受限制媒体通过校验")
            } catch let issue as ClientError where issue.message.contains("站点未允许") {}
        }
        let legacy =
            "<root><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>_urn:schemas-upnp-org:service:AVTransport</controlURL></service></root>"
        let television = try Receiver.parse(Data(legacy.utf8), at: receiver.endpoint)
        try check(
            television.endpoint.host == receiver.endpoint.host && television.endpoint.path.hasPrefix("/_urn:"),
            "旧版乐播地址")
        print("PASS · DLNA timing, device, path, media and virtual MP4 range restrictions (offline)")
    }
    static func scene() throws {
        func parse(_ text: String) -> [Bullet] {
            BarrageMotion.points(for: Bullet(start: 0, text: text, color: 1, lane: 0, mode: 9), font: 25)
        }
        let raw = #"""
            // Parallel and serial statements share a parent coordinate system.
            def group stage {x=25% y=20% width=50% height=50%}
            def text title {parent=stage content="原生" x=50% y=50% color=0xff0000 fontWeight="bold" textShadow=1}
            def path line {parent=stage d="M0 0 H100 V40 h-100 z" viewBox="0 0 100 40" width=200 height=80 fillColor=0x00ff00}
            def button button {parent=stage text="显示文字" target={url="https://example.invalid"}}
            set stage {x=50%} 1s, "ease-in-out" then {
                 set title {alpha=0 color=0x0000ff} 500ms
                 set line {rotateZ=90} 1s
            }
            """#
        let bullets = parse(raw)
        guard bullets.count == 3, let title = bullets[0].motion, let path = bullets[1].motion,
            let button = bullets[2].motion, let first = title.frames.first, let last = title.frames.last
        else { throw ClientError("BAS 分组与节点解析") }
        let stage = CGSize(width: 800, height: 400)
        let location = title.layout(first, stage: stage)
        try check(
            location.point == CGPoint(x: 400, y: 220) && title.duration == 1.5 && title.bold && title.shadow
                && first.color == 0xff0000 && last.color == 0xff && last.opacity == 0 && title.frames.count > 10,
            "BAS 父级位置、样式和补间")
        try check(
            path.duration == 2 && path.frames.last?.angle == 90
                && path.shape(stage: stage)?.1 == CGSize(width: 200, height: 80)
                && button.button && bullets[2].text == "显示文字", "BAS 路径与按钮")
        try check(
            BASVector.path("M0,0 l4,1 c1 2 3 4 5 6 S10 20 11 12 Q2 3 4 5 T12 27 A6 5 0 0 1 15 12 Z") != nil
                && BASVector.path("M1 2 L") == nil && BASVector.path("ß 1 2") == nil
                && parse("def text a { content=\"cycle\" parent=a }").isEmpty
                && parse("eval('oops')").isEmpty
                && parse(String(repeating: "{", count: 32)).isEmpty, "BAS 受限语法")
        print("PASS · declarative groups, parent layout, path commands, styles, button labels and bounded keyframes")
    }
    static func scripts() throws {
        func render(_ raw: String) -> [Bullet] {
            BarrageMotion.points(
                for: Bullet(start: 7, text: raw, color: 0xffffff, lane: 0, mode: 9, id: "demo"), font: 25)
        }
        let source = #"""
            /* Field references are lexical values only. */
            let tint = 0x00ffaa
            def text badge(title="默认", ink=tint, xPos=15%) {
                content=title color=ink x=xPos y=20% fontSize=5%
            }
            let a = badge()
            let b = badge("第一行\n第二行",xPos=25%)
            let c = badge(ink=0x111111, "具名")
            let d = a {content="副本" x=40% }
            let label = text {content="原始" x=10% }
            set label {x=90%} 4s
            set label {} 1s then set label {content="变更" fontSize=18} 3s
            set c {} 1s then {set (badge("匿名")) {y=50%} 500ms set (a {content="备用"}) {} 2s}
            """#
        let nodes = render(source)
        let labels = nodes.filter { $0.motion?.node == "label" }
        try check(
            nodes.count == 8 && nodes[0].text == "默认" && nodes[0].color == 0x00ffaa
                && nodes[1].text == "第一行\n第二行" && nodes[1].motion?.frames.first?.x == 0.25
                && nodes[2].text == "具名" && nodes[2].color == 0x111111
                && nodes[3].text == "副本" && nodes[3].motion?.frames.first?.x == 0.4, "BAS 模板、参数、转义或继承")
        try check(
            labels.count == 2 && labels[0].motion?.duration == 1
                && labels[1].start == 8 && labels[1].text == "变更" && labels[1].motion?.duration == 3
                && labels[1].motion?.size == 18 && abs((labels[1].motion?.frames.first?.x ?? 0) - 0.3) < 0.001
                && nodes[6].start == 8 && nodes[6].motion?.duration == 0.5
                && nodes[7].start == 8 && nodes[7].motion?.duration == 2, "BAS 分段及匿名实例时序")
        let controls = render(
            #"""
            def button go(point=1m15s250ms) {text="定位" target=seek {time=point}}
            let now=go()
            let archive=button {text="视频" target=av {av=765 page=3 time=20.5s500ms}}
            let video=button {text="视频" target=av {bvid="BV1YRxn6jE6e" page=2}}
            let pgc=button {text="番剧" target=bangumi {seasonId=315 episodeId=721 time=1h2m3s}}
            let inert=button {text="无跳转" target={url="https://example.invalid"}}
            """#)
        try check(
            controls.count == 5 && controls[0].motion?.destination == .seek(75.25)
                && controls[1].motion?.destination == .archive(765, 3, 21)
                && controls[2].motion?.destination == .video("BV1YRxn6jE6e", 2, 0)
                && controls[3].motion?.destination == .series(315, 721, 3723)
                && controls[4].motion?.destination == nil, "BAS 站内按钮")
        let switchTarget = render(
            #"""
            def button nav {text="跳转" target=seek {time=1s}}
            set nav {} 1s then set nav {target=seek {time=2s}} 1s
            then set nav {text="不应继承" target=external {url="file:///x"}} 1s
            """#)
        try check(
            switchTarget.count == 3 && switchTarget[0].motion?.destination == .seek(1)
                && switchTarget[1].motion?.destination == .seek(2)
                && switchTarget[2].motion?.destination == nil, "按钮切换后保留了错误动作")
        for target in [
            "seek {time=-3s}", "av {bvid=\"file:///x\"}", "av {av=3 page=0}",
            "av {bvid=BV1YRxn6jE6e url=\"https://example.invalid\"}",
            "bangumi {episodeId=0}", "external {url=\"file:///x\"}",
        ] {
            let result = render("def button b { text=\"测试\" target=" + target + " }")
            try check(result.count == 1 && result.first?.motion?.destination == nil, "非法按钮不应生成动作")
        }
        try check(
            render("def text f(x){content=x} let t=f()").isEmpty
                && render("def text f(x){content=x} let t=f(x=\"a\",x=\"b\")").isEmpty
                && render("def text t {content=system(\"a\")}").isEmpty
                && render("let x = \"abc").isEmpty && render("/* unterminated").isEmpty
                && render(String(repeating: ";", count: 10001)).isEmpty, "BAS 脚本约束")
        print("PASS · BAS templates, named/positional arguments, anonymous instances, timed content, safe targets")
    }
    @MainActor static func run() async throws {
        try relay()
        try scene()
        try scripts()
        let user = try BulletRule.value("123456789", type: 2)
        let pattern = try BulletRule.value("请.*关注", type: 1)
        try check(
            user == "cbf43926" && FilterPattern(pattern).matches("请你关注")
                && BulletRule(["id": 1, "type": 0, "filter": "word"])?.value == "word", "账号弹幕屏蔽规则")
        do {
            _ = try BulletRule.value("(", type: 1)
            throw ClientError("无效表达式被接受")
        } catch let issue as ClientError where issue.message.contains("正则") {}
        print("PASS · account keyword, regular expression validation and UID CRC32 (offline)")
        // Fields 2 (progress), 3 (mode), 4 (size), 5 (RGB), 7 (content), 9 (weight), 12 (id).
        let row: [UInt8] = [16, 0xdc, 11, 24, 6, 32, 18, 40, 0x80, 0x02, 58, 3, 97, 98, 99, 72, 7, 98, 2, 49, 50]
        let parsed = try BarrageDecoder.segment(Data([10, UInt8(row.count)] + row))
        try check(
            parsed.count == 1 && parsed[0].start == 1.5 && parsed[0].mode == 6 && parsed[0].color == 256 && parsed[0].fontSize == 18
                && parsed[0].text == "abc" && parsed[0].weight == 7 && parsed[0].id == "12", "分段弹幕")
        for invalid: [UInt8] in [[10, 20, 1], [0x80], [10, 2, 58, 80], [10] + Array(repeating: 0xff, count: 10)] {
            do {
                _ = try BarrageDecoder.segment(Data(invalid))
                throw ClientError("错误数据未被拒绝")
            } catch let e as ClientError where e.message == "弹幕分段数据格式错误" {}
        }
        let xml =
            #"<i><d p="2,7,25,1">[0.5,0.3,"0.2-1",5,"字幕",30,0,0.9,0.1,2000,500]</d><d p="4,9,25,1">def text x {content="BAS" x=10% y=90%} set x {x=80% alpha=0} 2s</d><d p="5,8,25,1">script()</d></i>"#
        let entries = try DanmakuParser.parse(Data(xml.utf8))
        try check(
            entries.count == 2 && entries[0].motion?.duration == 5 && entries[0].motion?.frames.last?.x == 0.9
                && entries[1].text == "BAS" && entries[1].motion?.frames.last?.x == 0.8
                && entries[1].motion?.duration == 2, "高级弹幕与 BAS")
        let one = SegmentWindow(at: 0, duration: 1200)
        let last = SegmentWindow(at: 1199, duration: 1200)
        try check(one.indices == [1, 2] && last.indices == [4, 3], "分段边界")
        var sample = BarrageSegments()
        sample.xml = parsed
        sample.segments = [1: parsed]
        let merged = await sample.combined()
        try check(merged == parsed, "XML 和分段未去重")
        let dm = RoomWire.packet(
            5, payload: Data(#"{"cmd":"DANMU_MSG:0","info":[[0,1,25,16777215],"你好",[12,"甲"]]}"#.utf8))
        let sc = RoomWire.packet(
            5,
            payload: Data(#"{"cmd":"SUPER_CHAT_MESSAGE","data":{"id":1,"price":32,"message":"醒目留言","uid":88}}"#.utf8))
        let withdraw = RoomWire.packet(
            5, payload: Data(#"{"cmd":"SUPER_CHAT_MESSAGE_DELETE","data":{"ids":[1]}}"#.utf8))
        let payload = RoomWire.packet(8, payload: Data(#"{"code":0}"#.utf8)) + dm + sc + withdraw
        for version in [1, 2, 3] {
            var bytes = payload
            if version != 1 {
                var output = [UInt8](repeating: 0, count: 2048)
                let length = payload.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                    let pointer = source.bindMemory(to: UInt8.self).baseAddress!
                    if version == 3 {
                        return compression_encode_buffer(
                            &output, 2048, pointer, source.count, nil, COMPRESSION_BROTLI)
                    }
                    var n = uLongf(2048)
                    guard compress(&output, &n, pointer, uLong(source.count)) == Z_OK else { return 0 }
                    return Int(n)
                }
                try check(length > 0, "压缩协议测试准备")
                bytes = RoomWire.packet(5, payload: Data(output.prefix(length)))
                bytes[7] = UInt8(version)
            }
            let events = try RoomWire.decode(bytes)
            guard events.count == 4, events[0] == .authorized, case .message(let line) = events[1], line.uid == 12,
                line.text == "你好",
                case .message(let comment) = events[2], comment.price == 32, events[3] == .withdrawal(["sc:1"])
            else { throw ClientError("直播协议解码") }
        }
        print("PASS · protobuf, invalid lengths, reverse, motion, BAS, plain/zlib/Brotli, super chat and withdrawals")
        if CommandLine.arguments.contains("--network") {
            let api = BiliService()
            let detail = try await api.detail("BV1YRxn6jE6e")
            let cid = detail.parts[0].id
            var combined = BarrageSegments()
            try await combined.fill(SegmentWindow(at: 0, duration: 647), api: api, cid: cid, aid: detail.aid)
            try check(combined.warnings.isEmpty, combined.warnings.joined(separator: " / "))
            let rows = await combined.combined()
            print("XML", combined.xml?.count ?? 0, "merged", rows.count)
            try check(rows.count >= (combined.xml?.count ?? 0), "去重后弹幕数量异常")
            for segment in [1, 2] {
                let entries = combined.segments[segment] ?? []
                print("segment", segment, entries.count, entries.first?.start ?? -1, entries.last?.start ?? -1)
                try check(!entries.isEmpty, "分段弹幕为空")
            }
            print("specials", combined.specials?.count ?? 0)
            let page = try await api.feed(.live, query: "", page: 1, cursor: nil, folder: nil, order: "totalrank")
            guard let entry = page.videos.first else { throw ClientError("没有直播间") }
            let room = String(entry.id.dropFirst(5))
            var authorized = false
            var messages = 0
            let live = Task {
                try await api.streamRoom(room, user: 0) { events in
                    if events.contains(.authorized) { authorized = true }
                    let count = events.filter {
                        if case .message = $0 { return true }
                        return false
                    }.count
                    messages += count
                }
            }
            try await Task.sleep(for: .seconds(CommandLine.arguments.contains("--heartbeat") ? 38 : 7))
            live.cancel()
            do { try await live.value } catch is CancellationError {} catch let err as URLError
                where err.code == .cancelled
            {}
            try check(authorized, "直播鉴权未成功")
            print("PASS · WSS authenticated and cancelled, messages", messages)
        }
    }
}
