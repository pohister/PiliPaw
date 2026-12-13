import SwiftUI

struct SharedPlayback {
    let video: Video
    let aid: Int
    let page: Int?
    let time: Int
    @MainActor init(_ player: Playback) {
        var snapshot = player.video
        if let episode = player.part?.episode ?? player.offline?.episode { snapshot.requestedEpisode = episode }
        video = snapshot
        aid = snapshot.live ? 0 : player.aid
        if let part = player.part, let detail = player.detail, detail.parts.count > 1, !snapshot.season,
            let index = detail.parts.firstIndex(where: { $0.id == part.id })
        {
            page = index + 1
        } else {
            page = player.offline?.video.partIndex
        }
        time = max(0, Int(player.clock.time))
    }
    func link(timed: Bool) -> URL? {
        var url = video.link
        if let ep = video.requestedEpisode {
            url = URL(string: "https://www.bilibili.com/bangumi/play/ep\(ep)")
        }
        if let page { url?.append(queryItems: [URLQueryItem(name: "p", value: String(page))]) }
        if timed && !video.live && time > 0 {
            url?.append(queryItems: [URLQueryItem(name: "t", value: String(time))])
        }
        return url
    }
}
struct VideoShare: View {
    @ObservedObject var library: Library
    let target: SharedPlayback
    var body: some View {
        VideoShareContent(library: library, target: target).id(library.account?.mid)
    }
}
private struct VideoShareContent: View {
    @ObservedObject var library: Library
    let target: SharedPlayback
    @StateObject private var model = VideoRecipients()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Cover(url: target.video.cover, width: 240).frame(width: 112, height: 63).clipShape(
                    .rect(cornerRadius: 8))
                VStack(alignment: .leading) {
                    Text(target.video.title).lineLimit(2).font(.headline)
                    if target.time > 0 && !target.video.live {
                        Toggle("附带进度 " + clockText(Double(target.time)), isOn: $model.timed)
                    }
                }
                Spacer()
                if let url = target.link(timed: model.timed) {
                    SystemVideoShare(url: url) { error in
                        if let error {
                            model.error = error.localizedDescription
                        } else {
                            library.completedShare(target.aid)
                        }
                    }.fixedSize()
                    Button("复制链接") {
                        NSPasteboard.general.clearContents()
                        if NSPasteboard.general.setString(url.absoluteString, forType: .string) {
                            model.status = "链接已复制"
                            library.completedShare(target.aid)
                        } else { model.error = "无法写入剪贴板" }
                    }
                }
            }
            if library.account != nil {
                Divider()
                SocialContactPicker(library: library, selection: $model.selected)
                if !model.selected.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(model.selected) { member in
                                Button(member.title, systemImage: "xmark.circle") {
                                    model.selected.removeAll { $0.mid == member.mid }
                                }
                            }
                        }
                    }
                }
                HStack {
                    TextField("附言（可选，最多 200 字）", text: $model.note, axis: .vertical).pointerHighlight().lineLimit(1...3)
                    Button("私信分享给 \(model.selected.count) 人…") { model.prepare(target, library: library) }
                        .disabled(model.selected.isEmpty || model.note.count > 200)
                        .childWindow("确认私信分享", item: $model.review) { plan in
                            VideoShareReview(library: library, model: model, plan: plan)
                        }
                }
            } else {
                Button("登录后通过私信分享") {
                    library.showLogin = true
                }
            }
            if !model.status.isEmpty { Text(model.status).foregroundStyle(.secondary) }
            if let error = model.error { Text(error).foregroundStyle(.red) }
        }.padding().disabled(model.sending || model.review != nil)
            .panelCloseDisabled(model.sending)
            .onDisappear { model.cancel() }
    }
}

// ShareLink doesn't report whether the system picker completed or was cancelled.
private struct SystemVideoShare: NSViewRepresentable {
    let url: URL
    let finish: (Error?) -> Void

    final class ShareButton: NSButton, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
        var item: SystemVideoShare?
        @objc func share() {
            guard let item else { return }
            let picker = NSSharingServicePicker(items: [item.url])
            picker.delegate = self
            picker.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        }
        func sharingServicePicker(_ picker: NSSharingServicePicker,
                                  delegateFor service: NSSharingService) -> NSSharingServiceDelegate? { self }
        func sharingService(_ service: NSSharingService, didShareItems items: [Any]) { item?.finish(nil) }
        func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: Error) {
            if (error as NSError).code != NSUserCancelledError { item?.finish(error) }
        }
    }
    func makeNSView(context: Context) -> ShareButton {
        let button = ShareButton(title: "系统分享", target: nil, action: #selector(ShareButton.share))
        button.target = button
        button.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        return button
    }
    func updateNSView(_ view: ShareButton, context: Context) { view.item = self }
}

extension Library {
    func completedShare(_ aid: Int) {
        guard aid > 0 else { return }
        let user = account?.mid
        Task {
            do {
                var count: Int?
                if let user {
                    let response = try await api.request("/x/web-interface/share/add", form: ["aid": String(aid)], user: user)
                    count = Int(response.text("data"))
                }
                if count == nil { count = try await api.videoCounts(aid).shares }
                guard let count, count >= 0 else { throw ClientError("站点未返回分享数") }
                for player in presentation.players + [idlePlayer] where player.aid == aid {
                    player.detail?.counts.shares = count
                }
            } catch { flash("分享已完成，更新分享数失败 · " + error.localizedDescription) }
        }
    }
}

struct VideoSharePlan: Identifiable {
    let id = UUID()
    let owner: Int
    let recipients: [CommunityRow]
    let card: Video
    let aid: Int
    let message: String

    init(owner: Int, recipients: [CommunityRow], card: Video, note: String, link: URL?, aid: Int? = nil) throws {
        guard owner > 0, !recipients.isEmpty,
            recipients.allSatisfy({ $0.mid > 0 && $0.mid != owner }),
            Set(recipients.map(\.mid)).count == recipients.count
        else {
            throw ClientError("收件人列表无效，请重新选择")
        }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 200 else { throw ClientError("附言不能超过 200 字") }
        self.owner = owner
        self.recipients = recipients
        self.card = card
        self.aid = aid ?? card.aid ?? 0
        self.message = [link?.absoluteString, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    func check(_ user: Int?) throws {
        try Task.checkCancellation()
        guard user == owner else { throw ClientError("登录账号已切换，分享已停止") }
    }
}

@MainActor final class VideoRecipients: ObservableObject {
    @Published var selected = [CommunityRow]()
    @Published var timed = false
    @Published var note = ""
    @Published var review: VideoSharePlan?
    @Published var status = ""
    @Published var error: String?
    @Published var sending = false
    private var task: Task<Void, Never>?
    func cancel() {
        task?.cancel()
        review = nil
    }
    func prepare(_ target: SharedPlayback, library: Library) {
        guard let owner = library.account?.mid, !sending else { return }
        let rows = selected
        let text = note
        let link = timed ? target.link(timed: true) : nil
        status = "正在获取公开卡片信息…"
        error = nil
        sending = true
        task = Task {
            defer {
                sending = false
                status = ""
            }
            do {
                let video = try await library.api.publicShareVideo(target.video)
                let plan = try VideoSharePlan(owner: owner, recipients: rows, card: video, note: text, link: link, aid: target.aid)
                try plan.check(library.account?.mid)
                review = plan
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func share(_ plan: VideoSharePlan, library: Library) {
        guard !sending, review?.id == plan.id else { return }
        review = nil
        guard library.account?.mid == plan.owner else {
            error = "账号已切换，请重新选择联系人"
            return
        }
        error = nil
        sending = true
        task = Task {
            defer { sending = false }
            var done = 0
            for entry in plan.recipients {
                status = "正在分享给 \(entry.title)"
                var sent = false
                do {
                    try plan.check(library.account?.mid)
                    try await library.api.chatSend(.share(plan.card), to: entry.mid, user: plan.owner)
                    sent = true
                    try plan.check(library.account?.mid)
                    if done == 0 { library.completedShare(plan.aid) }
                    selected.removeAll { $0.mid == entry.mid }
                    if !plan.message.isEmpty {
                        try await library.api.chatSend(.text(plan.message), to: entry.mid, user: plan.owner)
                        try plan.check(library.account?.mid)
                    }
                    done += 1
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = entry.title + (sent ? " 的卡片已发出，附言未完成 · " : " · ") + error.localizedDescription
                    break
                }
            }
            if selected.isEmpty {
                note = ""
                timed = false
            }
            status = "已分享给 \(done) 位联系人"
        }
    }
}

private struct VideoShareReview: View {
    @ObservedObject var library: Library
    @ObservedObject var model: VideoRecipients
    @Environment(\.closePanel) private var closePanel
    let plan: VideoSharePlan
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("确认逐一发送给 \(plan.recipients.count) 位联系人？").font(.headline)
            Text("发送账号 · \(library.account?.name ?? "")  UID \(plan.owner)")
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text("视频卡片").font(.headline)
                    HStack {
                        if !plan.card.cover.isEmpty {
                            Cover(url: plan.card.cover, width: 256).frame(width: 128, height: 72).clipShape(
                                .rect(cornerRadius: 8))
                        }
                        VStack(alignment: .leading) {
                            Text(plan.card.title)
                            Text(plan.card.requestedEpisode.map { "ep\($0)" } ?? plan.card.id).foregroundStyle(
                                .secondary)
                            if !plan.card.author.isEmpty { Text(plan.card.author) }
                        }
                    }
                    if !plan.message.isEmpty {
                        Text("随后单独发送的文字").font(.headline)
                        Text(verbatim: plan.message).textSelection(.enabled)
                    }
                    Divider()
                    Text("收件人").font(.headline)
                    ForEach(plan.recipients, id: \.mid) { member in
                        HStack {
                            Text(verbatim: member.title)
                            Spacer()
                            Text("UID \(member.mid)").foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("取消") { closePanel() }.keyboardShortcut(.cancelAction)
                Button("确认发送") { model.share(plan, library: library) }.hoverButtons(.borderedProminent)
                    .disabled(library.account?.mid != plan.owner || model.sending || model.review?.id != plan.id)
            }
        }.padding(20).frame(idealWidth: 490, idealHeight: min(490, (NSScreen.main?.visibleFrame.height ?? 720) - 140))
            .onChange(of: model.review?.id) { _, id in
                if id != plan.id { closePanel() }
            }
    }
}
