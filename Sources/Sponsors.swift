import SwiftUI

struct SponsorMark: Identifiable {
    static let kinds = [
        ("sponsor", "赞助"), ("selfpromo", "自我推广"), ("interaction", "互动提醒"), ("intro", "开场动画"), ("outro", "片尾"),
        ("preview", "预览"), ("padding", "填充内容"), ("filler", "离题内容"), ("music_offtopic", "非音乐片段"), ("jumpscare", "惊吓"),
        ("exclusive_access", "品牌合作"), ("poi_highlight", "精彩时刻"),
    ]
    let id: String
    let kind: String
    let mode: String
    let from: Double
    let to: Double
    var title: String { Self.kinds.first { $0.0 == kind }?.1 ?? kind }
    static func parse(_ row: Object) -> Self? {
        guard let segment = row["segment"] as? [Double], segment.count == 2, segment[0] >= 0,
            segment[1] >= segment[0], !row.text("UUID").isEmpty
        else { return nil }
        return Self(
            id: row.text("UUID"), kind: row.text("category"), mode: row.text("actionType"), from: segment[0],
            to: segment[1])
    }
    static func selected(_ rows: [Self], categories: String) -> [Cue] {
        let allowed = Set(categories.split(separator: ",").map(String.init))
        return rows.filter { allowed.contains($0.kind) && $0.mode == "skip" && $0.to > $0.from }.map {
            Cue(start: $0.from, end: $0.to, text: $0.title)
        }
    }
}

enum SponsorAPI {
    static func request(_ method: String, params: [String: String], payload: Object? = nil) async throws
        -> [SponsorMark]
    {
        guard !UserDefaults.standard.bool(forKey: "incognito") else { throw ClientError("无痕播放时不使用 SponsorBlock") }
        var url = URLComponents(string: "https://www.bsbsb.top/api/" + method)!
        if !params.isEmpty { url.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var req = URLRequest(url: url.url!, timeoutInterval: 14)
        req.setValue("PiliPlus", forHTTPHeaderField: "Origin")
        req.setValue("0.3.0", forHTTPHeaderField: "x-ext-version")
        if let payload {
            req.httpMethod = "POST"
            if !payload.isEmpty {
                req.httpBody = try JSONSerialization.data(withJSONObject: payload)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }
        let session = URLSession(configuration: .ephemeral, delegate: BackupTransport(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (raw, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 && payload == nil { return [] }
        guard status == 200 else { throw ClientError("SponsorBlock 请求失败（HTTP \(status)）") }
        if payload != nil { return [] }
        guard let array = try JSONSerialization.jsonObject(with: raw) as? [Object] else {
            throw ClientError("无效的片段记录")
        }
        return array.compactMap(SponsorMark.parse)
    }
    static func load(_ id: String, cid: Int) async throws -> [SponsorMark] {
        try await request("skipSegments", params: ["videoID": id, "cid": String(cid)])
    }
    static func identity() -> String {
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: "sponsorIdentity") { return value }
        let value = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
        defaults.set(value, forKey: "sponsorIdentity")
        return value
    }
}

@MainActor final class SponsorDraft: ObservableObject {
    @Published var from = 0.0
    @Published var to = 0.0
    @Published var category = "sponsor"
    @Published var action = "skip"
    @Published var confirmation: String?
    var vote: (String, String, String)?
}
struct SponsorEditor: View {
    @ObservedObject var player: Playback
    @AppStorage("sponsorCategories") var enabled = "sponsor"
    @AppStorage("skipSponsors") var auto = false
    @AppStorage("incognito") var hidden = false
    @StateObject var model = SheetState()
    @StateObject var draft = SponsorDraft()
    func refresh(_ bv: String, _ part: Part) async throws {
        let result = try await SponsorAPI.load(bv, cid: part.id)
        if player.part?.id == part.id {
            player.marks = result
            player.skipError = nil
        }
    }
    func confirm(_ mark: SponsorMark, _ key: String, _ value: String, _ title: String) {
        draft.vote = (mark.id, key, value)
        draft.confirmation = "\(title) · \(clockText(mark.from)) 至 \(clockText(mark.to))"
    }
    @ViewBuilder func options() -> some View {
        ForEach(SponsorMark.kinds.indices, id: \.self) { index in
            let entry = SponsorMark.kinds[index]
            Text(entry.1).tag(entry.0)
        }
    }
    var body: some View {
        let bv = player.video.id
        VStack(alignment: .leading, spacing: 12) {
            Text("查询会向 www.bsbsb.top 发送视频与分集编号，投票和提交还会发送本机生成的匿名标识。").foregroundStyle(.secondary)
            if hidden {
                Text("无痕播放期间已停用此功能。")
            } else if let part = player.part, bv.hasPrefix("BV") {
                HStack {
                    Toggle("自动跳过", isOn: $auto)
                    Menu("自动跳过的类别") {
                        ForEach(SponsorMark.kinds.indices, id: \.self) { i in
                            let key = SponsorMark.kinds[i].0
                            if !["poi_highlight", "exclusive_access"].contains(key) {
                                Toggle(
                                    SponsorMark.kinds[i].1,
                                    isOn: Binding(
                                        get: { enabled.components(separatedBy: ",").contains(key) },
                                        set: { on in
                                            var set = Set(enabled.split(separator: ",").map(String.init))
                                            if on { set.insert(key) } else { set.remove(key) }
                                            enabled = set.sorted().joined(separator: ",")
                                        }))
                            }
                        }
                    }.fixedSize()
                    Spacer()
                    Button("读取片段") { model.run { try await refresh(bv, part) } }
                }
                if let issue = model.error ?? player.skipError { Text(issue).foregroundStyle(.red) }
                if let info = model.feedback { Text(info).foregroundStyle(.secondary) }
                List(player.marks) { mark in
                    HStack {
                        Button(clockText(mark.from) + " – " + clockText(mark.to)) { player.seek(mark.from) }
                        Text(mark.title)
                        Text(mark.mode).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("赞成") { confirm(mark, "type", "1", "赞成片段") }
                        Button("反对") { confirm(mark, "type", "0", "反对片段") }
                        Menu("建议改类") {
                            ForEach(SponsorMark.kinds.indices, id: \.self) { i in
                                let item = SponsorMark.kinds[i]
                                Button(item.1) { confirm(mark, "category", item.0, "改为" + item.1) }
                            }
                        }.fixedSize()
                    }
                }
                HStack {
                    Picker("类别", selection: $draft.category) { options() }.pointerHighlight().frame(width: 190).onChange(
                        of: draft.category
                    ) { _, v in
                        draft.action = v == "exclusive_access" ? "full" : v == "poi_highlight" ? "poi" : "skip"
                    }
                    if ["sponsor", "selfpromo", "interaction", "jumpscare"].contains(draft.category) {
                        Picker("操作", selection: $draft.action) {
                            Text("跳过").tag("skip")
                            Text("静音").tag("mute")
                        }.pointerHighlight().frame(width: 135)
                    }
                }
                HStack {
                    Button("起点") { draft.from = player.clock.time }
                    TextField("秒", value: $draft.from, format: .number.precision(.fractionLength(2))).pointerHighlight().frame(width: 80)
                    if !["poi", "full"].contains(draft.action) {
                        Button("终点") { draft.to = player.clock.time }
                        TextField("秒", value: $draft.to, format: .number.precision(.fractionLength(2))).pointerHighlight().frame(
                            width: 80)
                    }
                    Spacer()
                    Button("提交片段") {
                        let end = draft.action == "poi" ? draft.from : draft.action == "full" ? 0 : draft.to
                        let start = draft.action == "full" ? 0 : draft.from
                        guard start >= 0, end <= player.clock.duration,
                            end > start || (end == start && ["poi", "full"].contains(draft.action))
                        else {
                            model.error = "请选择有效片段"
                            return
                        }
                        draft.vote = nil
                        draft.from = start
                        draft.to = end
                        draft.confirmation = "公开提交 \(draft.category) · \(clockText(start)) 至 \(clockText(end))"
                    }.hoverButtons(.borderedProminent)
                }
                .confirmationDialog(
                    "确认发送到 SponsorBlock？",
                    isPresented: Binding(
                        get: { draft.confirmation != nil }, set: { if !$0 { draft.confirmation = nil } })
                ) {
                    Button("确认发送") {
                        let vote = draft.vote
                        let duration = player.clock.duration
                        model.run {
                            let uid = SponsorAPI.identity()
                            if let vote {
                                _ = try await SponsorAPI.request(
                                    "voteOnSponsorTime", params: ["UUID": vote.0, vote.1: vote.2, "userID": uid],
                                    payload: [:])
                            } else {
                                let segment: Object = [
                                    "segment": [draft.from, draft.to], "category": draft.category,
                                    "actionType": draft.action,
                                ]
                                _ = try await SponsorAPI.request(
                                    "skipSegments", params: [:],
                                    payload: [
                                        "videoID": bv, "cid": String(part.id), "userID": uid,
                                        "userAgent": "PiliPlus/0.3.0", "videoDuration": duration,
                                        "segments": [segment],
                                    ])
                            }
                            model.feedback = "已提交"
                            try await refresh(bv, part)
                        }
                    }
                } message: {
                    Text(draft.confirmation ?? "")
                }
            }
            if model.busy { ProgressView().controlSize(.small) }
        }.padding().disabled(model.busy).onAppear { draft.from = player.clock.time }
    }
}
