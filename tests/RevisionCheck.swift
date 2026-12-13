import AppKit
import WebKit

// No network or existing cookies. The editor runs in a nonpersistent web view
// and uses the same isolated WebKit world as the in-app revision panel.
@MainActor enum RevisionCheck {
    static func read(owner: Int) async throws {
        let api = BiliService.shared
        let data = try await api.socialFeed(mid: owner)
        let own = data.items("items").compactMap { Post($0) }.filter { $0.mid == owner && $0.editable }
        guard let post = own.first(where: { $0.hasOpus }) ?? own.first else {
            print("SKIP no editable original in first page")
            return
        }
        switch try await api.revisionPlan(post.id, owner: owner) {
        case .remote(let resolved):
            try ContractCheck.check(resolved.id == post.id && resolved.mid == owner && resolved.revision != nil, "未生成原文修改稿")
            print("PASS verified native editing plan, read only")
        case .local(let draft):
            try ContractCheck.check(draft.id == post.id && draft.owner == owner && draft.route != nil, "未定位站内原文")
            print("PASS verified site editor route, read only")
        }
    }

    static func run() async throws {
        let route = DynamicOriginalRoute.column(438)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 590, height: 350), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let editor = WKWebView(frame: window.contentView!.bounds, configuration: config)
        window.contentView = editor
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        editor.loadHTMLString("""
            <meta charset=utf-8><title>原文修订测试</title>
            <div contenteditable=true id=editor><b id=word>原来的文字</b><img alt="图片"><i>原来的文字</i></div>
            <textarea id=text>标题</textarea><input id=private type=password value='标题'>
            """, baseURL: route.url)
        let deadline = CACurrentMediaTime() + 5
        while editor.isLoading && CACurrentMediaTime() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try ContractCheck.check(editor.url == route.url && !editor.isLoading, "模拟编辑器没有就绪")
        func evaluate(_ js: String) async throws -> Bool {
            try await editor.evaluateJavaScript(js) as? Bool == true
        }
        let setup = """
            document.getElementById('editor').focus();
            const n=document.getElementById('word').firstChild;
            window.getSelection().setBaseAndExtent(n,0,n,n.length);
            true
            """
        try ContractCheck.check(try await evaluate(setup), "没有选中原文")
        let change = SocialLayoutDraft.Change(id: 0, name: "正文", old: "原来的文字", new: "新文字 <b> & '中文'")
        func reject(_ target: DynamicOriginalRoute, _ edit: SocialLayoutDraft.Change) async throws {
            do { try await target.apply(edit, to: editor) } catch is ClientError { return }
            throw ClientError("编辑器未拒绝目标不符的操作")
        }
        try await reject(.column(123), change)
        try await reject(route, .init(id: 0, name: "正文", old: "其他文字", new: "覆盖"))
        try await route.apply(change, to: editor)
        try ContractCheck.check(try await evaluate("""
            document.querySelector('b').textContent === "新文字 <b> & '中文'" &&
            document.querySelectorAll('b').length === 1 && document.querySelector('i').textContent === '原来的文字' &&
            document.querySelector('img').alt === '图片'
            """), "混排的相邻文字、格式或图片被替换")
        let title = SocialLayoutDraft.Change(id: -1, name: "标题", old: "标题", new: "新标题")
        _ = try await evaluate("document.getElementById('private').focus();document.getElementById('private').select();true")
        try await reject(route, title)
        _ = try await evaluate("document.getElementById('text').focus();document.getElementById('text').select();true")
        try await route.apply(title, to: editor)
        try await route.apply(.init(id: 1, name: "追加", old: "", new: "结尾"), to: editor)
        try ContractCheck.check(try await evaluate("document.querySelector('textarea').value === '新标题结尾'"), "追加文字错误")
        print("PASS WebKit revision selection, article identity, adjacent media, styling, title, caret, mismatched text")
    }
}
