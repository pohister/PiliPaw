import SwiftUI

private final class MentionFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET", url.path == "/x/polymer/web-dynamic/v1/mention/search"
        else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let body = #"{"code":0,"data":{"groups":[{"items":[{"uid":"613","name":"阿明"}]}]}}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension PanelCheck {
    static func mentionEditors() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MentionFixture.self]
        let api = BiliService(session: URLSession(configuration: config))
        let library = Library(api: api)
        let person = SocialTarget(id: "613", name: "阿明")
        let prefix = "🙂一起", suffix = "去看电影"
        let old = prefix + suffix
        let message = prefix + "@" + suffix
        guard let location = MentionInsertion.typed(from: old, to: message) else { throw ClientError("未识别光标处 @") }
        try check(MentionInsertion.typed(from: "foo", to: "foo@") == nil &&
                  MentionInsertion.typed(from: "", to: "粘贴 @昵称 ") == nil, "输入邮件或粘贴触发提及")
        var text = message, extras = ReplyExtras()
        let caret = try extras.insert(person, into: &text, at: location)
        let fields = try await extras.fields(message: text, api: api, user: 1)
        let ids = try JSONDecoder().decode([String: Int].self, from: Data((fields["at_name_to_mid"] ?? "").utf8))
        try check(text == prefix + "@阿明 " + suffix && caret == 8, "提及后的光标未保留后文")
        let removed = try await extras.fields(message: old, api: api, user: 1)
        try check(ids == ["阿明": 613] && removed["at_name_to_mid"] == nil, "评论提及编号或删除有误")
        var conflicting = text
        let second = SocialTarget(id: "614", name: "阿明")
        do {
            _ = try extras.insert(second, into: &conflicting, at: MentionInsertion(conflicting))
            throw NSError(domain: "同名评论提及覆盖了另一位用户", code: 1)
        } catch is ClientError {
            try check(conflicting == text && extras.mentions["阿明"] == 613, "同名冲突破坏了原有提及")
        }
        var draft = SocialDraft()
        draft.text = message
        try draft.mention(person, at: location)
        let nodes = draft.segments(card: nil)
        try check(nodes.map { $0.text("raw_text") } == [prefix, "@阿明", " " + suffix] &&
                  nodes[1].int("type") == 2 && nodes[1].int("biz_id") == 613, "动态提及顺序或编号不对")
        var duplicated = SocialDraft()
        duplicated.text = "等你 @"
        try duplicated.mention(person)
        try duplicated.mention(second)
        let segments = duplicated.segments(card: nil)
        try check(segments.filter { $0.int("type") == 2 }.map { $0.int("biz_id") } == [613, 614] &&
                  segments.map { $0.text("raw_text") }.joined() == "等你 @阿明 @阿明 ", "两个同名动态提及混淆，或重复插入 @")
        print("PASS selected @ resolves to comment UID and structured post token, removal, emoji, email and paste")

        let state = SheetState(api: api)
        let space = Workspace(.comment(7, nil), player: nil)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        for reply in [true, false] {
            let content: AnyView
            if reply {
                content = AnyView(ReplyEditor(library: library, space: space, state: state, aid: 7, parent: nil, type: 1))
            } else {
                content = AnyView(RichPostEditor(library: library, original: nil, topic: nil) {})
            }
            let host = NSHostingView(rootView: content.frame(width: 620, height: reply ? 360 : 530))
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.contentView = host
            window.center()
            window.makeKeyAndOrderFront(nil)
            try await wait("编辑窗口未激活") { window.isKeyWindow }
            defer { window.orderOut(nil) }
            func input() -> NSTextView? { window.inputView(NSTextView.self) { $0.isEditable && !$0.isFieldEditor } }
            try await wait("没有正文输入框") { input() != nil }
            let editor = input()!
            try check(window.makeFirstResponder(editor), "正文无法获得焦点")
            try await Task.sleep(for: .milliseconds(120))
            editor.insertText(old, replacementRange: editor.selectedRange())
            editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
            try await Task.sleep(for: .milliseconds(80))
            editor.insertText(reply ? "@" : "＠", replacementRange: editor.selectedRange())
            func results() -> NSTableView? {
                for child in NSApp.windows where child !== window && child.isVisible {
                    if let list = child.inputView(NSTableView.self), list.numberOfRows > 0 { return list }
                }
                return nil
            }
            try await Task.sleep(for: .milliseconds(350))
            try await wait("键入 @ 未出现候选用户") { results() != nil }
            let list = results()!, picker = list.window!
            try await featureShot(picker.windowNumber, reply ? "reply-lookup" : "post-lookup")
            try check(picker.editingText, "打开提及后未聚焦用户搜索框")
            let rect = list.rect(ofRow: 0)
            let point = list.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: picker.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!, atStart: false)
            }
            try await wait("未完成选人") { !picker.isVisible }
            try await Task.sleep(for: .milliseconds(130))
            let expected = reply ? text : draft.text
            try check(input()?.string == expected && (!reply || state.message == expected), "输入框内容与提交内容不同")
            guard let updated = input(), window.firstResponder === updated,
                  updated.selectedRange().location == expected.utf16.count - suffix.utf16.count
            else { throw ClientError("光标没有回到提及之后") }
            updated.insertText("明天", replacementRange: updated.selectedRange())
            try await Task.sleep(for: .milliseconds(100))
            try check(updated.string.hasSuffix(" 明天去看电影"), "继续输入时原有后文被覆盖")
            try await featureShot(window.windowNumber, reply ? "reply-mention" : "post-mention")
            let prior = updated.string
            updated.setMarkedText("@", selectedRange: NSRange(location: 1, length: 0),
                                  replacementRange: updated.selectedRange())
            try await Task.sleep(for: .milliseconds(120))
            try check(updated.hasMarkedText() && results() == nil, "组字过程中弹出了用户列表")
            updated.insertText("再", replacementRange: updated.markedRange())
            try await Task.sleep(for: .milliseconds(100))
            try check(updated.string == prior.replacingOccurrences(of: suffix, with: "再" + suffix), "组字结果错位")
            updated.insertText("@", replacementRange: updated.selectedRange())
            try await wait("第二次提及未出现") { results() != nil }
            let cancel = results()!.window!
            try await Task.sleep(for: .milliseconds(180))
            let unchanged = updated.string
            escape(cancel)
            if cancel is ReadingPanel {
                try await wait("Esc 未先退出用户搜索框") { cancel.isVisible && !cancel.editingText }
                escape(cancel)
            }
            try await wait("取消选人未关窗") { !cancel.isVisible }
            try check(updated.string == unchanged && unchanged.contains("再@去"), "取消选择改写了正文")
            print("PASS", reply ? "reply" : "post", "picker, typing at caret, marked composition and cancel")
        }
    }
}
