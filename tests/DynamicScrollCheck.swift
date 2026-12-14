import AppKit
import SwiftUI

extension PagingCheck {
    static func dynamicScroll() async throws {
        if CommandLine.arguments.contains("--video-cards") {
            try await videoCards()
            return
        }
        if CommandLine.arguments.contains("--creators") {
            try await creatorFeed()
            return
        }
        let target = "https://www.bilibili.com/video/BV1YRxn6jE6e"
        let attach: Object = ["ugc": ["title": "摘要卡", "jump_url": target]]
        let original: Object = ["modules": ["module_dynamic": ["additional": attach]]]
        guard let post = Post(["id_str": "1", "orig": original]) else { throw ClientError("缺少转发样例") }
        let duplicate = ArticleReference("ugc", ["title": "视频", "jump_url": target + "?from=test"])
        let unique = ArticleReference("common", ["title": "另一张附卡"])
        let parts = post.readingOrder([
            .paragraph("第一段"), .reference(duplicate), .reference(unique), .image("photo"), .paragraph("最后一段")
        ])
        guard parts.count == 4, case .paragraph("第一段") = parts[0], case .image("photo") = parts[1],
              case .paragraph("最后一段") = parts[2], case .reference(unique) = parts[3] else {
            throw ClientError("动态附卡未去重或正文顺序改变")
        }
        print("PASS forwarded attachment, full article order and card deduplication")

        let library = Library()
        library.section = .subscriptions
        library.account = Profile(name: "Fixture", avatar: "", mid: 42)
        let posts = PostModel()
        func row(_ id: Int) -> Post {
            let images: [Object] = (0..<(id % 10)).map { ["url": "fixture:\(id)-\($0)"] }
            let opus: Object = ["pics": images, "summary": ["text": String(repeating: "正文 \(id)\n", count: 1 + id % 6)]]
            let content: Object = ["major": ["opus": opus], "additional": attach]
            return Post(["id_str": String(id), "modules": ["module_author": ["name": "作者"], "module_dynamic": content]])!
        }
        posts.items = (0..<70).map(row)
        if CommandLine.arguments.contains("--dynamic-timing") {
            try await measureTimeline(library, posts)
            return
        }
        let window = host(ScrollViewReader { _ in DynamicView(library: library, mid: nil, following: posts) })
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(320))
        guard let scroll = find(window.contentView!), let content = scroll.documentView else {
            throw ClientError("未挂载动态列表")
        }
        let limit = content.bounds.height - scroll.contentView.bounds.height
        try check(limit > 3000, "动态列表过短")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: limit * 0.21))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(400))
        let initial = scroll.contentView.bounds.minY
        var movement: CGFloat = 0
        for i in 0..<6 {
            window.makeFirstResponder(i.isMultiple(of: 2) ? scroll : nil)
            posts.busy = i.isMultiple(of: 2)
            if i == 2 { posts.items += (70..<80).map(row) }
            try await Task.sleep(for: .milliseconds(80))
            movement = max(movement, abs(scroll.contentView.bounds.minY - initial))
        }
        print("dynamic position", initial, "max change", movement, "points")
        try check(initial > 100 && movement < 2, "改变焦点、加载状态或续页时动态跳动")
        print("PASS dynamic feed focus, loading and append")
        let anchor = posts.visiblePost
        func visibleAlbums(_ view: NSView) -> [String: CGFloat] {
            var result = [String: CGFloat]()
            if let album = view as? TimelineAlbum.Album, !album.visibleRect.isEmpty, let id = album.sources.first {
                result[id] = album.convert(album.bounds,to:nil).minY
            }
            for child in view.subviews { result.merge(visibleAlbums(child)) { first, _ in first } }
            return result
        }
        let before = visibleAlbums(content)
        posts.items.insert(contentsOf: (100..<103).map(row), at:0)
        try await Task.sleep(for: .milliseconds(450))
        let delta = scroll.contentView.bounds.minY - initial
        let after = visibleAlbums(content)
        let shifts = before.compactMap { key, y in after[key].map { abs($0-y) } }
        print("prepend anchor",anchor ?? "-",posts.visiblePost ?? "-","scroll change",delta,"album shifts",shifts)
        try check(anchor != nil && anchor == posts.visiblePost && !shifts.isEmpty && shifts.allSatisfy { $0 < 2 },
                  "新增动态后原来的位置丢失")
        posts.revealNewPosts()
        try await Task.sleep(for: .milliseconds(300))
        try check(posts.visiblePost == "100", "点击新动态后未返回首行")
        print("PASS prepending preserves the same dynamic and offset, explicit jump to latest")
    }
}

extension PagingCheck {
    // Read public display fields from the signed-in feed; no identifiers or titles in logs.
    private static func videoCards() async throws {
        let library = Library()
        let api = BiliService.shared
        await api.useWebSession(await library.webStore.httpCookieStore.allCookies())
        guard try await api.account() != nil else { throw ClientError("请先登录") }
        let data = try await api.socialFeed(tab: "video")
        var count = 0, compact = 0, both = 0, labels = 0
        for row in data.items("items") {
            let archive = row.object("modules").object("module_dynamic").object("major").object("archive")
            guard !archive.isEmpty else { continue }
            guard let card = Post(row)?.videoCard else { throw ClientError("视频未被识别") }
            let stat = archive.object("stat")
            if archive.int("stat_hidden") == 0 && !stat.text("play").isEmpty && !stat.text("danmaku").isEmpty {
                try check(card.plays != nil && card.danmaku != nil, "统计缺失")
                both += 1
            }
            if let plays = card.plays, plays.contains("万") {
                try check(plays == stat.text("play"), "站点已缩写的播放量被改写")
                compact += 1
            }
            let badge = archive.object("badge").text("text")
            let exclusive = row.object("basic").int("is_only_fans") == 1 || archive.int("is_charging_arc") == 1
            let expected = badge == "投稿视频" || badge.isEmpty ? (exclusive ? "充电专属" : nil) : badge
            try check(card.badge == expected, "提示未保留")
            if card.badge != nil { labels += 1 }
            if !archive.text("duration_text").isEmpty { try check(card.video.duration > 0, "时长缺失") }
            count += 1
        }
        try check(count > 0, "关注视频中没有可测试的投稿")
        print("PASS signed-in video cards", count, "both statistics", both, "compact plays", compact, "badges", labels)
    }

    // ./build.sh paging --signed-in --dynamic-scroll --creators
    // Read-only. No account or creator identifiers are printed.
    private static func creatorFeed() async throws {
        let library = Library()
        let api = BiliService.shared
        await api.useWebSession(await library.webStore.httpCookieStore.allCookies())
        guard let user = try await api.account() else { throw ClientError("请先登录") }
        library.account = user
        library.section = .subscriptions
        let feed = PostModel()
        await feed.load(mid: nil, reset: true)
        let people = feed.creators
        let limit = Date().addingTimeInterval(10)
        while people.busy && Date() < limit { try await Task.sleep(for: .milliseconds(50)) }
        if let error = feed.error ?? people.error { throw ClientError(error) }
        let count = people.items.count
        guard let creator = people.items.first else { throw ClientError("没有可测试的关注用户") }
        if people.more {
            await people.load(nil)
            if let error = people.error { throw ClientError(error) }
            try check(people.items.count > count && Set(people.items.map(\.mid)).count == people.items.count,
                      "作者续页缺失或重复")
        }
        print("PASS creators", count, "to", people.items.count, "live", people.live.count)
        if !people.more, people.directoryPage != nil {
            await people.loadCreators(owner: user.mid)
            if let error = people.error { throw ClientError(error) }
            try check(!people.directory.isEmpty, "已加载的活跃作者未能接续完整关注名单")
            print("PASS following directory", people.directory.count)
        }
        await feed.selectCreator(creator)
        if let error = feed.error { throw ClientError(error) }
        try check(feed.selectedCreator?.mid == creator.mid && !feed.items.isEmpty &&
                  feed.items.allSatisfy { $0.mid == creator.mid }, "作者筛选未生效")
        let first = feed.items.count
        if feed.more {
            await feed.load(mid: nil, reset: false)
            if let error = feed.pageError { throw ClientError(error) }
            try check(feed.items.count > first && feed.items.allSatisfy { $0.mid == creator.mid },
                      "作者动态续页与筛选不符")
        }
        print("PASS creator feed", first, "to", feed.items.count)
        await feed.selectCreator(nil)
        if let error = feed.error { throw ClientError(error) }
        try check(feed.selectedCreator == nil && !feed.items.isEmpty, "未返回全部关注")
        print("PASS returned to mixed feed")
    }
}

// Exercise the real SwiftUI hit targets in a fixed-size fixture, without
// mounting a presenter, playing media, or sending any action to an account.
extension PagingCheck {
    static func dynamicTaps() async throws {
        if CommandLine.arguments.contains("--rich-links") {
            try await richLinks()
            return
        }
        let library = Library()
        let posts = PostModel()
        let content: Object = [
            "desc": ["text": "正文测试"],
            "major": ["draw": ["items": [["src": "fixture:photo"]]]],
        ]
        posts.items = [Post(["id_str": "135", "basic": ["comment_type": 17, "comment_id_str": "135"],
            "modules": ["module_author": ["mid": 32, "name": "作者", "pub_time": "昨天"],
                        "module_dynamic": content]])!]
        let window = host(DynamicView(library: library, mid: nil, following: posts)
            .background(Color.white).environment(\.colorScheme, .light))
        window.makeKeyAndOrderFront(nil)
        defer {
            library.presentation.closeAll()
            window.orderOut(nil)
        }
        try await Task.sleep(for: .milliseconds(300))
        func clickRow(_ x: Int, _ y: Int) async throws -> Route? {
            for space in library.presentation.spaces { library.presentation.close(space.id) }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 740 - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                // The gallery gets its owner from NSApp.currentEvent, which
                // is set when AppKit dequeues the event in this test app.
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(70))
            try check(library.presentation.spaces.count <= 1, "一次点击触发多个窗口")
            return library.presentation.spaces.last?.route
        }
        for point in [(32, 72), (68, 72)] {
            guard case .author(32)? = try await clickRow(point.0, point.1) else { throw ClientError("作者入口被遮挡") }
        }
        guard case .dynamicDetail("135", false)? = try await clickRow(35, 104) else { throw ClientError("正文未打开详情") }
        for (x, y) in [(780, 72), (780, 101), (782, 119), (780, 299), (420, 311)] {
            guard case .dynamicDetail("135", false)? = try await clickRow(x, y) else {
                throw ClientError("动态空白未打开详情 \(x),\(y)")
            }
        }
        guard case .dynamicDetail("135", true)? = try await clickRow(123, 299) else { throw ClientError("评论入口被遮挡") }
        guard case .dynamicDetail("135", false)? = try await clickRow(780, 210), ReadingPanel.openWindows.isEmpty else {
            throw ClientError("配图右侧留白未单独打开动态详情")
        }
        guard case nil = try await clickRow(100, 184), ReadingPanel.openWindows.count == 1,
              let gallery = ReadingPanel.openWindows.first, gallery.isVisible, gallery.title == "查看图片" else {
            throw ClientError("点击配图未单独打开图片窗口")
        }
        print("PASS avatar, name, caption, gallery, whitespace and comment icon isolated")
        window.makeKeyAndOrderFront(nil)
        let photos: [Object] = [["url": "fixture:first", "width": 540], ["url": "fixture:second", "width": 812]]
        let quoted: Object = ["id_str": "126", "modules": [
            "module_author": ["name": "原作者", "mid": 90],
            "module_dynamic": ["major": ["opus": ["pics": photos]]]]]
        for id in ["136", "137"] {
            let item = Post(["id_str": id, "modules": ["module_author": ["mid": 32, "name": "作者"]],
                             "orig": quoted])!
            try check(item.pictureWidths == [540, 812], "转发动态没有保留原图宽度")
            posts.items = [item]
            try await Task.sleep(for: .milliseconds(190))
            guard let album = window.inputView(TimelineAlbum.Album.self), album.frame.width > 480 else {
                throw ClientError("转发的图片右侧没有可点击区域")
            }
            for p in [NSPoint(x: album.bounds.maxX - 20, y: 70), NSPoint(x: 158, y: 70),
                      NSPoint(x: album.bounds.maxX - 150, y: -23)] {
                let pt = album.convert(p, to: nil)
                guard case .dynamicDetail(let target, false)? = try await clickRow(Int(pt.x), Int(740 - pt.y)),
                      target == id, ReadingPanel.openWindows.count == 1 else {
                    throw ClientError("转发动态留白没有单独打开当前动态 \(p)")
                }
            }
        }
        print("PASS reposts reusing the same pictures open the current post")
        let cover = "https://fixture.invalid/timeline.jpg"
        let bitmap = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.setFillColor(red: 0.2, green: 0.36, blue: 0.72, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        bitmap.setFillColor(red: 0.02, green: 0.63, blue: 0.55, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 320, height: 90))
        ImageStore.shared.seedOriginal(bitmap.makeImage()!, source: cover, width: 320)
        let archive: Object = ["bvid": "BV0000000000", "title": "视频标题测试", "duration_text": "0:32", "pic": cover,
                               "stat": ["play": "4.2万", "danmaku": "987"], "badge": ["text": "充电专属"]]
        posts.items = [Post(["id_str": "138", "modules": ["module_author": ["mid": 32, "name": "作者"],
            "module_dynamic": ["desc": ["text": "视频配文"], "major": ["archive": archive]]]])!]
        try await Task.sleep(for: .milliseconds(250))
        let item = posts.items[0]
        try check(item.videoCard?.plays == "4.2万" && item.videoCard?.danmaku == "987" &&
                  item.videoCard?.badge == "充电专属" && item.video?.duration == 32, "动态视频信息不完整")
        if let directory = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"], let root = window.contentView {
            let rect = NSRect(x: 0, y: root.isFlipped ? 0 : 486, width: 500, height: 254)
            let image = root.bitmapImageRepForCachingDisplay(in: rect)!
            root.cacheDisplay(in: rect, to: image)
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("dynamic-video.png"))
        }
        try check(!TimelineCard.supports(item, owner: nil, disputes: false), "视频应沿用完整的播放卡片")
        try check(item.video?.cover == cover, "封面未保留")
        for (x, y) in [(690, 148), (420, 72), (930, 103)] {
            guard case .dynamicDetail("138", false)? = try await clickRow(x, y) else {
                throw ClientError("视频动态右侧未打开详情 \(x),\(y)")
            }
        }
        print("PASS video metadata and whitespace")
        guard case .dynamicDetail("138", false)? = try await clickRow(35, 104) else { throw ClientError("视频配文未打开详情") }
        guard case .playback(let selected, nil)? = try await clickRow(179, 148), selected.id == item.video?.id else {
            throw ClientError("点击视频标题没有打开对应视频")
        }
        let route = try await clickRow(81, 156)
        guard case .playback(let video, nil)? = route else { throw ClientError("点击视频封面未打开播放窗口") }
        try check(video.id == "BV0000000000" && gallery.isVisible, "点击播放图标未选中正确视频或覆盖了图片")
        print("PASS title and cover open the video, caption opens the discussion while gallery remains open")
        let forwarded = Post(["id_str":"139", "orig":["id_str":"138", "modules":[
            "module_dynamic":["major":["archive":archive]]]]])!
        try check(forwarded.videoCard?.plays == "4.2万" && forwarded.videoCard?.badge == "充电专属",
                  "转发未采用原视频统计")
        let hidden = PostVideo(video, info: ["stat": ["play":"123", "danmaku":99], "stat_hidden":1])
        try check(hidden.plays == nil && hidden.danmaku == nil, "显示了隐藏统计")
        let url = "https://www.bilibili.com/video/BV0000000000?p=2&t=13"
        let additional: Object = ["ugc":["title":"附加视频", "jump_url":url,"desc_second":"2万播放 · 66弹幕"]]
        posts.items = [Post(["id_str":"140", "modules":["module_author":["name":"作者"],
            "module_dynamic":["desc":["text":"图文配文"], "additional":additional]]])!]
        try await Task.sleep(for: .milliseconds(240))
        guard case .playback(let extra, nil)? = try await clickRow(179, 148),
              extra.partIndex == 2, extra.resume == 13 else { throw ClientError("附卡没有正确跳转到指定分 P 或进度") }
        print("PASS repost metadata, hidden statistics and video attachment title with p/t")
        try await chargedPosts(posts, clickRow)
        try await repost(library, posts, window, clickRow)
    }

    private static func chargedPosts(_ posts: PostModel, _ click: (Int, Int) async throws -> Route?) async throws {
        func row(_ major: Object) -> Object {
            ["id_str": "142", "basic": ["is_only_fans": true], "modules": [
                "module_author": ["mid": 35, "name": "原作者"],
                "module_dynamic": ["desc": ["text": "视频配文"], "major": major]]]
        }
        let archive: Object = ["aid": 170001, "title": "专属视频", "stat_hidden": 1, "stat": ["view": 123]]
        let original = row(["archive": archive])
        let forwarded = Post(["id_str": "143", "orig": original])!
        let card = forwarded.original?.videoCard
        try check(card?.video.id == "BV17x411w7KC" && card?.badge == "充电专属" && card?.video.mid == 35 &&
                  card?.plays == nil && card?.video.views == 0 && forwarded.segment.videoCard == nil,
                  "转发充电视频的作者、标志或隐藏统计有误")
        let common: Object = ["title": "专属视频测试", "cover": "//i0.hdslb.com/example.jpg", "desc1": "充电可看",
                              "jump_url": "//www.bilibili.com/video/BV0000000002?p=3&t=12", "duration_text": "3:21"]
        let post = Post(row(["upower_common": common]))!
        try check(post.videoCard?.badge == "充电专属" && post.videoCard?.subtitle == "充电可看" &&
                  post.video?.duration == 201 && post.video?.cover == "https://i0.hdslb.com/example.jpg" &&
                  post.segment.accessCard == nil && post.metadata.matchText.contains("专属视频测试"), "充电卡片信息不全")
        posts.items = [post]
        try await Task.sleep(for: .milliseconds(240))
        guard case .playback(let selected, nil)? = try await click(179, 148),
              selected.id == "BV0000000002", selected.partIndex == 3, selected.resume == 12
        else { throw ClientError("充电视频未打开对应分 P") }
        let button: Object = ["text": "查看充电", "jump_url": "//www.bilibili.com/h5/upower/"]
        let blocked = Post(row(["blocked": ["title": "充电专属", "hint_message": "充电后可见", "button": button]]))!
        try check(blocked.video == nil && blocked.segment.accessCard?.hint == "充电后可见" &&
                  blocked.segment.accessCard?.destination?.absoluteString == "https://www.bilibili.com/h5/upower/",
                  "受限动态缺少站点提示或入口")
        posts.items = [blocked]
        try await Task.sleep(for: .milliseconds(160))
        for (x, y) in [(610, 148), (80, 163), (35, 152)] {
            guard case .dynamicDetail("142", false)? = try await click(x, y) else {
                throw ClientError("充电提示未打开详情 \(x),\(y)")
            }
        }
        let notice = Post(row(["upower_common": ["id_str": "170001", "title": "活动", "jump_url": "//example.com/"]]))!
        try check(notice.video == nil && notice.segment.accessCard?.destination == nil, "把活动 ID 当作视频或跳到站外")
        print("PASS charged archive, repost ownership, upower video target, locked notice and official link")
    }

    private static func repost(_ library: Library, _ posts: PostModel, _ window: NSWindow,
                               _ click: (Int, Int) async throws -> Route?) async throws {
        let user: Object = ["type": "RICH_TEXT_NODE_TYPE_AT", "rid": "43", "orig_text": "松间月：", "vip": ["status":1]]
        let message: Object = ["type": "RICH_TEXT_NODE_TYPE_TEXT", "text":"这条路线适合周末慢慢逛。"]
        let featured: Object = ["type": 1, "desc": ["text": message.text("text"), "rich_text_nodes": [user, message]]]
        let missing: Object = ["type": 1, "desc": ["text":"欢迎来玩！", "rich_text_nodes":[message, user]]]
        let modules: Object = [
            "module_author":["mid": 40, "name": "云上散步", "pub_time": "刚刚"],
            "module_dynamic":["desc": ["text": "我也想去这里走走。"]],
            "module_interaction":["items":[featured]]]
        let original: Object = ["module_author": ["mid": 41, "name":"南山巡游记", "pub_time":"昨天下午"],
            "module_dynamic": ["desc": ["text":"周末沿着老街散步，走到江边正好赶上落日。"],
                               "major": ["archive":["bvid":"BV0000000001", "title":"在江边追一场日落",
                                                    "duration_text":"03:42", "stat":["play":"3.1万", "danmaku":"78"]]]]]
        let row = Post(["id_str":"147","modules":modules,"orig":["id_str":"146","modules":original]])!
        let reply = row.metadata.interactions.first
        try check(reply?.author == "松间月" && reply?.mid == 43 && reply?.vip == true &&
                  reply?.text == message.text("text") && PostInteraction(missing)?.author == "",
                  "精华评论昵称、会员或正文中的提及解析错误")
        try check(row.original?.videoCard?.video.id == "BV0000000001" && row.segment.videoCard == nil &&
                  row.segment.text == "我也想去这里走走。" && row.original?.text.hasSuffix("落日。") == true,
                  "转发与原动态内容混淆")
        posts.items = [row]
        try await Task.sleep(for: .milliseconds(250))
        func snapshot(_ view: NSWindow, _ file: String) throws {
            guard let directory = ProcessInfo.processInfo.environment["PILI_REPOST_SNAPSHOTS"],
                  let root = view.contentView else { return }
            let rect = NSRect(x: 0, y: root.isFlipped ? 0 : 328, width: root.bounds.width, height: 412)
            let image = root.bitmapImageRepForCachingDisplay(in: rect)!
            root.cacheDisplay(in: rect, to: image)
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent(file + ".png"))
        }
        var featuredModules = modules
        featuredModules["module_dynamic"] = ["desc":["text":"周末沿江散步，欢迎大家分享路线。"], "topic":["id":77,"name":"周末旅行"] as Object] as Object
        let compact = Post(["id_str":"148","modules":featuredModules])!
        try check(TimelineCard.supports(compact, owner:nil, disputes:false), "图文没有使用原生布局")
        posts.items = [compact]
        try await Task.sleep(for:.milliseconds(180))
        try snapshot(window, "topic-interaction")
        guard case .author(43)? = try await click(40, 130),
              case .dynamicDetail("148", false)? = try await click(119, 130)
        else { throw ClientError("图文精华评论昵称或正文点击目标有误") }
        let mentioned: Object = ["type": "RICH_TEXT_NODE_TYPE_AT", "rid": 88, "text": "@一起散步"]
        let other: Object = ["type": "RICH_TEXT_NODE_TYPE_AT", "rid": 89, "text": "@一起散步"]
        let twins = PostInteraction(["type": 1, "desc": ["text": "@一起散步@一起散步",
            "rich_text_nodes": [user, mentioned, other]]])
        try check(twins?.captionLine?.runs.compactMap { $0.link?.lastPathComponent } == ["88", "89"],
                  "精华评论里两个同名提及被合并")
        let feature: Object = ["type": 1, "desc": ["text": "松间月：@一起散步 周日去吗？",
            "rich_text_nodes": [user, mentioned, ["type": "RICH_TEXT_NODE_TYPE_TEXT", "text": " 周日去吗？"]]]]
        featuredModules["module_interaction"] = ["items": [feature]]
        posts.items = [Post(["id_str": "149", "modules": featuredModules])!]
        try await Task.sleep(for: .milliseconds(160))
        try snapshot(window, "featured-mention")
        guard case .author(43)? = try await click(40, 130), case .author(88)? = try await click(112, 130),
              case .dynamicDetail("149", false)? = try await click(175, 130)
        else { throw ClientError("精华评论中的 @ 用户和作者未独立响应") }
        print("PASS featured author, body @ and ordinary text")
        posts.items = [row]
        try await Task.sleep(for:.milliseconds(180))
        try snapshot(window, "repost")
        guard case .author(41)? = try await click(91, 142),
              case .dynamicDetail("147", false)? = try await click(101, 171),
              case .playback(let video, nil)? = try await click(198, 214), video.id == "BV0000000001",
              case .author(43)? = try await click(40, 290),
              case .dynamicDetail("147", false)? = try await click(116, 290)
        else { throw ClientError("原作者、转发正文、视频或精华评论点击目标有误") }
        print("PASS original author, original text, media, featured author and comment body hit targets")
        let full = PostReading(dynamic: row.id, body: [
            .paragraph("我也想去这里走走。"), .heading("沿江漫步"), .paragraph("完整的原动态正文。")], originalStart: 1)
        let model = PostModel()
        model.items = [row]
        model.fullBody = full
        let detail = host(DynamicView(library: library, mid: nil, initialID: row.id, following: model)
            .background(Color.white).environment(\.colorScheme, .light))
        try await Task.sleep(for: .milliseconds(280))
        try snapshot(detail, "repost-detail")
        detail.orderOut(nil)
        window.makeKeyAndOrderFront(nil)
        print("PASS repost caption and original media isolated, featured commenter identity and mention handling")
    }
}

extension PagingCheck {
    private static func richLinks() async throws {
        let bv = "BV1YRxn6jE6e"
        let url = "https://www.bilibili.com/video/" + bv + "?p=2&t=31"
        let nodes: [Object] = [
            ["type": "RICH_TEXT_NODE_TYPE_TEXT", "text": "普通正文  "],
            ["type": "RICH_TEXT_NODE_TYPE_TOPIC", "text": "#话题#", "rid": "8"],
            ["type": "RICH_TEXT_NODE_TYPE_LOTTERY", "text": "互动抽奖", "rid": "9999"],
            ["type": "RICH_TEXT_NODE_TYPE_BV", "text": "视频标题", "rid": bv, "jump_url": url],
            ["type": "RICH_TEXT_NODE_TYPE_WEB", "text": "网页链接", "jump_url": "https://example.com"],
            ["type": "RICH_TEXT_NODE_TYPE_AT", "text": "被提到的朋友", "rid": 781],
            ["type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@同行", "jump_url": "bilibili://space/782"]
        ]
        let content: Object = ["desc": ["rich_text_nodes": nodes]]
        let original: Object = ["id_str": "72", "modules": ["module_dynamic": content]]
        guard let line = Post(["id_str": "73", "orig": original])?.original?.captionLine else {
            throw ClientError("未解析原动态链接")
        }
        try check(line.runs.count == nodes.count && line.runs[3].value == "▶ 视频标题" &&
                  !line.runs[3].needsVideoTitle && line.runs[4].link?.host == "example.com", "链接丢失或视频未显示标题")
        let rich: Object = ["text": ["nodes": nodes.map { ["rich": $0] }]]
        let article = try CatalogArticle(["dyn_id_str": "72", "opus": ["content": ["paragraphs": [rich]]]])
        guard case .styled(let detail) = article.body.first else { throw ClientError("图文详情丢失链接") }
        try check(detail.runs.map(\.link) == line.runs.map(\.link), "摘要和正文目标不一致")
        try check(line.runs[5].value == "@被提到的朋友" && line.runs[5].link?.lastPathComponent == "781"
                  && line.runs[6].value == "@同行" && line.runs[6].link?.lastPathComponent == "782",
                  "提及文本或 UID 解析错误")
        let plain = PostLinks.plain(ArticleRun(value: "邮件 a@example.com  你好 @山水之间！"))
        try check(plain.compactMap(\.link).count == 1 && plain[1].value == "@山水之间", "误把邮箱当作昵称")
        let raw = PostLinks.plain(ArticleRun(value: "#话题# 看 " + url + "，保留文字"))
        try check(raw.count == 4 && raw[2].needsVideoTitle && raw[0].postTopic?.name == "话题", "纯文字链接未识别")
        try check(PostLinks.video(URL(string: "https://example.com/video/" + bv)!) == nil, "外链被误判为站内视频")
        let library = Library()
        var topic: SocialTarget?
        let native = CommandLine.arguments.contains("--native-card")
        let view: AnyView
        if native {
            let row = Post(original)!
            try check(TimelineCard.supports(row, owner:nil,disputes:false),"链接未使用复用卡片")
            view = AnyView(TimelineCard(library: library, post: row, busy:false, interactions:true,
                                        repost:{}, openTopic:{ topic = $0 }))
        } else {
            view = AnyView(PostLineView(library: library, line: line, openTopic: { topic = $0 }, detail: "73"))
        }
        let window = host(view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(20)
            .background(Color.white).environment(\.colorScheme, .light))
        window.makeKeyAndOrderFront(nil)
        defer { library.presentation.closeAll(); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(220))
        if let dir = ProcessInfo.processInfo.environment["PILI_SIDEBAR_SNAPSHOTS"], let root = window.contentView {
            let rect = NSRect(x: 0, y: root.isFlipped ? 0 : 610, width: 500, height: 130)
            let bitmap = root.bitmapImageRepForCachingDisplay(in: rect)!
            root.cacheDisplay(in: rect, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent(native ? "dynamic-links-native.png" : "dynamic-links.png"))
        }
        func click(_ x: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: native ? 671 : 712), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(130))
        }
        try await click(33)
        guard case .dynamicDetail(let post, false)? = library.presentation.spaces.last?.route,
              post == (native ? "72" : "73") else {
            throw ClientError("普通正文未打开详情")
        }
        try await click(97)
        try check(topic?.id == "8" && library.presentation.spaces.count == 1, "话题跳转同时打开了正文")
        try await click(144)
        guard case .web("互动抽奖", let page)? = library.presentation.spaces.last?.route,
              page.query == "business_id=72" else { throw ClientError("互动抽奖未使用原动态编号") }
        try await click(218)
        guard case .playback(let video, nil)? = library.presentation.spaces.last?.route else {
            throw ClientError("视频链接未打开新播放器")
        }
        try check(video.id == bv && video.title == "视频标题" && video.partIndex == 2 && video.resume == 31 &&
                  library.presentation.spaces.count == 3, "视频窗口覆盖旧窗口或目标错误")
        try await click(354)
        guard case .author(781)? = library.presentation.spaces.last?.route,
              library.presentation.spaces.count == 4 else { throw ClientError("点击 @ 没有单独打开被提及的用户") }
        print("PASS @ hit opens only profile, native app URL, Opus and unlinked email")
        print("PASS dynamic feed and Opus links, plain URLs, topic hit, original lottery, independent video with p/t")
    }
}

extension PagingCheck {
    // Compare navigation and fast scrolling with the same posts on each build.
    // Main-loop samples include SwiftUI layout and scheduling, not GPU frame times.
    private static func measureTimeline(_ library: Library, _ posts: PostModel) async throws {
        let size = CGSize(width: 1060, height: 740)
        let root = NSHostingView(rootView: AnyView(Color.clear))
        let window = NSWindow(contentRect: CGRect(origin: .init(x: 40, y: 90), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        root.sizingOptions = []
        window.contentView = root
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))
        for pass in 1...2 {
            let start = CACurrentMediaTime()
            root.rootView = AnyView(DynamicView(library: library, mid: nil, following: posts).pointerControls())
            root.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            guard let scroll = find(root), let doc = scroll.documentView else { throw ClientError("未挂载动态列表") }
            print("timeline mount", pass, "ms", (CACurrentMediaTime() - start) * 1000)
            try await Task.sleep(for: .milliseconds(350))
            let before = scroll.contentView.bounds.minY
            let point = scroll.convert(CGPoint(x: 500, y: 220), to: nil)
            var gaps = [Double](), costs = [Double]()
            var last = CACurrentMediaTime()
            for _ in 0..<135 {
                let tick = CACurrentMediaTime()
                NSApp.sendEvent(FixtureWheel(window, at: point, dx: 0, dy: -108))
                root.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                let elapsed = CACurrentMediaTime() - tick
                costs.append(elapsed * 1000)
                try await Task.sleep(for: .microseconds(max(0, 8333 - Int(elapsed * 1e6))))
                let now = CACurrentMediaTime()
                gaps.append((now - last) * 1000)
                last = now
            }
            let after = scroll.contentView.bounds.minY
            print("points", before, after, "height", doc.bounds.height)
            try check(after - before > 8000, "动态滚动测试未移动足够距离")
            for (name, list) in [("main", costs), ("interval", gaps)] {
                let sorted = list.sorted()
                print(name, "p50/p95/p99/max ms", [50,95,99,100].map { sorted[(sorted.count-1) * $0 / 100] },
                      "above 16.7ms", sorted.filter { $0 > 16.7 }.count)
            }
            root.rootView = AnyView(Color.clear)
            try await Task.sleep(for: .milliseconds(180))
        }
    }
}
