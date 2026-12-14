import SwiftUI

private final class WorkspaceFixture: URLProtocol {
    static let avatar = "https://workspace.invalid/seed.png"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        guard request.httpMethod == "GET" else {
            client?.urlProtocol(self, didFailWithError: ClientError("测试会话禁止写入"))
            return
        }
        let data: Object
        switch url.lastPathComponent {
        case "nav":
            let key = "https://workspace.invalid/" + String(repeating: "a", count: 32) + ".png"
            data = ["wbi_img": ["img_url": key, "sub_url": key]]
        case "get_sessions":
            let args = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let group = args.contains(URLQueryItem(name: "session_type", value: "3"))
            let names = ["晚风电台", "小满同学", "北风工作室", "星河日记", "一起去旅行", "今天有云", "松间摄影社", "追光少年", "远山"]
            let messages = ["这是昨天说的那段音乐，周末一起听听吧。", "已经收到啦！", "我把海岸的画面剪成了一期视频，周末发出来。谢谢你分享的日落机位，我们下次再一起去拍好不好？"]
            let rows = names.enumerated().map { index, name -> Object in
                let msg: Object = ["content": ["content": messages[index % 3]], "msg_type": 1,
                                   "msg_seqno": index + 1, "timestamp": Int(Date().timeIntervalSince1970) - 730 * index]
                return ["talker_id": index + 10, "session_type": group ? 2 : 1, "last_msg": msg,
                        "account_info": ["name": name, "pic_url": index == 0 ? Self.avatar : "",
                                         "face": index == 2 ? Self.avatar : ""],
                        "group_name": name, "group_cover": index == 0 ? Self.avatar : "",
                        "is_top": index == 0 ? 1 : 0, "is_dnd": index == 2 ? 1 : 0,
                        "unread_count": index == 1 ? 4 : 0]
            }
            data = ["session_list": rows, "has_more": 0]
        case "cards":
            data = ["11": ["name": "小满同学", "face": Self.avatar], "12": ["name": "北风工作室", "face": ""]]
        case "fetch_session_msgs":
            let lines = ["周末去海边拍日出吗？", "好呀，我带上相机。", "那就早上六点在桥边集合吧，记得带件外套。"]
            data = ["messages": lines.enumerated().map { n, text -> Object in
                ["sender_uid": n == 1 ? 99 : 10, "msg_key": String(n + 10), "msg_seqno": n + 1, "msg_type": 1,
                 "content": ["content": text], "timestamp": Int(Date().timeIntervalSince1970) - 720 + 120 * n]
            }]
        case "reply":
            let row: Object = ["id": "41", "user": ["nickname": "晚风电台", "mid": 10, "avatar": Self.avatar],
                               "item": ["source_content": "新一期的视频发布了，谢谢你的建议！"]]
            data = ["items": [row], "cursor": ["is_end": 1]]
        case "unread": data = ["like": 18, "at": 2, "reply": 132, "sys_msg": 0]
        case "single_unread": data = ["follow_unread": 4, "dustbin_unread": 2]
        default: data = [:]
        }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

extension PanelCheck {
    // Session metadata and member cards only. Never log a name, an ID, a message or a URL.
    static func sessionAvatars(_ api: BiliService) async throws {
        let (rows, _) = try await api.sessionRows(.recent, cursor: "")
        guard !rows.isEmpty else { throw ClientError("无会话可验证") }
        let cards = try await api.chatMemberCards(rows.map(\.id))
        for var row in rows {
            row.applyChatCard(cards.object(row.id))
            guard !row.avatar.isEmpty else { throw ClientError("会话和资料卡均未返回头像") }
            do { _ = try await ImageStore.shared.loadBitmap(row.avatar, width: 96) }
            catch { throw ClientError("无法加载会话缩略图") }
        }
        print("PASS all first-page personal session avatars resolved and decoded")
    }

    static func workspacePages(_ main: NSWindow) async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [WorkspaceFixture.self]
        for (name, value) in ["DedeUserID": "99", "bili_jct": "fixture"] {
            cfg.httpCookieStorage?.setCookie(HTTPCookie(properties: [
                .domain: ".bilibili.com", .path: "/", .name: name, .value: value,
            ])!)
        }
        let service = BiliService(session: URLSession(configuration: cfg))
        let library = Library(api: service)
        library.account = Profile(name: "测试", avatar: "", mid: 99)
        library.presentation.attach(main, library: library)
        let image = CGContext(data: nil, width: 160, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        image.setFillColor(red: 0.3, green: 0.52, blue: 0.68, alpha: 1)
        image.fill(CGRect(x: 0, y: 0, width: 160, height: 96))
        image.setFillColor(red: 1, green: 0.83, blue: 0.56, alpha: 1)
        image.fillEllipse(in: CGRect(x: 61, y: 39, width: 38, height: 38))
        image.setFillColor(red: 0.15, green: 0.36, blue: 0.45, alpha: 1)
        image.fill(CGRect(x: 0, y: 0, width: 160, height: 31))
        for width in [96, 240] {
            ImageStore.shared.seedOriginal(image.makeImage()!, source: WorkspaceFixture.avatar, width: width)
        }
        func show(_ route: Route) throws -> ReadingPanel {
            library.show(route)
            guard let space = library.presentation.spaces.last, let panel = library.presentation.panel(for: space.id)
            else { throw ClientError("未打开页面") }
            return panel
        }
        func shot(_ window: NSWindow, _ label: String, _ width: CGFloat, _ height: CGFloat, dark: Bool = false) async throws {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(.init(width: width, height: height))
            window.center()
            try await Task.sleep(for: .milliseconds(380))
            try await featureShot(window.windowNumber, label)
            print("Captured", label, window.contentView!.bounds.size)
        }
        func click(_ window: NSWindow, x: CGFloat, top: CGFloat) async throws {
            let view = window.contentView!
            let position = view.convert(CGPoint(x: x, y: view.isFlipped ? top : view.bounds.height - top), to: nil)
            for event in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: event, location: position, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(140))
        }
        let model = PeopleModel(api: service)
        await model.load(.sessions, SocialAccount(library: library, user: 99), reset: true)
        guard model.error == nil, model.entries.prefix(3).map(\.avatar) == Array(repeating: WorkspaceFixture.avatar, count: 3),
              model.entries.last?.avatar == "", model.entries.first?.timestamp != nil
        else { throw ClientError("会话头像合并或时间解析异常") }
        let inbox = try show(.community(.sessions))
        try await shot(inbox, "inbox", 855, 570)
        try await click(inbox, x: 76, top: 135)
        try await shot(inbox, "inbox-unread", 855, 480, dark: true)
        try await click(inbox, x: 76, top: 206)
        try await shot(inbox, "inbox-groups", 755, 440)
        try await click(inbox, x: 76, top: 308)
        try await shot(inbox, "inbox-notice", 755, 440)
        try await click(inbox, x: 76, top: 99)
        try await shot(inbox, "inbox-compact", 390, 460, dark: true)
        try await close(inbox)
        let chat = try show(.chat(10, "晚风电台"))
        try await shot(chat, "chat", 520, 380)
        try await close(chat)
        let sample = Video(id: "BV0000000001", title: "海岸的清晨", cover: WorkspaceFixture.avatar, author: "晚风电台", duration: 512)
        let long = Video(id: "BV0000000002", title: "深入群山，去看冬日的第一场雪。自驾三千公里穿越高原，在海拔四千米的地方记录一天里的每一道光线。", author: "一个名字很长的创作者和他的朋友们", duration: 4932)
        library.queue = [sample, long, Video(id: "live:42", title: "直播间", author: "小满同学"), sample, long, sample]
        let queue = try show(.queue)
        try await shot(queue, "queue", 640, 510)
        try await shot(queue, "queue-compact", 390, 450, dark: true)
        try await click(queue, x: 327, top: 168)
        try check(library.queue.first?.id == long.id && library.queue.count == 6, "队列移到首位失败")
        try await click(queue, x: 359, top: 99)
        try check(library.queue.first?.id == sample.id && library.queue.count == 5, "移除首位失败")
        try await click(queue, x: 310, top: 26)
        try check(library.queue[1].id == long.id, "倒序后重复视频位置错误")
        try await click(queue, x: 355, top: 26)
        try check(library.queue.isEmpty, "清空播放队列失败")
        print("PASS queue duplicates, move to top, remove, reverse, clear")
        try await shot(queue, "queue-empty", 390, 245)
        try await close(queue)
        library.section = .live
        library.areas = ["网游","手游","单机游戏","虚拟主播","生活","知识","电台","赛事","音乐","娱乐","影视"].enumerated().map {
            StreamArea(id: String($0.offset+1), title: $0.element, children: [
                Folder(id: 11, title: "英雄联盟"), Folder(id: 12, title: "永劫无间"), Folder(id: 13, title: "守望先锋"),
                Folder(id: 14, title: "穿越火线"), Folder(id: 15, title: "最终幻想 XIV"), Folder(id: 16, title: "其他游戏")])
        }
        let live = ReadingPanel()
        live.present(Feed(library: library), title: "直播", kind: "fixture.live", size: .init(width: 965,height: 450), in: main)
        try await shot(live, "live", 960, 375)
        try await click(live, x: 241, top: 24)
        try check(library.category == "1" && library.span == "0", "直播分区切换失败")
        try await click(live, x: 174, top: 58)
        try check(library.span == "12", "直播子分区切换失败")
        try await shot(live, "live-area", 960, 375)
        try await shot(live, "live-compact", 390, 375, dark: true)
        try await click(live, x: 155, top: 24)
        try check(library.category == "following" && library.span == "0", "关注页没有清除原子分区")
        try await shot(live, "live-following", 390, 320)
        try await close(live)
        print("PASS workspace fixtures")
    }
}
