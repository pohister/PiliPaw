import SwiftUI
import UniformTypeIdentifiers

private final class CommentFixture: URLProtocol {
    static var files = [String: Data]()
    static var detailReads = 0
    static var longReads = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let data: Data
        if url.path == "/x/web-interface/view" {
            Self.detailReads += 1
            data = Data(#"{"code":0,"data":{"bvid":"BV1YRxn6jE6e","aid":123,"title":"夜幕下的城市","pages":[{"cid":22}]}}"#.utf8)
        } else if let value = Self.files[url.lastPathComponent] {
            if url.lastPathComponent == "strip.png" { Self.longReads += 1 }
            data = value
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    static func picture(_ type: UTType, _ width: Int, _ height: Int, animate: Bool = false, ring: Bool = false) throws -> Data {
        let bytes = NSMutableData()
        let count = animate ? 2 : 1
        let writer = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, count, nil)!
        let gif = type == .gif
        let key = gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyPNGDictionary
        if animate {
            let loop = gif ? kCGImagePropertyGIFLoopCount : kCGImagePropertyAPNGLoopCount
            CGImageDestinationSetProperties(writer, [key: [loop: 0]] as CFDictionary)
        }
        for index in 0..<count {
            let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let w = CGFloat(width), h = CGFloat(height)
            let colors = [CGColor(red: 0.09, green: 0.57, blue: 0.75, alpha: 1),
                          CGColor(red: 0.98, green: 0.59, blue: 0.2, alpha: 1)]
            c.setFillColor(colors[index])
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if height > 3 * width {
                c.setFillColor(colors[1])
                c.fill(CGRect(x: 0, y: 0, width: w, height: h * 0.5))
            }
            if height >= 16000 {
                // A one-pixel resolution target at the top of the strip.
                c.setFillColor(CGColor(gray: 1, alpha: 1))
                c.fill(CGRect(x: 20, y: h - 240, width: w - 40, height: 220))
                c.setFillColor(CGColor(gray: 0, alpha: 1))
                for x in stride(from: 36, to: width - 36, by: 2) {
                    c.fill(CGRect(x: CGFloat(x), y: h - 220, width: 1, height: 180))
                }
            }
            c.setFillColor(CGColor(gray: 1, alpha: 0.93))
            let size = min(w, h) * 0.35
            c.fillEllipse(in: CGRect(x: w * (index == 0 ? 0.30 : 0.70) - size / 2, y: h * 0.78 - size / 2,
                                     width: size, height: size))
            if ring {
                c.clear(CGRect(x: 0, y: 0, width: w, height: h))
                c.setStrokeColor(colors[1])
                c.setLineWidth(5)
                c.strokeEllipse(in: CGRect(x: 14, y: 14, width: w - 28, height: h - 28))
            }
            let delay = gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyAPNGDelayTime
            CGImageDestinationAddImage(writer, c.makeImage()!, animate ? [key: [delay: 0.15]] as CFDictionary : nil)
        }
        guard CGImageDestinationFinalize(writer) else { throw ClientError("测试图片写入失败") }
        return bytes as Data
    }
}

extension PanelCheck {
    static func dynamicMedia() async throws {
        let root = "https://i0.hdslb.com/bfs/emote/"
        ImageStore.fixture = CommentFixture.self
        CommentFixture.files = [
            "pulse.gif": try CommentFixture.picture(.gif, 96, 96, animate: true),
            "face.png@96w_85q.webp": try CommentFixture.picture(.png, 96, 96),
            "frame.png@104w_85q.webp": try CommentFixture.picture(.png, 104, 104, ring:true),
            "card.png@480w_85q.webp": try CommentFixture.picture(.png, 100, 72),
            "sun.png": try CommentFixture.picture(.png, 64, 64)
        ]
        let emoji: Object = ["type":"RICH_TEXT_NODE_TYPE_EMOJI", "orig_text":"[跳跃]",
                             "emoji":["url":root + "sun.png", "gif_url":root + "pulse.gif", "size":2]]
        let small: Object = ["type":"RICH_TEXT_NODE_TYPE_EMOJI", "emoji":["text":"[晴]", "icon_url":root + "sun.png", "size":1]]
        let nodes: [Object] = [["type":"RICH_TEXT_NODE_TYPE_TEXT", "text":"一起出发 "], small, emoji,
            ["type":"RICH_TEXT_NODE_TYPE_AT", "text":"@小林", "rid":"71"],
            ["type":"RICH_TEXT_NODE_TYPE_TOPIC", "text":"#旅行#", "rid":"23"],
            ["type":"RICH_TEXT_NODE_TYPE_TEXT", "text":" 傍晚见 ☀️"]]
        let text = "一起出发 [晴][跳跃]@小林#旅行# 傍晚见 ☀️"
        let desc: Object = ["text":text, "rich_text_nodes":nodes]
        let user: Object = ["type":"RICH_TEXT_NODE_TYPE_AT", "text":"夏日：", "rid":"11"]
        let feature: Object = ["type":1, "desc":["text":"夏日：" + text, "rich_text_nodes":[user] + nodes]]
        let source: Object = ["id_str":"111", "modules":[
            "module_author":["mid":78, "name":"青山", "pub_time":"刚刚", "face":root+"face.png",
                             "level":6, "official_verify":["type":0], "pendant":["image":root+"frame.png"],
                             "decorate":["card_url":root+"card.png", "fan":["num_str":"0123", "color":"#248aaf"]]],
            "module_dynamic":["desc":desc], "module_interaction":["items":[feature]]]]
        let comment = Comment.parse(["content":["message":text, "emote":[
            "[晴]":["url":root + "sun.png"], "[跳跃]":["gif_url":root + "pulse.gif", "meta":["size":2]]],
            "members":[["mid":71,"uname":"小林"]], "topics":["旅行":23]]])
        let post = Post(source)!
        let author = post.segment.author
        try check(author.byline.pendant == root+"frame.png" && author.byline.card == root+"card.png"
                  && author.byline.number == "0123" && author.badges.level?.value == 6 && author.badges.avatar == .personal,
                  "动态头像挂件、装扮或认证丢失")
        let repost = Post(["id_str":"112", "modules":["module_dynamic":["major":["opus":["summary":desc]]]],
                           "orig":source])!
        let content: Object = ["text":["nodes":nodes.map { ["rich":$0] }]]
        let article = try CatalogArticle(["dyn_id_str":"111","opus":["content":["paragraphs":[content]]]])
        guard let line = post.segment.captionLine, case .styled(let detail)? = article.body.first,
              let interaction = post.metadata.interactions.first else { throw ClientError("表情富文本丢失") }
        try check(line == detail && line == repost.original?.captionLine && line == repost.segment.captionLine
                  && interaction.captionLine == line && interaction.author == "夏日" && post.text == text,
                  "摘要、转发、图文与精华回复渲染信息不一致")
        let pure = PostSegment(["desc":["rich_text_nodes":[small, emoji]]], owner:[:], dynamic:"113", basic:[:])
        try check(pure.captionLine?.hasEmoji == true && pure.text == "[晴][跳跃]" && pure.preparedCaption == nil,
                  "无链接或无正文时表情未保留")
        try check(line.inlinePieces.filter { $0 != .text("\u{2002}") } == comment.pieces,
                  "动态与评论的表情、提及和话题不一致 \(line.inlinePieces) \(comment.pieces)")
        let plain = PostLinks.plain(.init(value: "av170001?p=3&t=29，m.bilibili.com/video/BV17x411w7KC。"))
        try check(plain.compactMap(\.link).count == 2 && plain.first?.link?.query == "p=3&t=29",
                  "动态纯文本丢失视频入口或分 P")
        let sparse = PostLinks.summary(["text":"清早[晴]走吧", "rich_text_nodes":[small]], dynamic:"111")
        try check(sparse.map(\.value).joined() == "清早[晴]走吧" && sparse[1].media == .emoji(root+"sun.png"),
                  "只有表情节点时丢失了前后正文")
        let photo: Object = ["src":root+"beach.gif", "width":640, "height":320]
        let inline: Object = ["type":"RICH_TEXT_NODE_TYPE_VIEW_PICTURE", "text":"查看图片", "pics":[photo]]
        let caption: Object = ["text":"海边查看图片", "rich_text_nodes":[
            ["type":"RICH_TEXT_NODE_TYPE_TEXT", "text":"海边"], inline]]
        let album = PostSegment(["desc":caption, "major":["draw":["items":[photo]]]], owner:[:], dynamic:"114", basic:[:])
        let note = PostInteraction(["desc":caption])
        let paragraph: Object = ["text":["nodes":[["rich":inline]]]]
        let images = try CatalogArticle(["dyn_id_str":"114","opus":["content":["paragraphs":[paragraph]]]])
        guard case .image(let address)? = images.body.first else { throw ClientError("图文内嵌图片未显示") }
        try check(album.text == "海边" && album.pictures == [address] && note?.text == "海边"
                  && note?.pictures.first?.url == address && images.pictureWidths[address] == 640,
                  "相册、内嵌图片或精华回复的图片丢失或重复")
        let link = PostLinks.summary(["rich_text_nodes":[["type":"RICH_TEXT_NODE_TYPE_VIEW_PICTURE","rid":"119"]]],
                                     dynamic:"114").first
        try check(link?.link?.absoluteString == "piliplus-photos://show/119" && link?.value == "查看图片",
                  "缺少图片列表时无法打开图片")
        CommentFixture.files["pic"] = try JSONSerialization.data(withJSONObject:["code":0,"data":[photo]])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CommentFixture.self]
        let api = BiliService(session:URLSession(configuration:config))
        let fetched = try await api.postPhotos(119)
        try check(fetched == note?.pictures, "查看图片的列表与内嵌图片不一致")
        print("PASS inline and on-demand photo nodes, deduplicated thumbnails and featured reply")
        print("PASS inline emoji, sizes, mentions, topic and video references in dynamic, interaction, Opus, repost and reply")

        let library = Library()
        let view = NSHostingView(rootView: VStack(alignment:.leading, spacing:14) {
            TimelineCard(library:library, post:post, busy:false, interactions:true, repost:{}, openTopic:{_ in})
            Text("转发正文").font(.headline)
            PostLineView(library:library, line:line, openTopic:nil, detail:"112")
            Text("图文详情").font(.headline)
            PostLineView(library:library, line:detail, openTopic:nil)
            Text("评论").font(.headline)
            CommentText(library:library, entry:comment)
        }.padding(20).frame(width:500).background(.background).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: view.frame, styleMask:[.titled,.closable], backing:.buffered, defer:false)
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil); library.presentation.closeAll() }
        try await wait("动态图未按表情模式载入") {
            ImageStore.shared.cachedAsset(root + "pulse.gif", width:96, use:.sticker)?.animation != nil
                && ImageStore.shared.cachedBitmap(root + "card.png@480") != nil
                && ImageStore.shared.cachedBitmap(root + "frame.png@104") != nil
        }
        try await wait("测试应用需以前台窗口运行才能点击 SwiftUI 文本链接") { NSApp.isActive && window.isKeyWindow }
        let initial = view.fittingSize
        window.setContentSize(initial)
        try await Task.sleep(for:.milliseconds(110))
        // Each row contains a large animated sticker immediately before @小林.
        let targets: [(String, CGFloat, CGFloat)] = [
            ("动态", 111, 79), ("精华", 149, 125), ("转发", 111, 269), ("图文", 120, 362), ("评论", 111, 455)]
        var frames = Array(repeating: Set<Bool>(), count: targets.count)
        for index in 0..<7 {
            try await Task.sleep(for:.milliseconds(75))
            let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds, to:bitmap)
            if index == 0, let folder = ProcessInfo.processInfo.environment["PILI_COMMENT_SNAPSHOTS"] {
                let file = URL(fileURLWithPath:folder).appendingPathComponent("post-media.png")
                try bitmap.representation(using:.png, properties:[:])!.write(to:file)
            }
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            for (i, target) in targets.enumerated() {
                let ink = bitmap.colorAt(x:Int(target.1 * scale), y:Int(target.2 * scale))!.usingColorSpace(.sRGB)!
                if abs(ink.redComponent - ink.blueComponent) > 0.3 {
                    frames[i].insert(ink.redComponent > ink.blueComponent)
                }
            }
            try check(initial == view.fittingSize, "表情换帧改变正文布局")
        }
        try check(frames.allSatisfy { $0.count == 2 }, "表情未切换帧 \(frames)")
        print("PASS each of five rows animated, stable size", initial)
        for (name, x, y) in targets {
            let point = NSPoint(x:x + 40, y:view.bounds.height - y)
            let count = library.presentation.spaces.count
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with:type, location:point, modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                    context:nil, eventNumber:1, clickCount:1, pressure:1)!, atStart:false)
            }
            try await wait(name + "表情后提及未响应") { library.presentation.spaces.count > count }
            guard case .author(71)? = library.presentation.spaces.last?.route,
                  library.presentation.spaces.count == count + 1 else { throw ClientError(name + "表情后跳转错误") }
            try await Task.sleep(for:.milliseconds(70))
        }
        print("PASS decoration and @ profile hit after animated sticker in all five rows")
        CommentFixture.files["beach.gif"] = try CommentFixture.picture(.gif, 640, 320, animate:true)
        try await timelinePhotos(album)
        print("PASS dynamic media")
    }

    private static func timelinePhotos(_ segment: PostSegment) async throws {
        let container = TimelineAlbum.Album(frame:NSRect(x:0,y:0,width:460,height:230))
        let album = TimelineAlbum(sources:segment.pictures, dimensions:segment.dimensions) { _ in }
        album.bind(container)
        let window = NSWindow(contentRect:container.frame, styleMask:[.titled], backing:.buffered, defer:false)
        window.contentView = container
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { container.reset(); window.orderOut(nil) }
        let tile = container.subviews.first as! NSButton
        try await wait("动态单图未按宽高比显示") {
            tile.frame.size == CGSize(width:460,height:230) && container.height(460) == 230
        }
        guard let layer = tile.layer?.sublayers?.first else { throw ClientError("缺少动态图片层") }
        try await wait("动态相册首帧丢失") { layer.contents != nil }
        let first = layer.contents as AnyObject?
        try await wait("动态相册只显示了首帧") { layer.contents as AnyObject? !== first }
        window.orderOut(nil)
        try await Task.sleep(for:.milliseconds(100))
        let paused = layer.contents as AnyObject?
        try await Task.sleep(for:.milliseconds(390))
        try check(!tile.canAnimateImage && layer.contents as AnyObject? === paused, "隐藏后的动态图片仍在播放")
        window.makeKeyAndOrderFront(nil)
        try await wait("相册恢复后未继续播放") { layer.contents as AnyObject? !== paused }
        print("PASS timeline 2:1 aspect, visible animation, pause and resume")
        let url = segment.pictures[0]
        let view = NSHostingView(rootView: SocialReadingPart(library: Library(), part: .image(url),
            aspectRatios: [url: 2]).frame(width:460,height:230))
        window.contentView = view
        container.reset()
        func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
        func frameLayer() -> CALayer? {
            descendants(view).compactMap(\.layer).first { $0.contents != nil && $0.contentsGravity == .resizeAspect }
        }
        try await wait("图文详情动图加载失败") { frameLayer() != nil }
        let surface = frameLayer()!
        let frame = surface.contents as AnyObject?
        try await wait("图文详情动图未切换") { surface.contents as AnyObject? !== frame }
        try check(surface.bounds.size == CGSize(width:460,height:230), "图文动图比例错误")
        print("PASS full article animation and aspect")
    }

    static func commentMedia() async throws {
        // A 16 x 8 lossless WebP, two solid frames of 130 ms and 210 ms.
        let webp = Data(base64Encoded: "UklGRogAAABXRUJQVlA4WAoAAAACAAAADwAABwAAQU5JTQYAAAD/////AABBTk1GKgAAAAAAAAAAAA8AAAcAAIIAAAJWUDhMEQAAAC8PwAEAB9DIbpS3/4GI6H8AAEFOTUYqAAAAAAAAAAAADwAABwAA0gAAAFZQOEwRAAAALw/AAQAHUMnet6j/gYjofwAA")!
        CommentFixture.files = [
            "day.gif": try CommentFixture.picture(.gif, 640, 320, animate: true), "emoji.webp": webp,
            "cloud.png": try CommentFixture.picture(.png, 240, 360, animate: true),
            "long.png": try CommentFixture.picture(.png, 200, 1200),
            "strip.png": try CommentFixture.picture(.png, 540, 21600),
            "still.jpg@200w_85q.webp": try CommentFixture.picture(.jpeg, 200, 100),
            "still.jpg": try CommentFixture.picture(.jpeg, 600, 300)
        ]
        CommentFixture.files["album.png@400w_85q.webp"] = try CommentFixture.picture(.png, 400, 16000)
        CommentFixture.files["album.png"] = CommentFixture.files["strip.png"]
        ImageStore.fixture = CommentFixture.self
        let root = "https://fixture.invalid/"
        func isBlue(_ image: CGImage?) -> Bool {
            guard let image, let pixel = NSBitmapImageRep(cgImage: image).colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB) else { return false }
            return pixel.blueComponent > pixel.redComponent
        }
        for name in ["day.gif", "emoji.webp", "cloud.png"] {
            let asset = try await ImageStore.shared.loadAsset(root + name, width: 400)
            guard let file = asset.animation else { throw ClientError("未识别动图 " + name) }
            print(name, asset.pixelSize, asset.poster.width, asset.poster.height, "frames", file.count, "delay", file.firstDelay)
            try check(file.count == 2 && isBlue(asset.poster) && abs(file.firstDelay - (name == "emoji.webp" ? 0.13 : 0.15)) < 0.01,
                      "动图帧数、封面或时长错误 " + name)
            var frames = [Bool]()
            let reader = Task { await file.play(visible: { true }) { frames.append(isBlue($0)) } }
            defer { reader.cancel() }
            try await wait("动图没有循环播放 " + name) { frames.count >= 3 }
            try check(frames.prefix(3) == [false, true, false], "帧顺序不对 " + name)
        }
        print("PASS GIF, WebP and APNG decoding, frame durations and actual frame colors")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CommentFixture.self]
        let api = BiliService(session: URLSession(configuration: config))
        let library = Library(api: api) // Unattached, so clicks record routes without loading remote pages.
        let display = CommentDisplay(api: api)
        let bv = "BV1YRxn6jE6e"
        let path = "https://www.bilibili.com/video/" + bv + "?p=2&t=17"
        let label = "城市漫步"
        let row = Comment.parse(["rpid": 51, "content": [
            "message": "#日落# 走走[动] \(path)，再看 av170001 和 示例链接。",
            "topics": ["日落": ["topic_id": 233]],
            "emote": ["[动]": ["webp_url": root + "emoji.webp", "url": root + "still.jpg"]],
            "jump_url": ["示例链接": ["title": label, "pc_url": path]]
        ]])
        let links = row.pieces.compactMap { if case .link(let value) = $0 { return value }; return nil }
        try check(links.count == 4 && links[0].topicID == "233" && links[1].needsTitle
                  && links[2].url.path.hasSuffix("BV17x411w7KC") && links[3].label == "▶ " + label,
                  "话题、站内地址、AV 号或指定标题识别失败 \(links)")
        let one = Comment.parse(["content": ["message": path]])
        display.prepare(one)
        display.prepare(one)
        try await wait("未补全视频标题") { display.display(one).pieces == [.link(.init(label: "▶ 夜幕下的城市", url: URL(string: path)!))] }
        try check(one.text == path && CommentFixture.detailReads == 1, "改写了原文或重复读取标题")
        links[1].follow(in: library)
        guard case .playback(let selected, _)? = library.presentation.spaces.last?.route else { throw ClientError("链接没有走播放器") }
        try check(selected.id == bv && selected.partIndex == 2 && selected.resume == 17 && selected.explicitStart == true, "丢失分 P 或时间")
        links[0].follow(in: library)
        guard case .topic(let target)? = library.presentation.spaces.last?.route, target.id == "233" && target.name == "日落"
        else { throw ClientError("话题跳转错误") }
        let external = Comment.parse(["content": ["message": "https://example.org/video/\(bv)！javascript:bad file:///tmp/test"]])
        guard case .link(let outside)? = external.pieces.first,
              outside.url.host == "example.org", !outside.needsTitle, external.pieces.count == 2
        else { throw ClientError("外链误转为视频或识别了无效跳转") }
        let bare = Comment.Link.reference(bv + "?p=2&t=17")
        let scheme = Comment.Link.reference("bilibili://video/170001?p=2&t=17")
        try check(bare?.url.absoluteString == path && bare?.needsTitle == true
                  && scheme?.url.absoluteString == "https://www.bilibili.com/video/BV17x411w7KC?p=2&t=17"
                  && Comment.Link.reference("b23.tv/test")?.url.host == "b23.tv", "短链接、应用协议或裸编号参数异常")
        let withQuery = Comment.parse(["content": ["message": "#旅行#", "jump_url": [
            "#旅行#": ["pc_url": "https://www.bilibili.com/v/topic/detail/?topic_id=712"]]]])
        guard case .link(let topic)? = withQuery.pieces.first, topic.topicID == "712"
        else { throw ClientError("链接中的话题编号丢失") }
        print("PASS topic, raw AV/BV, structured title, duplicate resolution, preservation of p/t, safe external link")

        let shots = ProcessInfo.processInfo.environment["PILI_COMMENT_SNAPSHOTS"]
        func capture(_ window: NSWindow, _ name: String) async throws {
            guard let shots else { return }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l\(window.windowNumber)", shots + "/" + name + ".png"]
            try p.run()
            while p.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            try check(p.terminationStatus == 0, "无法保存评论窗口截图")
        }
        func named(_ name: String, _ w: Int, _ h: Int) -> Comment.Picture {
            Comment.Picture(url: root + name, width: w, height: h)
        }
        let gif = named("day.gif", 640, 320), still = named("still.jpg", 600, 300)
        let long = named("long.png", 200, 1200), portrait = named("cloud.png", 240, 360)
        let quad = CommentPictureLayout([gif, portrait, long, still], width: 310)
        try check(quad.frame(3) == CGRect(x: 105, y: 105, width: 100, height: 100) && quad.height == 205
                  && CommentPictureLayout([gif, still], width: 315).tile.width == 155
                  && CommentPictureLayout([gif], width: 780).tile == CGSize(width: 525, height: 262.5)
                  && CommentPictureLayout([portrait], width: 310).tile == CGSize(width: 150, height: 225)
                  && CommentPictureLayout([long], width: 310).height == 390
                  && CommentPictureLayout([named("tiny", 60, 60)], width: 400).tile.width == 60,
                  "评论图片尺寸或排列有误")
        var first = Comment.parse(["rpid": 61, "member": ["uname": "城市观察者"], "content": [
            "message": "#日落# 分享一段[动] 今天拍的画面",
            "topics": ["日落": ["id": 233]],
            "emote": ["[动]": ["webp_url": root + "emoji.webp", "url": root + "still.jpg"]],
            "pictures": [["img_src": root + "day.gif", "img_width": 640, "img_height": 320]]
        ]])
        try check(first.pictures == [gif], "图片宽高丢失")
        first.pictures[0] = .init(url: gif.url) // Force the image-header sizing path.
        let featured = Comment.parse(["rpid": 62, "root": 61, "member": ["uname": "作者"], "content": [
            "message": "示例链接", "jump_url": ["示例链接": ["title": label, "pc_url": path]]
        ]])
        first.preview = [featured]
        first.replies = 12
        let single = Comment(id: 63, author: "散步的人", avatar: "", vip: false, text: "竖图旁的空白", likes: 5,
                             pictures: [portrait])
        let mention = Comment.parse(["rpid": 64, "member": ["uname": "同行者"], "content": [
            "message": "回复 @山水 : ＠阿明  @同 名，@找朋友 邮箱 a@b.cn 01:02",
            "members": [["uname": "山水", "mid": "641"], ["uname": "同 名", "mid": 643]],
            "at_name_to_mid": ["阿明": 642]
        ]])
        let people = mention.pieces.compactMap { if case .link(let link) = $0 { return link }; return nil }
        let consecutive = Comment.parse(["content": ["message": "@Aaa@Bbb  mail@Aaa.com",
            "members": [["uname": "Aaa", "mid": 44], ["uname": "Bbb", "mid": 55]]]])
        let profiles = consecutive.pieces.compactMap { if case .link(let link) = $0 { return link.url.lastPathComponent }; return nil }
        try check(profiles == ["44", "55"], "连续 @ 或邮箱被错误解析")
        try check(people.map(\.label) == ["@山水", "＠阿明", "@同 名", "@找朋友"] &&
                  people.prefix(3).map { $0.url.lastPathComponent } == ["641", "642", "643"] &&
                  mention.pieces.contains(.text(" : ")) && mention.pieces.contains(.timestamp("01:02", 62)),
                  "评论 @、回复冒号或时间丢失")
        people[3].follow(in: library)
        guard case .userSearch("找朋友")? = library.presentation.spaces.last?.route else {
            throw ClientError("无 UID 的提及未打开用户搜索")
        }
        let view = NSHostingView(rootView: HStack(alignment: .top, spacing: 24) {
            ScrollView {
                CommentColumn(library: library, player: library.idlePlayer, entries: [first, single, mention],
                              limit: 5, highlights: [[featured], [], []])
                    .frame(width: 390)
            }.frame(width: 396)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("四张图").font(.headline)
                    CommentGrid(pictures: [gif, portrait, .init(url: long.url), still], display: display)
                    Text("长图预览").font(.headline)
                    CommentGrid(pictures: [long], display: display) { library.show(.replies(7, featured)) }
                }.frame(width: 320)
            }.frame(width: 330)
        }.padding(20).frame(height: 744).background(.background))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = view
        window.title = "评论图片与话题"
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
        func photos() -> [CommentPhoto] { descendants(view).compactMap { $0 as? CommentPhoto } }
        try await wait("未完成动图绑定") {
            photos().count == 7 && photos().allSatisfy { $0.displayedBitmap != nil }
        }
        try await Task.sleep(for: .milliseconds(120))
        try await wait("缺失接口宽高时未按实际横图重排") { photos().contains { $0.bounds.width > 300 && $0.bounds.height < 200 } }
        let buttons = photos()
        guard let animated = buttons.first(where: { $0.bounds.width > 300 }),
              let tall = buttons.first(where: { $0.bounds.height > 350 }) else { throw ClientError("单图比例异常") }
        print("picture frames", buttons.map { $0.bounds.size }, "long crop", tall.crop)
        try check(abs(tall.crop.height - 2.6 / 6) < 0.01, "长图未截取顶部")
        try check(buttons.contains { $0.bounds.width < 120 && abs($0.crop.height - 1 / 6.0) < 0.01 },
                  "多图评论缺失宽高时未按图片实际比例截取顶部")
        guard let small = buttons.first(where: { $0.bounds.width < 120 })?.displayedBitmap,
              let wide = animated.displayedBitmap, small.width < wide.width,
              small.width <= 256 else { throw ClientError("四格缩略图仍按单图尺寸解码") }
        print("GIF decode width in grid", small.width, "single", wide.width)
        try await wait("行内动图未显示第一帧") { isBlue(animated.displayedBitmap) }
        try await capture(window, "album")
        try await wait("行内动图未显示第二帧") { !isBlue(animated.displayedBitmap) }
        try await capture(window, "album-next")
        window.orderOut(nil)
        try await Task.sleep(for: .milliseconds(100))
        print("hidden visible", window.isVisible, "occluded", !window.occlusionState.contains(.visible), "active", animated.canAnimateImage)
        let frozen = animated.displayedBitmap
        try await Task.sleep(for: .milliseconds(395))
        try check(!animated.canAnimateImage && frozen === animated.displayedBitmap, "不可见窗口仍在刷新动图")
        window.makeKeyAndOrderFront(nil)
        try await wait("窗口重新可见后未恢复播放") { frozen !== animated.displayedBitmap }
        print("PASS adaptive sizing, grid positions, visible playback and hidden suspension")
        func click(_ view: NSView, x: CGFloat, y: CGFloat) throws {
            guard let window = view.window else { throw ClientError("未挂载点击目标") }
            let point = view.convert(NSPoint(x: x, y: y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
        }
        let before = library.presentation.spaces.count
        guard let text = descendants(view).compactMap({ $0 as? PlainComment.TextButton }).first,
              let preview = descendants(view).first(where: { ($0 as? NSButton)?.accessibilityLabel() == "示例链接" })
        else { throw ClientError("富文本点击层未挂载") }
        try click(text, x: 16, y: 10)
        try await wait("侧栏话题未跳转") { library.presentation.spaces.count > before }
        guard case .topic? = library.presentation.spaces.last?.route, library.presentation.spaces.count == before + 1
        else { throw ClientError("话题点击打开了错误的窗口") }
        try click(preview, x: 58, y: 7)
        try await wait("精华回复链接未跳转") { library.presentation.spaces.count > before + 1 }
        guard case .playback(let jump, _)? = library.presentation.spaces.last?.route,
              jump.id == bv, jump.partIndex == 2, jump.resume == 17,
              library.presentation.spaces.count == before + 2 else { throw ClientError("精华回复误开详情") }
        let probe = NSHostingView(rootView: ReplyBody(library: library, entry: featured) {
            library.show(.replies(7, featured))
        }.frame(width: 380, height: 44, alignment: .leading))
        let details = NSWindow(contentRect: probe.frame, styleMask: [.titled], backing: .buffered, defer: false)
        details.contentView = probe
        details.center()
        details.makeKeyAndOrderFront(nil)
        defer { details.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        try click(probe, x: 22, y: 22)
        try await wait("楼中楼点击未触发") { library.presentation.spaces.count > before + 2 }
        guard case .playback? = library.presentation.spaces.last?.route, library.presentation.spaces.count == before + 3
        else { throw ClientError("楼中楼视频链接误开详情") }
        try click(probe, x: 240, y: 22)
        try await wait("回复链接之外无法打开评论") {
            if case .replies? = library.presentation.spaces.last?.route { true } else { false }
        }
        details.orderOut(nil)
        print("PASS clicking sidebar topic, featured link, nested video and nested body routes each exactly once")
        window.makeKeyAndOrderFront(nil)
        let routes = library.presentation.spaces.count
        guard let person = descendants(view).compactMap({ $0 as? PlainComment.TextButton }).first(where: {
            $0.accessibilityLabel() == mention.text
        }) else { throw ClientError("未显示含提及的评论") }
        person.scrollToVisible(person.bounds)
        try await Task.sleep(for: .milliseconds(130))
        try click(person, x: 43, y: 8)
        try await wait("侧栏 @ 未跳转") { library.presentation.spaces.count > routes }
        guard case .author(641)? = library.presentation.spaces.last?.route, library.presentation.spaces.count == routes + 1
        else { throw ClientError("侧栏 @ 误开评论") }
        let nested = NSHostingView(rootView: ReplyBody(library: library, entry: mention) {
            library.show(.replies(7, mention))
        }.frame(width: 440, height: 44, alignment: .leading))
        details.contentView = nested
        details.setContentSize(NSSize(width: 440, height: 44))
        details.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(150))
        try click(nested, x: 94, y: 22)
        try await wait("楼中楼 @ 未跳转") { library.presentation.spaces.count > routes + 1 }
        guard case .author(642)? = library.presentation.spaces.last?.route, library.presentation.spaces.count == routes + 2
        else { throw ClientError("楼中楼 @ 误开评论") }
        details.orderOut(nil)
        window.makeKeyAndOrderFront(nil)
        text.scrollToVisible(text.bounds)
        try await Task.sleep(for: .milliseconds(100))
        print("PASS @ in sidebar and thread, UID map, spaced name, plain user search, email and timestamp")
        guard let footer = descendants(view).compactMap({ $0 as? ReplyButton }).first(where: {
            $0.accessibilityLabel() == "共12条回复 ›"
        }), let side = buttons.first(where: { $0.bounds.height > 220 && $0.bounds.height < 300 })?.superview,
              let grid = tall.superview else { throw ClientError("缺少回复或图片入口") }
        try check(footer.pressedAlpha == 1 && footer.frame.width == footer.superview?.bounds.width, "回复行仍有选中效果或宽度不足")
        for (target, id) in [(footer as NSView, 61), (side, 63), (grid, 62)] {
            let n = library.presentation.spaces.count
            let area = target.bounds.intersection(target.visibleRect)
            // The last few pixels can belong to the system scrollbar.
            try click(target, x: area.maxX - 20, y: area.midY)
            try await wait("图片空白或回复末端未响应 \(id)") { library.presentation.spaces.count > n }
            guard case .replies(_, let row, _)? = library.presentation.spaces.last?.route, row.id == id,
                  library.presentation.spaces.count == n + 1 else { throw ClientError("错误的评论详情目标") }
        }
        print("PASS right edge of reply count and whitespace in both sidebar and discussion albums")
        let group = buttons.filter { abs($0.bounds.width - 103) < 1.5 }
        guard let cell = group.first else { throw ClientError("缺少四图按钮") }
        let beforeGallery = library.presentation.spaces.count
        try click(cell, x: cell.bounds.midX, y: cell.bounds.midY)
        try await wait("大图查看器未加载") { ReadingPanel.openWindows.last?.inputView(PhotoCanvas.self)?.displayedBitmap != nil }
        try check(library.presentation.spaces.count == beforeGallery, "点击图片误开评论")
        let gallery = ReadingPanel.openWindows.last!
        let canvas = gallery.inputView(PhotoCanvas.self)!
        let original = canvas.displayedBitmap!
        try await wait("查看原图时动图停在首帧") { original !== canvas.displayedBitmap }
        try check(canvas.keyAction(.right, repeated: false), "无法切换下张")
        try await wait("未切换到竖向 APNG") { canvas.displayedBitmap?.height == 360 }
        let frame = canvas.displayedBitmap
        try await wait("APNG 没有换帧") { frame !== canvas.displayedBitmap }
        try check(canvas.keyAction(.right, repeated: false), "无法切换长图")
        try await wait("未显示长图") { canvas.displayedBitmap?.height == 1200 }
        let staticImage = canvas.displayedBitmap
        try await Task.sleep(for: .milliseconds(440))
        try check(staticImage === canvas.displayedBitmap, "前一张动图覆盖了当前图片")
        gallery.close()
        print("PASS animated original, GIF to APNG to still transition, no stale updates")
        let albumURL = "https://i0.hdslb.com/bfs/album.png"
        let album = TimelineAlbum.Album(frame: CGRect(x: 0, y: 0, width: 492, height: 316))
        var chosen = [Int](), opened = 0
        let sources = [albumURL, root + "still.jpg", root + "cloud.png", albumURL]
        TimelineAlbum(sources: sources, openDetail: { opened += 1 }) { chosen.append($0) }.bind(album)
        let gridWindow = NSWindow(contentRect: album.frame, styleMask: [.titled], backing: .buffered, defer: false)
        gridWindow.contentView = album
        gridWindow.center()
        gridWindow.makeKeyAndOrderFront(nil)
        defer { gridWindow.orderOut(nil) }
        try await wait("动态长图缩略图未显示") {
            descendants(album).compactMap { $0 as? NSTextField }.filter { $0.stringValue == "长图" && !$0.isHidden }.count == 2
        }
        try await Task.sleep(for: .milliseconds(120))
        guard let tile = ImageStore.shared.cachedAsset(albumURL, width: 400, use: .album),
              tile.poster.width == 400, tile.poster.height == 1600, isBlue(tile.poster),
              tile.cost < 3 * 1024 * 1024, tile.visibleFraction == 0.1 else { throw ClientError("动态长图清晰度或缓存大小异常") }
        let testStrip = NSBitmapImageRep(cgImage: tile.poster)
        try check((testStrip.colorAt(x: 36, y: 80)?.brightnessComponent ?? 1) < 0.1 &&
                  (testStrip.colorAt(x: 37, y: 80)?.brightnessComponent ?? 0) > 0.9, "长图顶部的相邻像素已糊成一片")
        try await capture(gridWindow, "dynamic-strip")
        try click(album, x: 158, y: 60)
        try click(album, x: 380, y: 158)
        try click(album, x: 395, y: 255)
        try click(album, x: 130, y: 141)
        try await wait("长图角标或图片右侧留白未正确响应") { !chosen.isEmpty }
        try check(chosen == [0] && opened == 3, "行间距、列间距和图集右侧应分别打开一次动态详情")
        let galleryModel = PhotoGallery([albumURL], at: 0, widths: [540])
        let photoView = PhotoCanvas(galleryModel)
        photoView.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        photoView.positionImages()
        guard let firstLayer = photoView.layer?.sublayers?.first?.sublayers?.first, galleryModel.image == nil,
              photoView.displayedBitmap === tile.poster, firstLayer.frame.width == 540, firstLayer.frame.maxY == 600
        else { throw ClientError("动态预览未按原图宽度从顶部显示") }
        await galleryModel.load()
        photoView.positionImages()
        try check(firstLayer.frame.width == 540 && firstLayer.frame.maxY == 600 && firstLayer.frame.height == 21600 &&
                  galleryModel.image?.height == 21600, "长图预览替换为原图时错位，或使用了裁剪版")
        gridWindow.orderOut(nil)
        print("PASS album: 400x16000 → 400x1600, 1px contrast, cache bytes", tile.cost,
              "badge, gaps, trailing click and 540x21600 gallery replacement")
        let url = root + "strip.png"
        let thumbnail = try await ImageStore.shared.loadAsset(url, width: 320)
        let start = CACurrentMediaTime()
        let model = PhotoGallery([url], at: 0)
        let surface = PhotoCanvas(model)
        surface.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        surface.positionImages()
        surface.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        surface.positionImages()
        let firstFrame = (CACurrentMediaTime() - start) * 1000
        guard let layer = surface.layer?.sublayers?.first?.sublayers?.first, model.image == nil,
              surface.displayedBitmap === thumbnail.poster && thumbnail.poster.width == 320,
              layer.frame.width == 540, layer.frame.maxY == 600 else { throw ClientError("长图未立即从顶部清晰预览") }
        let initial = layer.frame
        await model.load()
        surface.positionImages()
        try check(model.image?.width == 540 && model.image?.height == 21600 && initial == layer.frame
                  && CommentFixture.longReads == 1, "长图丢失分辨率、重复下载或替换时跳动")
        try check(surface.keyAction(.larger, repeated: false) && layer.frame.width > 540, "长图放大被旧倍率上限截断")
        try check(surface.keyAction(.reset, repeated: false) && layer.frame.height == 600, "长图未能恢复全图")
        print("PASS 540x21600 strip, preview 320x12800, one download, first layer ms", firstFrame)
        let cdn = "https://i0.hdslb.com/bfs/still.jpg"
        let sample = try await ImageStore.shared.loadAsset(cdn, width: 200)
        let full = PhotoGallery([cdn], at: 0)
        try check(full.visibleAsset === sample && full.image == nil, "CDN 缩略图被用作原图")
        await full.load()
        try check(full.image?.width == 600 && full.visibleAsset !== sample, "未替换成高清原图")
        print("PASS CDN preview is immediately visible but never used for save or copy")
        PhotoGallery.open([url], at: 0, in: window)
        guard let panel = ReadingPanel.openWindows.last else { throw ClientError("缺失长图窗口") }
        defer { panel.close() }
        try await Task.sleep(for: .milliseconds(260))
        guard let canvas = panel.inputView(PhotoCanvas.self), let photo = canvas.layer?.sublayers?.first?.sublayers?.first
        else { throw ClientError("长图未上屏") }
        let pixels = photo.frame.width * panel.backingScaleFactor
        try check(abs(pixels - 540) < 1 && abs(photo.frame.maxY - canvas.bounds.maxY) < 1, "长图未按屏幕倍率从顶部显示")
        try await capture(panel, "long-top")
        print("PASS native width in window", pixels, "pixels at", panel.backingScaleFactor, "x")
    }
}
