import SwiftUI

struct LiveChatList: View {
    @ObservedObject var player: Playback
    let keyword: String
    var onlyHighlights = false
    @AppStorage("liveBlockWords") var blocked = ""
    @AppStorage("liveBlockUsers") var owners = ""
    @AppStorage("liveHideEmoji") var hideEmoji = false
    @AppStorage("liveHideMedal") var hideMedal = false
    private var filtered: [RoomLine] {
        let hidden = Set(owners.split(separator: "\n").map(String.init))
        let rows = onlyHighlights ? player.highlights : player.liveLines
        return rows.reversed().filter {
            !hidden.contains(String($0.uid)) && !($0.text.matchesBlockedWords(blocked))
                && player.liveShield.allows($0) && (!hideEmoji || $0.emote.isEmpty)
                && (keyword.isEmpty || ($0.author + $0.text).localizedCaseInsensitiveContains(keyword))
        }
    }
    var body: some View {
        VStack {
            HStack {
                Image(systemName: player.roomConnected ? "dot.radiowaves.left.and.right" : "ellipsis.bubble")
                Text(player.roomConnected ? "已连接实时消息" : player.showBullets ? "等待直播消息" : "直播弹幕已关闭")
                Spacer()
                if !player.showBullets {
                    Button("开启弹幕") { player.showBullets = true }
                } else if player.bulletError != nil {
                    Button("重新连接") { player.startLiveChat() }
                }
            }.font(.callout).foregroundStyle(.secondary)
            if let warning = player.roomWarning { Text(warning).font(.caption).foregroundStyle(.secondary) }
            let rows = filtered
            List(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if row.isHighlighted { Text("¥\(row.price)").fontWeight(.semibold).foregroundStyle(.orange) }
                    if !hideMedal && !row.medal.isEmpty {
                        Text(row.medal).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.cyan.opacity(0.15), in: .capsule)
                    }
                    Text(row.author).fontWeight(.medium).foregroundStyle(.secondary).lineLimit(1)
                    if !row.emote.isEmpty {
                        Cover(url: row.emote, width: 96).frame(width: 38, height: 38).clipShape(
                            .rect(cornerRadius: 5))
                    }
                    Text(row.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.padding(.vertical, 3).pointerHighlight().contextMenu {
                    let action = BarrageAction(player: player, line: row)
                    Button("复制弹幕", action: action.copy)
                    if action.canReport { Button("举报…", action: action.report) }
                    Button("在本机屏蔽此内容") { action.block(sender: false) }
                    if row.uid > 0 {
                        Button("在本机屏蔽此用户") { action.block(sender: true) }
                    }
                }
            }.overlay {
                if rows.isEmpty { Text(onlyHighlights ? "暂无醒目留言" : "暂无匹配的消息").foregroundStyle(.secondary) }
            }
        }
    }
}

struct RoomEmote: Identifiable {
    let id: String
    let name: String
    let icon: String
    let inline: Bool
    let available: Bool
}
struct RoomMedal: Identifiable {
    let id: Int
    let title: String
    let streamer: String
    let level: Int
    let wearing: Bool
    let progress: Int
    let next: Int
}

enum LivePage: String, CaseIterable {
    case chat = "实时弹幕"
    case highlights = "醒目留言"
    case emotes = "表情"
    case medals = "粉丝勋章"
    case blocks = "屏蔽规则"
}

@MainActor final class LivePanelModel: ObservableObject {
    @Published var page = LivePage.chat
    @Published var error: String?
    @Published var note: String?
    @Published var busy = false
    @Published var search = ""
    @Published var text = ""
    @Published var customEmote: RoomEmote?
    @Published var emotes = [RoomEmote]()
    @Published var medals = [RoomMedal]()
    @Published var medalPage = 0
    @Published var more = false
    @Published var word = ""
    @Published var uid = ""
    @Published var deleting: RoomMedal?
    private(set) var requestedMedalPage: Int?
    let api = BiliService.shared
    let host = "api.live.bilibili.com"

    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        requestedMedalPage = nil
        error = nil
        note = nil
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() } catch { self.error = error.localizedDescription }
        }
    }
    func loadEmotes(_ room: String) async throws {
        let result = try await api.request(
            "/xlive/web-ucenter/v2/emoticon/GetEmoticons", ["platform": "pc", "room_id": room],
            host: host, referer: "https://live.bilibili.com/" + room
        ).object("data")
        var seen = Set<String>()
        emotes = result.items("data").flatMap { section in
            section.items("emoticons").compactMap { row -> RoomEmote? in
                let plain = section.int("pkg_type") == 3
                let id = plain ? row.text("emoji") : row.text("emoticon_unique")
                guard !id.isEmpty, seen.insert(id).inserted else { return nil }
                return RoomEmote(
                    id: id, name: row.text("emoji"), icon: https(row.text("url")), inline: plain,
                    available: row["perm"] == nil || row.int("perm") == 1)
            }
        }
    }
    func loadMedals(_ room: String, page: Int) async throws {
        requestedMedalPage = page
        var query = ["page": String(page), "page_size": "20"]
        if !room.isEmpty { query["room_id"] = room }
        let data = try await api.request(
            "/xlive/app-ucenter/v1/fansMedal/panel", query, host: host,
            referer: "https://live.bilibili.com/" + room
        ).object("data")
        if page == 1 { medals.removeAll() }
        var known = Set(medals.map(\.id))
        let rows = data.items("special_list") + data.items("list")
        let additions = rows.compactMap { row -> RoomMedal? in
            let meta = row.object("uinfo_medal")
            let status = row.object("medal")
            let id = meta.int("id")
            guard id > 0, known.insert(id).inserted else { return nil }
            return RoomMedal(
                id: id, title: meta.text("name"), streamer: row.object("anchor_info").text("nick_name"),
                level: meta.int("level"), wearing: status.int("wearing_status") == 1,
                progress: status.int("intimacy"), next: status.int("next_intimacy"))
        }
        medals += additions
        medalPage = page
        more = !additions.isEmpty && data.object("page_info").int("has_more") == 1
    }
    func medal(_ item: RoomMedal, room: String, user: Int, remove: Bool = false) {
        run {
            let suffix = remove ? "/web_room/del_medal" : (item.wearing ? "/take_off" : "/wear")
            var form = remove ? [:] : ["room_id": "0", "target_id": "0"]
            if !item.wearing || remove { form["medal_id"] = String(item.id) }
            _ = try await self.api.request(
                "/xlive/app-ucenter/v1/fansMedal" + suffix, host: self.host,
                referer: "https://live.bilibili.com/" + room, form: form, user: user)
            self.note = "粉丝勋章已更新"
            try await self.loadMedals(room, page: 1)
        }
    }
    func send(room: String, user: Int) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let emote = customEmote
        run {
            let (path, params) = try Interaction.liveMessage(room, emote?.id ?? message).payload(user: user)
            var fields = params
            if emote != nil {
                fields["dm_type"] = "1"
                fields["emoticonOptions"] = "[object Object]"
            }
            _ = try await self.api.request(
                path, ["web_location": "444.8"], signed: true, host: self.host,
                referer: "https://live.bilibili.com/" + room, form: fields, user: user)
            self.text = ""
            self.customEmote = nil
            self.note = "直播弹幕已发送"
        }
    }
    func changeShield(_ value: String, person: Bool, add: Bool, room: String, user: Int, player: Playback) {
        run {
            let path =
                person
                ? "/liveact/shield_user"
                : "/xlive/web-ucenter/v1/banned/" + (add ? "AddShieldKeyword" : "DelShieldKeyword")
            let form = person ? ["uid": value, "roomid": room, "type": add ? "1" : "0"] : ["keyword": value]
            let response = try await self.api.request(
                path, host: self.host, referer: "https://live.bilibili.com/" + room,
                form: form, user: user)
            guard player.video.id == "live:" + room, player.user == user else { return }
            if person {
                player.liveShield.users[value] = add ? response.object("data").text("uname") : nil
                self.uid = ""
            } else {
                if add {
                    player.liveShield.words.append(value)
                } else {
                    player.liveShield.words.removeAll { $0 == value }
                }
                self.word = ""
            }
            self.note = "账号屏蔽规则已更新"
        }
    }
}

struct LiveTools: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @StateObject private var model = LivePanelModel()
    var room: String { player.video.live ? String(player.video.id.dropFirst(5)) : "" }
    var user: Int { library.account?.mid ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            Picker("直播互动", selection: $model.page) {
                ForEach(LivePage.allCases, id: \.rawValue) { page in Text(page.rawValue).tag(page) }
            }.pointerHighlight().pickerStyle(.segmented).labelsHidden().disabled(model.busy)
            if model.busy && model.page != .medals { ProgressView().controlSize(.small) }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if let text = model.note { Text(text).foregroundStyle(.secondary) }
            switch model.page {
            case .chat, .highlights:
                if let error = player.bulletError { Text(error).foregroundStyle(.secondary) }
                TextField("搜索昵称或消息", text: $model.search).localSearchTarget().pointerHighlight()
                LiveChatList(player: player, keyword: model.search, onlyHighlights: model.page == .highlights)
                if model.page == .chat { composer }
            case .emotes: emotes
            case .medals: medals
            case .blocks: rules
            }
        }.padding().onChange(of: model.page) { _, page in
            model.error = nil
            model.note = nil
            if page == .emotes && model.emotes.isEmpty { model.run { try await model.loadEmotes(room) } }
            if page == .medals && user > 0 { model.run { try await model.loadMedals(room, page: 1) } }
        }.alert(
            "删除粉丝勋章？", isPresented: Binding(get: { model.deleting != nil }, set: { if !$0 { model.deleting = nil } }),
            presenting: model.deleting
        ) { item in
            Button("删除勋章", role: .destructive) { model.medal(item, room: room, user: user, remove: true) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将删除 \(item.streamer) 的「\(item.title)」勋章。")
        }
    }
    @ViewBuilder var composer: some View {
        if user == 0 {
            Button("登录后发送") {
                library.showLogin = true
            }
        } else {
            HStack {
                if let chosen = model.customEmote {
                    Cover(url: chosen.icon, width: 96).frame(width: 36, height: 36)
                    Text(chosen.name)
                    Button("取消选择") { model.customEmote = nil }
                    Spacer()
                } else {
                    TextField("向直播间公开发送", text: $model.text).pointerHighlight()
                }
                Button("表情") { model.page = .emotes }
                Button("发送弹幕") { model.send(room: room, user: user) }.hoverButtons(.borderedProminent)
                    .disabled(
                        model.customEmote == nil && model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
            }.disabled(model.busy)
        }
    }
    var emotes: some View {
        VStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74))]) {
                    ForEach(model.emotes) { emote in
                        Button {
                            if emote.inline {
                                model.customEmote = nil
                                model.text += emote.name
                            } else {
                                model.customEmote = emote
                            }
                            model.page = .chat
                        } label: {
                            VStack {
                                Cover(url: emote.icon, width: 128).frame(width: 49, height: 49).clipShape(
                                    .rect(cornerRadius: 8))
                                Text(emote.name).font(.caption).lineLimit(1)
                            }
                        }.hoverButtons(.plain).disabled(!emote.available || model.busy)
                    }
                }
            }
            .pullToRefresh(id: room, enabled: !model.busy) {
                model.run { try await model.loadEmotes(room) }
            }
            if !model.busy && model.emotes.isEmpty { Text("暂无可用表情").foregroundStyle(.secondary) }
            Text("选择后返回弹幕输入区，点击发送才会公开发布。").font(.caption)
        }
    }
    @ViewBuilder var medals: some View {
        if user == 0 {
            ContentUnavailableView("登录后查看粉丝勋章", systemImage: "medal")
        } else {
            List {
                ForEach(model.medals) { medal in
                    HStack {
                        Text("Lv.\(medal.level)  " + medal.title).font(.headline)
                        Text(medal.streamer)
                        Spacer()
                        Text("\(medal.progress) / \(medal.next)").foregroundStyle(.secondary)
                        Button(medal.wearing ? "摘下" : "佩戴") { model.medal(medal, room: room, user: user) }
                        Button("删除", role: .destructive) { model.deleting = medal }
                    }.padding(.vertical, 5).disabled(model.busy)
                }
                if model.error != nil, let page = model.requestedMedalPage {
                    Button("重试") { model.run { try await model.loadMedals(room, page: page) } }
                } else if model.medals.isEmpty && !model.busy {
                    Text("暂无粉丝勋章")
                }
            }.automaticPaging(
                id: "\(user)-\(room)", more: model.more, busy: model.busy || model.deleting != nil,
                error: model.requestedMedalPage == nil ? nil : model.error
            ) {
                model.run { try await model.loadMedals(room, page: model.medalPage + 1) }
            }
            .pullToRefresh(id: "\(user)-\(room)", enabled: !model.busy && model.deleting == nil) {
                model.run { try await model.loadMedals(room, page: 1) }
            }
            .overlay(alignment: .bottom) {
                if model.busy { ProgressView().controlSize(.small).allowsHitTesting(false) }
            }
        }
    }
    var rules: some View {
        Form {
            LiveFilterSettings()
            if user > 0 {
                Section("哔哩哔哩账号屏蔽") {
                    Button("同步账号规则") {
                        model.run {
                            let id = room
                            let shield = try await BiliService.shared.liveShield(id)
                            if room == id { player.liveShield = shield }
                        }
                    }
                    HStack {
                        TextField("关键词", text: $model.word).pointerHighlight()
                        Button("添加关键词") { change(model.word, person: false, add: true) }
                            .disabled(model.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    ForEach(player.liveShield.words, id: \.self) { token in
                        HStack {
                            Text(token)
                            Spacer()
                            Button("移除") { change(token, person: false, add: false) }
                        }
                    }
                    HStack {
                        TextField("UID", text: $model.uid).pointerHighlight()
                        Button("屏蔽用户") { change(model.uid, person: true, add: true) }.disabled(
                            (Int(model.uid) ?? 0) < 1)
                    }
                    ForEach(player.liveShield.users.keys.sorted(), id: \.self) { uid in
                        HStack {
                            Text((player.liveShield.users[uid] ?? "") + " · " + uid)
                            Spacer()
                            Button("解除屏蔽") { change(uid, person: true, add: false) }
                        }
                    }
                }.disabled(model.busy)
            }
        }.formStyle(.grouped)
    }

    func change(_ value: String, person: Bool, add: Bool) {
        model.changeShield(
            value.trimmingCharacters(in: .whitespacesAndNewlines), person: person, add: add, room: room, user: user,
            player: player)
    }
}

struct LiveFilterSettings: View {
    @AppStorage("liveBlockWords") var blocked = ""
    @AppStorage("liveBlockUsers") var owners = ""
    @AppStorage("hideSuperChat") var hideSuperChat = false
    @AppStorage("liveHideColor") var hideColor = false
    @AppStorage("liveHideEmoji") var hideEmoji = false
    @AppStorage("liveHideMedal") var hideMedal = false
    var body: some View {
        Section("播放显示") {
            Toggle("隐藏画面上的醒目留言", isOn: $hideSuperChat)
            Toggle("彩色弹幕统一为白色", isOn: $hideColor)
            Toggle("隐藏直播大表情弹幕", isOn: $hideEmoji)
            Toggle("隐藏聊天勋章", isOn: $hideMedal)
        }
        Section("本机直播屏蔽，每行一个") {
            HStack {
                VStack(alignment: .leading) {
                    Text("关键词")
                    TextEditor(text: $blocked).pointerHighlight().frame(height: 66).id("chatBlock")
                }
                VStack(alignment: .leading) {
                    Text("用户 UID")
                    TextEditor(text: $owners).pointerHighlight().frame(height: 66)
                }
            }
        }
    }
}
