import Foundation
import AppKit
import WebKit

@main struct ContractCheck {
    static func check(_ condition: Bool, _ error: String) throws {
        if !condition { throw ClientError(error) }
    }
    @MainActor static func main() async {
        do {
            _ = NSApplication.shared
            if CommandLine.arguments.contains("--pointer") {
                NSApp.setActivationPolicy(.accessory)
                Task { @MainActor in
                    do {
                        NSApp.activate(ignoringOtherApps: true)
                        try await LoadingCheck.votes()
                        exit(0)
                    } catch {
                        print("FAIL", error.localizedDescription)
                        exit(1)
                    }
                }
                NSApp.run()
                return
            }
            NSApp.finishLaunching()
            if CommandLine.arguments.contains("--social") {
                try SocialCheck.run()
                print("PASS social contracts")
                return
            }
            if CommandLine.arguments.contains("--backup") {
                try backup()
                return
            }
            if CommandLine.arguments.contains("--navigation") {
                try await LoadingCheck.run()
                return
            }
            if CommandLine.arguments.contains("--signed-in") {
                let library = Library()
                await BiliService.shared.useWebSession(await library.webStore.httpCookieStore.allCookies())
                guard let user = try await BiliService.shared.account() else { throw ClientError("网页登录已失效") }
                library.account = user
                if CommandLine.arguments.contains("--following") {
                    try await LoadingCheck.readFollowing(library)
                    return
                }
                try await InboxCheck.read(library)
                try await RevisionCheck.read(owner: user.mid)
                return
            }
            if CommandLine.arguments.contains("--following") {
                try await LoadingCheck.following()
                return
            }
            if CommandLine.arguments.contains("--votes") {
                try await LoadingCheck.votes()
                return
            }
            try await account()
            try cast()
            try backup()
            try await WebDAVCheck.run()
            try await LoadingCheck.run()
            try await InboxCheck.run()
            try records()
            try SocialCheck.run()
            try await RevisionCheck.run()
            try branches()
            try ordering()
            print("PASS")
        } catch {
            print("FAILED", error.localizedDescription)
            exit(1)
        }
    }
    static func account() async throws {
        let api = BiliService()
        let user = 42
        let fake = ["SESSDATA": "fixture", "bili_jct": "fixture", "DedeUserID": "42"].map {
            HTTPCookie(properties: [
                .name: $0.key, .value: $0.value, .domain: ".bilibili.com", .path: "/", .secure: "TRUE",
            ])!
        }
        await api.useWebSession(fake)
        let words = "试验 & 空格+😀"
        let actions: [Interaction] = [
            .comment(11, 12, 13, words), .favorite([11, 12], [8, 9], [2]),
            .danmaku("BV1YRxn6jE6e", 98, 33010, words, 5, 255),
            .like(11, true), .coin(11, 2), .triple(11), .folder(nil, words, "", true, ""), .deleteLater([11, 12]),
            .privateMessage(65, words),
        ]
        for (i, action) in actions.enumerated() {
            let (path, fields) = try action.payload(user: user)
            let req = try await api.prepared(path, form: fields, user: user)
            let raw = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
            try check(req.httpMethod == "POST" && raw.contains("csrf=fixture"), "登录表单")
            if i == 0 {
                try check(
                    raw.contains("%26") && raw.contains("%2B") && raw.contains("root=12")
                        && raw.contains("parent=13"), "评论编码")
            }
            if i == 1 { try check(fields["resources"] == "11:2,12:2" && fields["del_media_ids"] == "2", "收藏夹修改") }
            if i == 2 {
                try check(fields["progress"] == "33010" && fields["mode"] == "5" && fields["msg"] == words, "弹幕单位")
            }
        }
        let part = Part(id: 99, name: "分集", duration: 180, episode: 12, bvid: "BV1YRxn6jE6e")
        let (_, progress) = try Interaction.progress(Video(id: "ss789", title: "test"), part, -1).payload(user: user)
        try check(
            progress["played_time"] == "-1" && progress["type"] == "4" && progress["sid"] == "789"
                && progress["epid"] == "12", "番剧心跳")
        let (path, body) = try PostChange.publish(words, "1000").body(user)
        let req = try await api.prepared(path, ["platform": "web"], user: user, json: body)
        let root = try JSONSerialization.jsonObject(with: req.httpBody!) as! Object
        try check(
            root.object("dyn_req").int("scene") == 4 && root.object("web_repost_src").text("dyn_id_str") == "1000"
                && req.url!.query?.contains("csrf=fixture") == true, "转发动态")
        for active in [43, 42] {
            if active == user { await api.useWebSession([]) }
            do {
                _ = try await api.prepared(path, user: active, json: body)
                throw ClientError("跨账号请求未被阻止")
            } catch let error as ClientError where error.message.contains("登录已失效") {}
        }
        print("offline requests: actions, progress, repost, account switching and sign-out OK")
    }
    @MainActor static func ordering() throws {
        let model = ManualOrder()
        model.rows = [1, 2, 3, 4].map { OrderItem(id: $0, title: String($0)) }
        model.move(3, to: 0)
        model.move(1, to: 3)
        try check(model.rows.map(\.id) == [4, 2, 3, 1], "手动排序")
        let (_, fields) = try Interaction.orderItems(31, model.changes).payload(user: 42)
        try check(fields["sort"] == "0:0:4:2,3:2:1:2" && fields["media_id"] == "31", "收藏排序协议")
        let (path, data) = try Interaction.uncollect(77, true).payload(user: 42)
        try check(path.hasSuffix("/season/unfav") && data["season_id"] == "77", "合集订阅")
        try check(
            Shelf(["type": 11, "id": 765], collected: true)?.season == false
                && Shelf(["type": 21, "id": 765], collected: true)?.season == true, "订阅分类")
        print("collection types, sort updates, unsubscribe payload OK")
    }

    static func cast() throws {
        let location = "http://192.168.1.8:3214/renderer.xml"
        let response = "HTTP/1.1 200 OK\r\nLOCATION: \(location)\r\n\r\n"
        try check(Receiver.location(response, from: "192.168.1.8")?.absoluteString == location, "SSDP 设备地址")
        try check(Receiver.location(response, from: "192.168.1.7") == nil, "SSDP 源地址校验")
        let xml =
            "<root xmlns='urn:schemas-upnp-org:device-1-0'><device><friendlyName>TV</friendlyName><serviceList><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/remote</controlURL></service></serviceList></device></root>"
        let receiver = try Receiver.parse(Data(xml.utf8), at: URL(string: location)!)
        let req = receiver.command(
            "SetAVTransportURI", values: ["CurrentURI": "https://example.invalid/demo?a=1&b=2"])
        try check(
            receiver.name == "TV" && req.url!.path == "/remote"
                && String(decoding: req.httpBody!, as: UTF8.self).contains("&amp;b=2"), "投屏参数")
        print("SSDP and AVTransport fixtures OK")
    }

    static func backup() throws {
        let suite = "local.piliplus.contract." + UUID().uuidString
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        d.set(true, forKey: "incognito")
        d.set("only-local", forKey: "identity")
        d.set(true, forKey: "syncProgress")
        d.set(8.5, forKey: "bulletDuration")
        d.set(false, forKey: "pullToRefresh")
        d.set(40.0, forKey: "refreshDisplacement")
        let result = try SettingsArchive.encode(from: d)
        let body = String(decoding: result, as: UTF8.self)
        try check(!body.contains("only-local") && !body.contains("syncProgress"), "设置备份隐私")
        d.set(1, forKey: "bulletDuration")
        d.set(true, forKey: "pullToRefresh")
        d.removeObject(forKey: "refreshDisplacement")
        try SettingsArchive.restore(result, into: d)
        try check(!d.bool(forKey: "pullToRefresh") && d.double(forKey: "refreshDisplacement") == 40,
                  "未恢复下拉刷新开关或指示器高度")
        try check(d.double(forKey: "bulletDuration") == 8.5 && d.bool(forKey: "incognito"), "恢复设置")
        let wrong = SettingsArchive(version: 1, toggles: [:], numbers: ["bulletDuration": -2], strings: [:])
        do {
            try SettingsArchive.restore(JSONEncoder().encode(wrong), into: d)
            throw ClientError("接受了无效的偏好设置")
        } catch let error as ClientError where error.message.contains("不兼容") {}
        try check(d.double(forKey: "bulletDuration") == 8.5, "设置不应部分写入")
        let legacy = Data(
            #"{"setting":{"refreshDisplacement":20,"showSeekPreview":false,"showDmChart":true,"enableShowDanmaku":true,"danmakuDuration":100,"saveReply":true,"superResolutionType":2,"identity":"other","syncProgress":false},"video":{"playSpeedDefault":3.0}}"#
                .utf8)
        try SettingsArchive.restore(legacy, into: d)
        try check(
            d.double(forKey: "speed") == 3 && d.integer(forKey: "animeShader") == 2 && d.bool(forKey: "showEnergy")
                && d.bool(forKey: "bullets") && d.double(forKey: "refreshDisplacement") == 20, "旧版配置映射")
        try check(
            d.string(forKey: "identity") == "only-local" && d.bool(forKey: "syncProgress")
                && d.double(forKey: "bulletDuration") == 8.5, "导入时覆盖了不兼容的字段")
        print("settings roundtrip, exclusions, invalid archive rejected OK")
    }

    static func branches() throws {
        var vars = [String: Double]()
        let options: [Object] = [
            [
                "option": "A", "cid": 12, "id": 3, "condition": "$score >= 2 && $score < 4",
                "native_action": "$score=$score*2+1", "is_default": 1,
            ],
            ["option": "B", "cid": 10, "id": 8, "condition": "$score == 1"],
        ]
        let data: Object = [
            "hidden_vars": [["id_v2": "$score", "value": 2]],
            "edges": ["questions": [["start_time_r": 2000, "end_time_r": 5000, "choices": options]]],
        ]
        let rows = try StoryQuestion.parse(data, values: &vars)
        try check(
            rows.count == 1 && rows[0].choices.count == 1 && rows[0].automatic?.values["$score"] == 5
                && vars["$score"] == 2, "剧情选择和变量")
        try check(
            rows[0].active(time: 3, duration: 9, ended: false) && !rows[0].active(time: 6, duration: 9, ended: false),
            "剧情时间窗口")
        var extended = vars
        func question(_ code: String) -> Object {
            let entry: Object = ["native_action": code, "x": 333.5, "y": 187.5, "id": 9, "cid": 88]
            return ["edges": ["questions": [["choices": [entry], "start_time": 0, "end_time": 1600]]]]
        }
        let extra = try StoryQuestion.parse(
            question("$score += ($score>1 ? 5:0);$score++;$score/=2"), values: &extended)
        let option = extra.first?.automatic
        let point = option?.location(in: CGSize(width: 800, height: 800), video: CGSize(width: 1920, height: 1080))
        try check(
            extra[0].active(time: 0.2, duration: 12, ended: false) && option?.values["$score"] == 4
                && point == CGPoint(x: 400, y: 400) && extended == vars, "互动选区和复合赋值")
        for invalid in ["$x=5", "$score/=0", "$score=window.alert(1)"] {
            try check((try? StoryQuestion.parse(question(invalid), values: &extended)) == nil, "非法剧情条件")
        }
        let ai = Subtitle(generated: true, id: "a", name: "auto")
        let manual = Subtitle(id: "b", name: "manual")
        try check(
            Subtitle.preferred([ai, manual], mode: 1, muted: false)?.id == "b"
                && Subtitle.preferred([ai], mode: 3, muted: true)?.id == "a"
                && Subtitle.preferred([ai], mode: 3, muted: false) == nil
                && Subtitle.preferred([ai], mode: 2, muted: true) == nil, "默认字幕选择")
        let raw: Object = ["segment": [0.0, 3.0], "UUID": "id", "category": "sponsor", "actionType": "skip"]
        let marks = [raw].compactMap(SponsorMark.parse)
        try check(
            SponsorMark.selected(marks, categories: "sponsor").count == 1
                && SponsorMark.selected(marks, categories: "intro").isEmpty, "片段分类")
        let legacy = Data(
            #"[{"id":"54","type":1,"oid":"777","root":0,"mid":"88","content":{"message":"test"},"ctime":"1610000000"}]"#
                .utf8)
        let messages = try ReplyArchive.decode(legacy, user: 88)
        try check(messages.first?.message == "test" && messages.first?.id == 54, "导入评论")
        try check((try? ReplyArchive.decode(legacy, user: 89)) == nil, "其他账号的评论")
        print("story timing and conditions, segment filters, account-scoped legacy comments OK")
    }

    static func records() throws {
        let old = Data(
            #"{"id":"BV1YRxn6jE6e","title":"Example","cover":"","author":"UP","views":1,"duration":300,"resume":77,"cid":10}"#
                .utf8)
        let entry = try JSONDecoder().decode(Video.self, from: old)
        try check(entry.resume == 77 && entry.cid == 10, "旧版播放记录")
        let row = Video(
            ["history": ["bvid": "BV1YRxn6jE6e", "oid": 53, "cid": 99], "title": "sample", "progress": 42] as Object)
        try check(row?.aid == 53 && row?.resume == 42 && row?.cid == 99, "云端历史字段")
        let audio = Video(
            [
                "type": 12, "id": 555, "cnt_info": ["play": 100], "title": "example",
                "upper": ["mid": 33, "name": "Artist"],
            ] as Object)
        try check(audio?.id == "au:555" && audio?.mid == 33 && audio?.aid == nil, "收藏音频不得作为视频处理")
        print("local history, cloud history and audio favorite fixtures OK")
    }
}
