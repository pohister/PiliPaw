import SwiftUI

extension BiliService {
    // Build the card once before asking for confirmation. A pending playback's
    // title may still be provisional, e.g. when opened from a direct message.
    func publicShareVideo(_ requested: Video) async throws -> Video {
        let id = requested.id
        if requested.live {
            guard let room = Int(id.dropFirst(5)), room > 0 else { throw ClientError("直播间编号无效") }
            return Video(id: "live:" + String(room), title: "直播间 " + String(room))
        }
        if requested.season {
            guard let number = Int(id.dropFirst(2)), number > 0 else { throw ClientError("番剧编号无效") }
            var reference = Video(id: id, title: "番剧 " + String(number))
            reference.requestedEpisode = requested.requestedEpisode ?? (id.hasPrefix("ep") ? number : nil)
            var result = try await seriesDetail(reference).video
            result.requestedEpisode = reference.requestedEpisode
            return result
        }
        guard Video.identifier(in: id) == id else { throw ClientError("无效的视频编号") }
        let result = try await detail(id)
        guard result.video.id == id, result.aid > 0 else { throw ClientError("分享的视频信息不一致") }
        var video = result.video
        video.aid = result.aid
        return video
    }
    func contactsPage(_ kind: Community, owner: Int, page: Int) async throws -> ([CommunityRow], String) {
        if kind == .following {
            return try await followingList(user: owner, group: nil, term: "", frequent: false, page: page)
        }
        guard kind == .fans || kind == .blocked else { throw ClientError("联系人类别无效") }
        var params = ["pn": String(page), "ps": "50"]
        let path: String
        if kind == .fans {
            path = "/x/relation/fans"
            params["vmid"] = String(owner)
            params["order"] = "desc"
            params["order_type"] = "attention"
        } else {
            path = "/x/relation/blacks"
            params["re_version"] = "0"
            params["jsonp"] = "jsonp"
        }
        let data = try await request(path, params).object("data")
        let pageRows = data.items("list")
        let more = !pageRows.isEmpty && (data["total"] != nil ? page * 50 < data.int("total") : pageRows.count == 50)
        return (pageRows.compactMap(CommunityRow.member), more ? String(page + 1) : "")
    }
}

extension Video {
    func shareCard() throws -> (Int, Object) {
        if live {
            let room = String(id.dropFirst(5))
            guard let number = Int(room), number > 0 else { throw ClientError("直播间编号无效") }
            return (
                14,
                [
                    "source": "直播", "sourceID": room, "authorID": mid.map(String.init) ?? "", "title": title,
                    "desc": title, "cover": cover, "author": author, "url": "https://live.bilibili.com/" + room,
                ]
            )
        }
        if season || id.hasPrefix("ep") {
            guard let number = Int(id.dropFirst(2)), number > 0 else { throw ClientError("番剧编号无效") }
            let ep = requestedEpisode ?? (id.hasPrefix("ep") ? number : nil)
            return (
                7,
                [
                    "source": ep == nil ? 7 : 16, "id": String(ep ?? number), "title": title, "thumb": cover,
                    "source_desc": "番剧",
                ]
            )
        }
        guard let aid, aid > 0 else { throw ClientError("视频缺少稿件编号") }
        return (
            7,
            [
                "id": String(aid), "title": title, "headline": title, "source": 5, "thumb": cover, "author": author,
                "author_id": mid.map(String.init) ?? "", "bvid": id,
            ]
        )
    }
}

extension CommunityRow {
    func matchesContact(_ term: String) -> Bool {
        term.isEmpty || "\(mid)".contains(term) || title.localizedCaseInsensitiveContains(term)
            || detail.localizedCaseInsensitiveContains(term)
    }
}

@MainActor final class SocialContactStore: ObservableObject {
    @Published var results = [CommunityRow]()
    @Published var busy = false
    @Published var error: String?
    @Published var kind: Community = .following
    @Published var text = ""
    @Published var term = ""
    @Published var page = 0
    @Published var more = false
    @Published var requestID = UUID()
    @Published var stopped = false
    var scanning: Bool { !term.isEmpty && (kind != .following || term.allSatisfy(\.isNumber)) }
    func resume() {
        guard !busy else { return }
        busy = true
        requestID = UUID()
    }
    func restart() {
        term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        results = []
        page = 0
        more = false
        stopped = false
        error = nil
        requestID = UUID()
    }
    func find(owner: Int, reset: Bool) async {
        let id = requestID
        let current = kind
        let key = term
        guard owner > 0 else {
            busy = false
            error = "请先登录"
            return
        }
        if reset {
            page = 0
            results = []
        }
        busy = true
        error = nil
        stopped = false
        defer { if id == requestID { busy = false } }
        let api = BiliService.shared
        let scan = scanning
        let remote = !scan && !key.isEmpty
        var seen = Set(results.map(\.mid))
        var last: Set<Int> = []
        do {
            repeat {
                try Task.checkCancellation()
                let rows: [CommunityRow]
                let next: String
                if remote {
                    (rows, next) = try await api.followingList(
                        user: owner, group: nil, term: key, frequent: false, page: page + 1)
                } else {
                    (rows, next) = try await api.contactsPage(current, owner: owner, page: page + 1)
                }
                guard id == requestID else { return }
                try Task.checkCancellation()
                let ids = Set(rows.map(\.mid))
                guard !ids.isEmpty, ids != last else {
                    more = false
                    break
                }
                last = ids
                results += rows.filter { (remote || $0.matchesContact(key)) && seen.insert($0.mid).inserted }
                page += 1
                more = !next.isEmpty
                if scan && more && !stopped { try await Task.sleep(for: .milliseconds(250)) }
            } while scan && more && !stopped
        } catch { if id == requestID && !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct SocialContactPicker: View {
    @ObservedObject var library: Library
    @Binding var selection: [CommunityRow]
    var browseOwner: Int? = nil
    var initial: Community = .following
    var browse = false
    var includeBlocked = false
    var pick: ((CommunityRow) -> Void)? = nil
    @StateObject private var state = SocialContactStore()
    var owner: Int { browseOwner ?? library.account?.mid ?? 0 }
    private func resetSearch() {
        state.text = ""
        if !state.term.isEmpty { state.restart() }
    }
    func choose(_ row: CommunityRow) {
        if let pick {
            pick(row)
        } else if browse {
            library.show(.author(row.mid))
        } else if let index = selection.firstIndex(where: { $0.mid == row.mid }) {
            selection.remove(at: index)
        } else {
            selection.append(row)
        }
    }
    func row(_ entry: CommunityRow) -> some View {
        HStack {
            Button {
                choose(entry)
            } label: {
                HStack {
                    if !browse && pick == nil {
                        Image(
                            systemName: selection.contains(where: { $0.mid == entry.mid })
                                ? "checkmark.circle.fill" : "circle"
                        ).foregroundStyle(Color.bili)
                    }
                    Avatar(url: entry.avatar, diameter: 32)
                    VStack(alignment: .leading) {
                        Text(entry.title).lineLimit(1)
                        Text("UID \(entry.mid)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.hoverButtons(.plain)
            if browse && entry.mid != library.account?.mid {
                Button("私信") { library.show(.chat(entry.mid, entry.title), login: true) }
                if owner == library.account?.mid {
                    let act = state.kind == .blocked ? 6 : state.kind == .following ? 2 : 7
                    let name = act == 6 ? "解除屏蔽" : act == 2 ? "取消关注" : "移除粉丝"
                    Button(name) {
                        library.show(.confirm(name, "确认对「\(entry.title)」执行此操作？", .follow(entry.mid, act)))
                    }
                }
            }
        }
    }
    var body: some View {
        VStack {
            HStack {
                Picker("联系人", selection: $state.kind) {
                    Text("关注").tag(Community.following)
                    Text("粉丝").tag(Community.fans)
                    if includeBlocked { Text("黑名单").tag(Community.blocked) }
                }.pointerHighlight().labelsHidden().pickerStyle(.segmented).fixedSize().onChange(of: state.kind) { _, _ in
                    state.restart()
                }
                LocalSearchField("按昵称或 UID 搜索", text: $state.text, onExit: resetSearch)
                    .pointerHighlight().onSubmit { state.restart() }
                Button("搜索") { state.restart() }
                if !state.term.isEmpty {
                    Button("重置", action: resetSearch)
                }
            }
            if state.busy && (state.results.isEmpty || state.scanning) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在查询第 \(state.page+1) 页").font(.caption)
                    if state.scanning { Button("停止") { state.stopped = true } }
                }
            }
            if let error = state.error { SocialPageFailure(message: error, retry: state.resume) }
            List {
                ForEach(state.results) { entry in row(entry) }
                if !state.busy && state.error == nil && state.results.isEmpty {
                    Text(state.stopped ? "已暂停查询" : "暂无匹配用户")
                }
                if state.more && state.stopped && !state.busy { Button("继续搜索", action: state.resume) }
            }.automaticPaging(
                id: "\(owner)/\(state.kind.rawValue)/\(state.term)", more: state.more && !state.scanning,
                busy: state.busy, error: state.error
            ) { state.resume() }
            .pullToRefresh(id: state.requestID, enabled: browse && owner > 0 && !state.busy) { state.restart() }
            if !state.term.isEmpty {
                Text("已查 \(state.page) 页 · 找到 \(state.results.count) 位用户").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { state.kind = initial }
        .task(id: state.requestID) { await state.find(owner: owner, reset: state.page == 0) }
    }
}
