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

    static func picture(_ type: UTType, _ width: Int, _ height: Int, animate: Bool = false) throws -> Data {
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
            if height > 16000 {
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
            let delay = gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyAPNGDelayTime
            CGImageDestinationAddImage(writer, c.makeImage()!, animate ? [key: [delay: 0.15]] as CFDictionary : nil)
        }
        guard CGImageDestinationFinalize(writer) else { throw ClientError("测试图片写入失败") }
        return bytes as Data
    }
}

extension PanelCheck {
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
        let view = NSHostingView(rootView: HStack(alignment: .top, spacing: 24) {
            ScrollView {
                CommentColumn(library: library, player: library.idlePlayer, entries: [first, single],
                              limit: 5, highlights: [[featured], []])
                    .frame(width: 390)
            }.frame(width: 396)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("四张图").font(.headline)
                    CommentGrid(pictures: [gif, portrait, long, still], display: display)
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
