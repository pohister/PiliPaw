import SwiftUI

private let messageHost = "api.vc.bilibili.com"
private let messageReferrer = "https://message.bilibili.com/"
private let sessionPath = "/session_svr/v1/session_svr/"
private let settingsPath = "/link_setting/v1/link_setting/"

enum ChatPayload {
    case text(String)
    case share(Video)
    case image(SocialPhoto)
    case withdraw(String)
    func fields(to mid: Int, user: Int) throws -> (String, [String: String]) {
        var content = ""
        if case .text(let value) = self { content = value }
        let (path, base) = try Interaction.privateMessage(mid, content).payload(user: user)
        var fields = base
        switch self {
        case .text:
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ClientError("请输入内容") }
        case .share(let video):
            let (kind, data) = try video.shareCard()
            fields["msg[msg_type]"] = String(kind)
            fields["msg[content]"] = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        case .image(let image):
            fields["msg[msg_type]"] = "2"
            fields["msg[content]"] = String(
                decoding: try JSONSerialization.data(withJSONObject: image.chat), as: UTF8.self)
        case .withdraw(let key):
            guard let id = UInt64(key), id > 0 else { throw ClientError("消息编号无效") }
            fields["msg[msg_type]"] = "5"
            fields["msg[content]"] = key
        }
        return (path, fields)
    }
}

enum ChatCommand {
    case pin(Bool)
    case remove
    case read(String)
    case mute(Bool)
    case groupMute(Bool)
    case push(Bool)
    func fields(to mid: Int, user: Int) -> (String, [String: String]) {
        var fields = ["build": "0", "mobi_app": "web"]
        switch self {
        case .mute(let yes), .groupMute(let yes):
            fields["uid"] = "\(user)"
            if case .groupMute = self { fields["dnd_group_id"] = "\(mid)" } else { fields["dnd_uid"] = "\(mid)" }
            fields["setting"] = yes ? "1" : "0"
            return (settingsPath + "set_msg_dnd", fields)
        case .push(let yes):
            fields["talker_uid"] = "\(mid)"
            fields["setting"] = yes ? "0" : "1"
            return (settingsPath + "set_push_ss", fields)
        default:
            fields["session_type"] = "1"
            fields["talker_id"] = "\(mid)"
            if case .pin(let yes) = self {
                fields["op_type"] = yes ? "0" : "1"
                return (sessionPath + "set_top", fields)
            }
            if case .read(let seq) = self {
                fields["ack_seqno"] = seq
                return (sessionPath + "update_ack", fields)
            }
            return (sessionPath + "remove_session", fields)
        }
    }
}
extension BiliService {
    func chatSend(_ message: ChatPayload, to mid: Int, user: Int, group: Bool = false) async throws {
        let (path, base) = try message.fields(to: mid, user: user)
        var fields = base
        fields["from_firework"] = "0"
        if group { fields["msg[receiver_type]"] = "2" }
        let params = [
            "w_sender_uid": "\(user)", "w_receiver_id": "\(mid)", "w_dev_id": fields["msg[dev_id]"]!,
        ]
        _ = try await request(
            path, params, signed: true, host: messageHost, referer: messageReferrer, form: fields, user: user)
    }
    func chatCommand(_ action: ChatCommand, to mid: Int, user: Int) async throws {
        let (path, params) = action.fields(to: mid, user: user)
        guard path.hasPrefix(sessionPath) else {
            _ = try await request(path, host: messageHost, referer: messageReferrer, form: params, user: user)
            return
        }
        // Session operations sign all fields, including both CSRF fields.
        let transport = session
        let verified = try await prepared(path, host: messageHost, form: params, user: user)
        guard let body = verified.httpBody,
            let signedFields = URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?.queryItems
        else { throw ClientError("会话参数错误") }
        var form = Dictionary(uniqueKeysWithValues: signedFields.map { ($0.name, $0.value ?? "") })
        if case .read = action {
            guard transport === session else { throw CancellationError() }
            _ = try await request(path, form, signed: true, host: messageHost, referer: messageReferrer)
        } else {
            let signed = try await prepared(path, form, signed: true, host: messageHost)
            guard transport === session, let url = signed.url,
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            else { throw CancellationError() }
            for item in items where item.name == "wts" || item.name == "w_rid" { form[item.name] = item.value }
            _ = try await request(path, host: messageHost, referer: messageReferrer, form: form, user: user)
        }
    }
    func notification(_ row: CommunityRow, kind: Community, user: Int, remove: Bool) async throws {
        if kind == .sessions {
            try await chatCommand(.remove, to: row.mid, user: user)
            return
        }
        guard let id = Int(row.id), id > 0 else { throw ClientError("通知编号无效") }
        if kind == .system {
            let body: Object = ["ids": [id], "station_ids": [], "type": 4, "mobi_app": "android"]
            _ = try await request(
                "/x/sys-msg/del_notify_list", ["mobi_app": "android"], host: "message.bilibili.com",
                referer: messageReferrer, user: user, json: try JSONSerialization.data(withJSONObject: body))
            return
        }
        var fields = [
            "tp": kind == .likes ? "0" : kind == .reply ? "1" : "2", "id": row.id, "mobi_app": "web", "build": "0",
        ]
        if !remove {
            fields["platform"] = "web"
            fields["notice_state"] = row.silenced ? "0" : "1"
        }
        _ = try await request(
            "/x/msgfeed/" + (remove ? "del" : "notice"), referer: messageReferrer, form: fields, user: user)
    }
}

@MainActor final class ChatOptions: ObservableObject {
    @Published var blocked = false
    @Published var report = false
    @Published var confirmPush = false
    @Published var muted = false
    @Published var push = false
    @Published var hasPush = false
    @Published var loaded = false
    @Published var busy = false
    @Published var confirm = false
    @Published var error: String?
    let api = BiliService.shared
    func run(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
    func load(_ mid: Int, user: Int) {
        run {
            let info = try await self.api.socialPush(mid, user: user)
            let dnd = try await self.api.socialMute(mid, user: user)
            guard info["follow_status"] != nil, let setting = dnd.items("uid_settings").first?["setting"] as? NSNumber
            else { throw ClientError("会话设置返回不完整") }
            self.blocked = info.int("follow_status") == 128
            self.hasPush = info.int("show_push_setting") == 1
            self.push = info.int("push_setting") == 0
            self.muted = setting.intValue == 1
            self.loaded = true
        }
    }
}

struct ChatSettings: View {
    @ObservedObject var library: Library
    let mid: Int
    let name: String
    @StateObject private var state = ChatOptions()
    var user: Int { library.account?.mid ?? 0 }
    var body: some View {
        SocialChild(title: "会话设置 · " + name) {
            Form {
                if state.loaded {
                    Toggle(
                        "消息免打扰",
                        isOn: Binding(
                            get: { state.muted },
                            set: { yes in
                                state.run {
                                    try await state.api.chatCommand(.mute(yes), to: mid, user: user)
                                    state.muted = yes
                                }
                            }))
                    if state.hasPush {
                        Toggle(
                            "接收推送",
                            isOn: Binding(
                                get: { state.push },
                                set: { yes in
                                    if yes {
                                        state.run {
                                            try await state.api.chatCommand(.push(true), to: mid, user: user)
                                            state.push = true
                                        }
                                    } else {
                                        state.confirmPush = true
                                    }
                                }))
                    }
                    Button(state.blocked ? "移出黑名单" : "加入黑名单") { state.confirm = true }
                } else if !state.busy {
                    Button("重新加载") { state.load(mid, user: user) }
                }
                if mid != user { Button("举报用户资料…") { state.report = true } }
                if state.busy { ProgressView().controlSize(.small) }
                if let error = state.error { Text(error).foregroundStyle(.red) }
                Text("以上设置会同步到哔哩哔哩账号。").font(.caption).foregroundStyle(.secondary)
            }.formStyle(.grouped).disabled(state.busy)
        }
        .task { state.load(mid, user: user) }
        .childWindow("举报用户资料", isPresented: $state.report) {
            SocialReportView(library: library, mid: mid, name: name)
        }
        .alert("关闭此账号的内容推送？", isPresented: $state.confirmPush) {
            Button("取消", role: .cancel) {}
            Button("确认关闭") {
                state.run {
                    try await state.api.chatCommand(.push(false), to: mid, user: user)
                    state.push = false
                }
            }
        } message: {
            Text("不再接收该账号的图文与稿件推送，通知类消息仍会送达。")
        }
        .alert(state.blocked ? "解除对 \(name) 的屏蔽？" : "将 \(name) 加入黑名单？", isPresented: $state.confirm) {
            Button("取消", role: .cancel) {}
            Button("确认", role: .destructive) {
                state.run {
                    try await state.api.submit(.follow(mid, state.blocked ? 6 : 5), user: user)
                    state.blocked.toggle()
                }
            }
        } message: {
            if !state.blocked { Text("加入黑名单可能同时解除关注。") }
        }
    }
}
struct MessagePreferences: View {
    @ObservedObject var library: Library
    var initial: InboxNoticeScope = .all
    var body: some View {
        SocialChild(title: "消息设置") {
            RemoteInboxSettings(library: library, initial: initial) {
                SocialNotificationSettings(library: library, showAccountLink: false)
                LocalMessageSettings(library: library)
            }.id(library.account?.mid)
        }
    }
}
func socialFiltered(_ text: String, words: String) -> Bool {
    words.split(whereSeparator: \.isNewline).contains { part in
        let keyword = part.trimmingCharacters(in: .whitespaces)
        return !keyword.isEmpty && text.localizedCaseInsensitiveContains(keyword)
    }
}

enum SocialLink: Equatable {
    case video(String)
    case audio(Int)
    case post(String)
    case article(Int)
    case author(Int)
    init?(_ text: String) {
        guard !text.isEmpty else { return nil }
        if text.range(of: "au", options: .caseInsensitive) != nil,
            case .catalogLink(.music, let key)? = CatalogKind.route(text), key.hasPrefix("au"),
            let sid = Int(key.dropFirst(2))
        {
            self = .audio(sid)
            return
        }
        if text.range(of: "BV", options: .caseInsensitive) != nil, let id = Video.identifier(in: text) {
            self = .video(id)
            return
        }
        if let url = URL(string: text), let native = Self.native(url) {
            self = native
            return
        }
        guard let url = URL(string: https(text)), let host = url.host, host.hasSuffix(".bilibili.com") else {
            return nil
        }
        let path = url.pathComponents
        guard let last = path.last else { return nil }
        if host == "live.bilibili.com", let room = Int(last), room > 0 {
            self = .video("live:" + String(room))
        } else if let series = Video.pgc(text) {
            self = .video(series.id)
        } else if host == "t.bilibili.com" || path.contains("opus") || path.contains("dynamic") {
            guard UInt64(last) != nil else { return nil }
            self = .post(last)
        } else if last.hasPrefix("av"), let aid = Int(last.dropFirst(2)), let video = Self.archive(aid) {
            self = video
        } else if host == "space.bilibili.com", let mid = Int(last) {
            self = .author(mid)
        } else if last.hasPrefix("cv"), let id = Int(last.dropFirst(2)) {
            self = .article(id)
        } else {
            return nil
        }
    }
    @MainActor func open(_ library: Library, title _: String = "") {
        switch self {
        case .video(let id):
            library.open(Video(id: id, title: id))
        case .audio(let sid): library.show(.catalogLink(.music, "au\(sid)"))
        case .article(let id): library.show(.article(id))
        case .author(let mid): library.show(.author(mid))
        case .post(let id): library.show(.dynamicDetail(id))
        }
    }
}

struct LocalMessageSettings: View {
    @ObservedObject var library: Library
    @AppStorage("socialHidePreview") var hidePreview = false
    @AppStorage("socialHideImages") var hideImages = false
    @AppStorage("socialKeywords") var words = ""
    @AppStorage("socialRefresh") var refresh = false
    var body: some View {
        Section("本机显示") {
            Toggle("隐藏会话列表的私信预览", isOn: $hidePreview)
            Toggle("隐藏收到的图片", isOn: $hideImages)
            Toggle("会话打开时每 30 秒刷新", isOn: $refresh)
        }
        Section("屏蔽词 · 每行一个") {
            TextEditor(text: $words).pointerHighlight().font(.body).frame(minHeight: 90)
            Text("会在这台 Mac 上隐藏包含关键词的来信与通知，原消息仍保留在账号中。").font(.caption).foregroundStyle(.secondary)
        }
        Section("账号设置") {
            Button("管理黑名单") { library.show(.community(.blocked), login: true) }
            Text("打开私信后点“会话设置”可开启免打扰、修改推送和屏蔽对方。").font(.callout).foregroundStyle(.secondary)
        }
    }
}
