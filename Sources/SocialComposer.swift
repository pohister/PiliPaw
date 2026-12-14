import SwiftUI

struct DraftVoteOption: Identifiable {
    let id = UUID()
    var title = ""
    var image: URL?
}
struct SocialDraft {
    static let imageLimit = 18
    var text = ""
    var title = ""
    var topic: SocialTarget?
    var files: [URL] = []
    var publishedImages: [Object] = []
    var fragments = [SocialFragment]()
    var originalCard: Object?
    var recoveryWarning: String?
    var sourceID: String?
    var scheduled = false
    var date = Date().addingTimeInterval(7200)
    var isPrivate = false
    var replyMode = 0
    var attach = 0
    var cardTitle = ""
    var closeTime = Date().addingTimeInterval(86400)
    var voteOptions = [DraftVoteOption(), DraftVoteOption()]
    var voteImages = false
    var maxChoices = 1
    var desc = ""
    var livestream = 0

    func verifyMentions() throws {
        if fragments.contains(where: { $0.kind == 2 && (Int($0.target) ?? 0) <= 0 }) {
            throw ClientError("请逐个确认标记的提及对象或手动移除")
        }
    }
    func validate() throws {
        try verifyMentions()
        guard files.count + publishedImages.count <= Self.imageLimit else { throw ClientError("最多可选 18 张图片") }
        guard
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty
                || !publishedImages.isEmpty || attach != 0 || sourceID != nil || originalCard != nil
                || fragments.contains(where: { !$0.text.isEmpty })
        else {
            throw ClientError("请输入内容或选择图片")
        }
        if scheduled && isPrivate { throw ClientError("仅自己可见的动态不能定时发布") }
        if scheduled && date <= Date() { throw ClientError("请选择未来的发布时间") }
        if attach != 0 {
            guard !cardTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ClientError("请填写投票或预约标题")
            }
            guard closeTime > (scheduled ? date : Date()) else { throw ClientError("投票截止或开播时间必须晚于发布时间") }
        }
        if attach == 1
            && (!voteOptions.allSatisfy({
                !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!voteImages || $0.image != nil)
            }) || !(1...voteOptions.count).contains(maxChoices))
        {
            throw ClientError("请补全投票选项，并检查可选数量")
        }
    }
    mutating func mention(_ person: SocialTarget, at insertion: MentionInsertion? = nil) throws {
        let (before, after) = try (insertion ?? MentionInsertion(text)).split(text)
        let token = try SocialFragment(node: [
            "type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@" + person.name, "rid": person.id,
        ])
        if !before.isEmpty {
            fragments.append(try SocialFragment(node: ["type": "RICH_TEXT_NODE_TYPE_TEXT", "orig_text": before]))
        }
        fragments.append(token)
        text = after
    }
    func segments(card: Int?) -> [Object] {
        var segments = fragments.filter { !$0.text.isEmpty }.map(\.value)
        func insert(_ value: String, _ kind: Int = 1, _ id: String = "") {
            if !value.isEmpty { segments.append(["raw_text": value, "type": kind, "biz_id": id]) }
        }
        insert(text)
        if let card, attach == 1 {
            insert(text.isEmpty ? "我发起了一个投票 " : " ")
            insert(cardTitle, 4, "\(card)")
            insert(" ")
        }
        if segments.isEmpty { insert(attach == 2 ? cardTitle : " ") }
        return segments
    }
    func payload(user: Int, original: String?, pictures: [Object], card: Int?) throws -> Data {
        try verifyMentions()
        let original = sourceID ?? original
        var body: Object = ["contents": segments(card: card)]
        if !title.isEmpty { body["title"] = title }
        var dyn: Object = [
            "content": body, "scene": original != nil ? 4 : pictures.isEmpty ? 1 : 2,
            "upload_id": "\(user)_\(Int(Date().timeIntervalSince1970))_\(Int.random(in:1000...9999))",
            "meta": ["app_meta": ["from": "create.dynamic.web", "mobi_app": "web"]],
        ]
        if !pictures.isEmpty { dyn["pics"] = pictures }
        var option: [String: Int] = [:]
        if isPrivate { option["private_pub"] = 1 }
        if scheduled { option["timer_pub_time"] = Int(date.timeIntervalSince1970) }
        if replyMode == 1 { option["close_comment"] = 1 }
        if replyMode == 2 { option["up_choose_comment"] = 1 }
        if !option.isEmpty { dyn["option"] = option }
        if let topic, let tid = Int(topic.id) {
            let tag: Object = ["id": tid, "name": topic.name, "from_source": "dyn.web.list", "from_topic_id": 0]
            dyn["topic"] = tag
        }
        if let originalCard { dyn["attach_card"] = originalCard }
        if let card, attach == 2 {
            dyn["attach_card"] = [
                "common_card": ["type": 14, "biz_id": card, "reserve_source": 0, "reserve_lottery": 0]
            ]
        }
        var root: Object = ["dyn_req": dyn]
        if let original { root["web_repost_src"] = ["dyn_id_str": original] }
        return try JSONSerialization.data(withJSONObject: root)
    }
}

@MainActor final class ComposerStore: ObservableObject {
    @Published var draft = SocialDraft()
    @Published var mentionPicker = false
    var replacingMention: UUID?
    var insertion: MentionInsertion?
    @Published var topicPicker = false
    @Published var error: String?
    @Published var busy = false
    @Published var confirm = false
    @Published var attachedID: Int?
    var revision: Post?
    var initialized = false
    private let api = BiliService.shared
    var accountID: Int?

    func prepareAttachment(user: Int) async throws -> Int? {
        if draft.attach == 0 { return nil }
        if let attachedID { return attachedID }
        let id: Int
        if draft.attach == 1 {
            var options = [Object]()
            for choice in draft.voteOptions {
                var item: Object = ["opt_desc": choice.title]
                if draft.voteImages, let file = choice.image {
                    item["img_url"] = try await api.uploadSocialPhoto(file, business: "vote", user: user).url
                }
                options.append(item)
            }
            let vote: Object = [
                "title": draft.cardTitle, "desc": draft.desc, "type": draft.voteImages ? 1 : 0,
                "choice_cnt": draft.maxChoices, "duration": Int(draft.closeTime.timeIntervalSinceNow),
                "options": options, "only_fans_level": 0, "vote_publisher": user,
            ]
            id = try await api.request(
                "/x/vote/create", referer: "https://t.bilibili.com/", user: user,
                json: JSONSerialization.data(withJSONObject: ["vote_info": vote])
            ).object("data").int("vote_id")
        } else {
            id = try await api.request(
                "/x/new-reserve/up/reserve/create", referer: "https://t.bilibili.com/",
                form: [
                    "type": "2", "sub_type": "\(draft.livestream)", "from": "1", "title": draft.cardTitle,
                    "live_plan_start_time": String(Int(draft.closeTime.timeIntervalSince1970)),
                ], user: user
            ).object("data").int("sid")
        }
        guard id > 0 else { throw ClientError("服务端未返回投票或预约编号") }
        attachedID = id
        return id
    }
    func publish(user: Int, original: String?, success: @escaping () -> Void) {
        guard !busy else { return }
        guard accountID == user else {
            error = "发布账号发生变化，请重新打开编辑器"
            return
        }
        busy = true
        error = nil
        // A separate mention or topic picker can stay open during uploads.
        Task { [draft] in
            defer { busy = false }
            do {
                try draft.validate()
                var pictures = draft.publishedImages
                for file in draft.files {
                    pictures.append(try await api.uploadSocialPhoto(file, business: "new_dyn", user: user).picture)
                }
                let card = try await prepareAttachment(user: user)
                let payload = try draft.payload(user: user, original: original, pictures: pictures, card: card)
                if let revision {
                    guard user == revision.mid, let base = revision.revision else { throw ClientError("登录账号已切换") }
                    let now = try await api.editablePost(revision.id, owner: user)
                    guard let current = now.revision, try current.revisionSnapshot() == base.revisionSnapshot() else {
                        throw ClientError("原动态已在其他位置更改，请重新打开后再编辑")
                    }
                    try await api.editPost(revision.id, body: payload, user: user)
                } else {
                    _ = try await api.request(
                        "/x/dynamic/feed/create/dyn",
                        ["platform": "web", "x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\"}"],
                        referer: "https://t.bilibili.com/", user: user, json: payload)
                }
                success()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct RichPostEditor: View {
    @ObservedObject var library: Library
    let original: Post?
    let topic: SocialTarget?
    var editing: Post? = nil
    var startingDraft: SocialDraft? = nil
    let success: () -> Void
    @StateObject private var model = ComposerStore()
    @FocusState private var writing: Bool
    private var selection = State<TextSelection?>(initialValue: nil)
    @Environment(\.closePanel) private var closePanel

    @ViewBuilder var attachment: some View {
        Picker("附加内容", selection: $model.draft.attach) {
            Text("无").tag(0)
            Text("投票").tag(1)
            Text("直播预约").tag(2)
        }.pointerHighlight().pickerStyle(.segmented).disabled(model.attachedID != nil)
        if model.draft.attach != 0 {
            Group {
                TextField(model.draft.attach == 1 ? "投票标题" : "预约标题", text: $model.draft.cardTitle).pointerHighlight()
                DatePicker(model.draft.attach == 1 ? "截止时间" : "开播时间", selection: $model.draft.closeTime).pointerHighlight()
                if model.draft.attach == 2 {
                    Picker("直播类型", selection: $model.draft.livestream) {
                        Text("公开直播").tag(0)
                        Text("大航海直播").tag(1)
                    }.pointerHighlight()
                }
                if model.draft.attach == 1 {
                    TextField("投票说明", text: $model.draft.desc).pointerHighlight()
                    Toggle("图片投票", isOn: $model.draft.voteImages)
                    ForEach($model.draft.voteOptions) { $choice in
                        HStack {
                            TextField("选项内容", text: $choice.title).pointerHighlight()
                            if model.draft.voteImages {
                                Button(choice.image?.lastPathComponent ?? "选择图片") {
                                    if let file = pickSocialPhoto().first { choice.image = file }
                                }.lineLimit(1)
                            }
                            Button("移除", systemImage: "minus.circle") {
                                model.draft.voteOptions.removeAll { $0.id == choice.id }
                                model.draft.maxChoices = min(model.draft.maxChoices, model.draft.voteOptions.count)
                            }.labelStyle(.iconOnly).disabled(model.draft.voteOptions.count <= 2)
                        }
                    }
                    HStack {
                        Button("添加选项") { model.draft.voteOptions.append(DraftVoteOption()) }.disabled(
                            model.draft.voteOptions.count >= 10)
                        Spacer()
                        Stepper(
                            "最多选 \(model.draft.maxChoices) 项", value: $model.draft.maxChoices,
                            in: 1...model.draft.voteOptions.count).pointerHighlight()
                    }
                }
            }.disabled(model.attachedID != nil)
            if let id = model.attachedID { Text("卡片 \(id) 已创建，重新发布时会复用这张卡片。").foregroundStyle(.secondary) }
        }
    }
    var body: some View {
        VStack {
            HStack {
                Text(editing != nil ? "编辑动态" : original == nil ? "新动态" : "转发 · " + (original?.name ?? "")).font(
                    .headline)
                Spacer()
                Button("取消") { closePanel() }.keyboardShortcut(.cancelAction)
                Button(editing != nil ? "保存修改" : model.draft.scheduled ? "定时发布" : "发布") {
                    do {
                        try model.draft.validate()
                        model.confirm = true
                    } catch { model.error = error.localizedDescription }
                }.hoverButtons(.borderedProminent)
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if model.busy { ProgressView("正在提交…").controlSize(.small) }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if let original {
                        Text(original.text).foregroundStyle(.secondary).lineLimit(2)
                    } else {
                        TextField("标题（可选）", text: $model.draft.title).pointerHighlight()
                    }
                    if editing != nil || !model.draft.fragments.isEmpty { RevisionNodes(model: model) }
                    TextEditor(text: $model.draft.text, selection: selection.projectedValue)
                        .focused($writing).pointerHighlight().font(.body).frame(minHeight: 126).padding(6)
                        .background(.background, in: .rect(cornerRadius: 10))
                        .onChange(of: model.draft.text) { old, text in
                            guard writing, !model.mentionPicker,
                                  let location = MentionInsertion.typed(from: old, to: text) else { return }
                            model.insertion = location
                            model.replacingMention = nil
                            model.mentionPicker = true
                        }
                    HStack {
                        SocialEmojiButton(text: $model.draft.text, business: "reply")
                        Button("提及", systemImage: "at") {
                            model.insertion = MentionInsertion(model.draft.text, selection: selection.wrappedValue)
                            model.replacingMention = nil
                            model.mentionPicker = true
                        }
                        Button("话题", systemImage: "number") { model.topicPicker = true }
                        if original == nil && model.draft.sourceID == nil {
                            Button("图片", systemImage: "photo") {
                                let urls = pickSocialPhoto(multiple: true)
                                if (model.draft.publishedImages.count + model.draft.files.count + urls.count)
                                    > SocialDraft.imageLimit
                                {
                                    model.error = "最多可选 18 张图片"
                                    return
                                }
                                for file in urls where !model.draft.files.contains(file) {
                                    model.draft.files.append(file)
                                }
                            }
                        }
                        Spacer()
                        Text("\(model.draft.text.count+model.draft.fragments.reduce(0){$0+$1.text.count}) 字")
                            .foregroundStyle(.secondary)
                    }
                    if let tag = model.draft.topic {
                        Button("#\(tag.name)   ×") { model.draft.topic = nil }.hoverButtons(.borderless)
                    }
                    if !model.draft.publishedImages.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                let photos = model.draft.publishedImages
                                ForEach(photos.indices, id: \.self) { index in
                                    VStack {
                                        Cover(url: photos[index].text("img_src"), width: 188).frame(
                                            width: 90, height: 76)
                                        Button("移除") { model.draft.publishedImages.remove(at: index) }
                                    }
                                }
                            }
                        }.background { VerticalScrollRelay() }
                    }
                    ForEach(model.draft.files, id: \.self) { file in
                        HStack {
                            Text(file.lastPathComponent).lineLimit(1)
                            Spacer()
                            Button("移除") { model.draft.files.removeAll { $0 == file } }
                        }
                    }
                    Divider()
                    Toggle("仅自己可见", isOn: $model.draft.isPrivate).disabled(model.draft.scheduled)
                    Picker("评论", selection: $model.draft.replyMode) {
                        Text(editing == nil ? "开放" : "保留原设置").tag(0)
                        Text("关闭").tag(1)
                        Text("精选").tag(2)
                    }.pointerHighlight()
                    if editing != nil {
                        Text("如需重新开放评论或取消精选，请使用动态管理中的评论设置。").font(.caption).foregroundStyle(.secondary)
                    }
                    if original == nil && editing == nil {
                        Toggle("定时发布", isOn: $model.draft.scheduled).disabled(model.draft.isPrivate)
                        if model.draft.scheduled { DatePicker("发布时间", selection: $model.draft.date).pointerHighlight() }
                        attachment
                    }
                }.padding(4)
            }
        }.padding(18).frame(idealWidth: 555, idealHeight: 610)
            .panelCloseDisabled(model.busy).disabled(model.busy)
            .onAppear {
                guard !model.initialized else { return }
                model.initialized = true
                model.accountID = library.account?.mid
                if let editing, let revision = editing.revision {
                    model.revision = editing
                    model.draft = revision
                } else if let startingDraft {
                    model.draft = startingDraft
                } else {
                    model.draft.topic = topic
                }
            }
            .onChange(of: library.account?.mid) { _, _ in closePanel() }
            .childWindow("提及用户", isPresented: $model.mentionPicker) {
                SocialChild(title: "提及用户") {
                    SocialLookup(mentions: true, api: library.api) { person in
                        do {
                            if let id = model.replacingMention,
                                let i = model.draft.fragments.firstIndex(where: { $0.id == id })
                            {
                                model.draft.fragments[i] = try SocialFragment(node: [
                                    "type": "RICH_TEXT_NODE_TYPE_AT", "orig_text": "@" + person.name,
                                    "rid": person.id,
                                ])
                            } else {
                                try model.draft.mention(person, at: model.insertion)
                                selection.wrappedValue = TextSelection(insertionPoint: model.draft.text.index(after: model.draft.text.startIndex))
                                writing = true
                            }
                            model.error = nil
                        } catch { model.error = error.localizedDescription }
                        model.mentionPicker = false
                    }.disabled(model.confirm || model.busy)
                }
            }
            .childWindow("选择话题", isPresented: $model.topicPicker) {
                SocialChild(title: "选择话题") {
                    SocialLookup(mentions: false) { tag in
                        model.draft.topic = tag
                        model.topicPicker = false
                    }.disabled(model.confirm || model.busy)
                }
            }
            .confirmationDialog(editing != nil ? "确认修改这条动态？" : "确认发布此动态？", isPresented: $model.confirm) {
                Button(editing != nil ? "确认修改" : "确认发布") {
                    guard let user = library.account?.mid else {
                        model.error = "请先登录"
                        return
                    }
                    model.publish(user: user, original: original?.id) {
                        closePanel()
                        success()
                    }
                }
            } message: {
                Text(
                    (model.draft.isPrivate ? "仅自己可见" : "公开可见") + " · " + (library.account?.name ?? "未登录")
                        + " · \(model.draft.files.count+model.draft.publishedImages.count) 张图片"
                        + (model.draft.replyMode == 1 ? " · 关闭评论" : model.draft.replyMode == 2 ? " · 评论精选" : "")
                        + (editing?.isPrivate == true && !model.draft.isPrivate ? "\n这条原本私密的动态将改为公开。" : "")
                        + (model.draft.attach == 0 ? "" : "\n投票或预约会在动态提交之前单独创建。"))
            }
    }
}
