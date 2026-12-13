import WebKit

@main struct ComicCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try offline()
                if CommandLine.arguments.contains("--public") { try await publicSite() }
                exit(0)
            } catch {
                print("FAIL", error.localizedDescription)
                exit(1)
            }
        }
        app.run()
    }

    @MainActor static func offline() throws {
        guard case .catalogLink(.comics, "mc12/34")? = CatalogKind.route("mc12/34"),
            case .catalogLink(.comics, "mc12")? = CatalogKind.route("https://manga.bilibili.com/m/detail/mc12"),
            case .catalogLink(.comics, "mc12/34")? = CatalogKind.route(
                "https://manga.bilibili.com/mc12/34?from=share"),
            ComicAddress("https://manga.bilibili.com.invalid/mc12/34") == nil,
            ComicAddress("https://manga.bilibili.com:987/mc12/34") == nil,
            ComicAddress("mc0/34") == nil, ComicAddress("mc12/34/56") == nil,
            ComicAddress("mc12/-1") == nil, ComicAddress("mc12/0") == nil
        else {
            throw ClientError("章节及目录链接")
        }
        guard let first = ComicPosition("1 / 3"), !first.allows(forward: false), first.allows(forward: true),
            let last = ComicPosition(" 3/3\n"), last.allows(forward: false), !last.allows(forward: true),
            ComicPosition("0/1") == nil, ComicPosition("2/1") == nil, ComicPosition("1 / —") == nil
        else {
            throw ClientError("原生翻页边界")
        }
        let start = ComicEpisode(["id": 1, "ord": 1, "is_locked": false])!
        let next = ComicEpisode(["id": 2, "ord": 2, "is_locked": false])!
        let locked = ComicEpisode(["id": 3, "ord": 3, "is_locked": true])!
        let extra = ComicEpisode(["id": 4, "ord": 4, "is_locked": false])!
        let list = [start, next, locked, extra]
        for order in [list, Array(list.reversed())] {
            let session = ComicReaderSession(bookID: 12, chapters: order, start: next)
            guard session.neighbor(forward: false)?.id == start.id, session.neighbor(forward: true) == nil else {
                throw ClientError("正序与倒序目录中的加锁边界")
            }
        }
        let model = ComicReading()
        model.select(locked, bookID: 12)
        guard model.current == nil, model.site == locked.official(12) else { throw ClientError("加锁章节应交给官网") }
        model.site = nil
        model.select(next, bookID: 12)
        guard model.current?.id == next.id, model.site == nil else { throw ClientError("可阅读章节") }
        print("PASS comic routes, page boundaries, chapter order and lock checks")
    }

    @MainActor static func expect(_ session: ComicReaderSession, page: Int) async throws {
        for _ in 0..<100 {
            if session.page?.index == page && !session.turning { return }
            if session.problem != nil { throw ClientError("站点阅读器加载失败") }
            try await Task.sleep(for: .milliseconds(160))
        }
        throw ClientError("站点未显示预期页码 \(page)，当前 \(session.page?.label ?? "未知")")
    }

    @MainActor static func publicSite() async throws {
        let service = BiliService()
        let catalog = try await service.catalogComic(26009)
        guard let chapter = catalog.chapters.first(where: { $0.id == 300318 && $0.available }) else {
            throw ClientError("公开样本已不在可读目录内")
        }
        let session = ComicReaderSession(bookID: 26009, chapters: catalog.chapters, start: chapter)
        let browser = session.makeBrowser(store: .nonPersistent())
        browser.frame = NSRect(x: 0, y: 0, width: 1050, height: 780)
        let window = NSPanel(
            contentRect: browser.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.alphaValue = 0.02
        window.contentView = browser
        window.orderFrontRegardless()
        window.makeFirstResponder(browser)
        defer {
            session.stop()
            window.orderOut(nil)
            window.contentView = nil
        }
        session.open(chapter)
        try await expect(session, page: 1)
        guard let total = session.page?.total, total > 1 else { throw ClientError("公开章节缺少页数") }
        print("PASS guest WebKit reader with", total, "pages")
        try await Task.sleep(for: .milliseconds(550))
        session.turn(forward: true)
        try await expect(session, page: 2)
        try await Task.sleep(for: .milliseconds(550))
        session.turn(forward: false)
        try await expect(session, page: 1)
        print("PASS native controls 1 -> 2 -> 1 via official reader")
        guard let next = session.neighbor(forward: true) else { throw ClientError("公开样本没有可访问的下一话") }
        session.open(next)
        try await expect(session, page: 1)
        guard session.chapter.id == next.id, session.neighbor(forward: false)?.id == chapter.id else {
            throw ClientError("官网章节切换")
        }
        print("PASS next unlocked chapter and first page")
    }
}
