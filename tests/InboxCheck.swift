import Foundation

@MainActor enum InboxCheck {
    private static func check(_ result: Bool, _ message: String) throws {
        guard result else { throw ClientError(message) }
    }

    static func run() async throws {
        let pages: [Community] = [.sessions, .reply, .at, .likes]
        try check(pages.map { InboxNoticeScope($0).rawValue } == MobileNoticePage.roots, "提醒设置入口不匹配")
        let initial: Object = [
            "msg_notify": 1, "set_comment": 0, "set_at": 2, "set_like": 5,
            "set_recv_reply": 1, "set_new_follow": 0, "set_recv_like": 0, "receive_unfollow_msg": 1,
        ]
        func rows(_ scope: InboxNoticeScope) -> [String] {
            InboxNoticeField.available(scope, data: initial, permissions: [:]).map(\.id)
        }
        try check(rows(.replies) == ["set_comment", "set_recv_reply"], "回复范围")
        try check(rows(.mentions) == ["set_at", "set_recv_reply"], "提及范围")
        try check(rows(.likes) == ["set_like", "set_recv_like"], "赞与喜欢的枚举应分别处理")
        try check(rows(.all).count == 7 && !rows(.all).contains("receive_unfollow_msg"), "未授权开关")
        let only = InboxNoticeField.available(.mentions, data: ["set_at": NSNull(), "set_comment": 1], permissions: [:])
        try check(only.isEmpty, "未下发的选项被当作默认值")
        let patch = ["set_like": 0, "set_recv_like": 2, "set_new_follow": 2]
        let action = SocialPreferenceEdit.fields(patch)
        let fields = action.request.1
        try check(fields["set_like"] == "0" && fields["set_recv_like"] == "2" && fields["set_at"] == nil, "误写未选中设置")
        var calls = [String]()
        let latest = try await action.confirmed(previous: initial) { source in
            calls.append(source.rawValue)
            return calls.count == 1 ? initial : initial.merging(patch) { _, new in new }
        } write: { calls.append("write") }
        try check(calls == ["消息接收", "write", "消息接收"] && latest.int("set_new_follow") == 2, "提交前检查与回读")
        for failure in 0...3 {
            var writes = 0
            var accepted = false
            do {
                _ = try await action.confirmed(previous: initial) { _ in
                    if failure == 0 { return [:] }
                    if failure == 1 { return ["set_like": 0, "set_recv_like": 0, "set_new_follow": 0] }
                    return initial
                } write: {
                    writes += 1
                    if failure == 2 { throw URLError(.timedOut) }
                }
                accepted = true
            } catch is ClientError {
                try check(failure != 2, "未传递网络错误")
            } catch let e as URLError where e.code == .timedOut {
                try check(failure == 2, "写入时机")
            }
            try check(!accepted && writes == (failure < 2 ? 0 : 1), "过期、拒绝或未生效的修改不能提示成功或自动重发")
        }
        print("PASS web inbox 0/17/18/19, independent options, gate, preflight, readback, no replay")
    }

    // Read only account fields exposed to the web session. Never print an
    // account identifier, preference value, block word or message.
    static func read(_ library: Library) async throws {
        guard let user = library.account?.mid else { throw ClientError("账号未登录") }
        let session = SocialAccount(library: library, user: user)
        let store = RemoteInboxStore(initial: .all, remindersOnly: true)
        await store.load(user)
        try session.check()
        if let error = store.error { throw ClientError(error) }
        try check(!store.busy && !store.loadedWords && store.session == user && store.entries.isEmpty, "首屏加载异常")
        for page in InboxNoticeScope.allCases {
            store.scope = page
            let controls = store.fields
            print("web inbox root", page.rawValue, "fields", controls.map(\.id).joined(separator: ","))
            try check(!controls.isEmpty, "站点未返回这一组可用的设置")
        }
    }
}
