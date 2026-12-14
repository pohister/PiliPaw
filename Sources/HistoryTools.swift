import SwiftUI

enum HistoryKind: String, CaseIterable, Identifiable {
    case all, archive, live, pgc, cheese, article
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "全部记录"
        case .archive: "普通视频"
        case .live: "直播"
        case .pgc: "番剧影视"
        case .cheese: "课堂"
        case .article: "专栏"
        }
    }
    var serverType: String {
        switch self {
        case .pgc, .cheese: "archive"
        default: rawValue
        }
    }
    func video(_ row: Object) -> Video? {
        let h = row.object("history")
        let kind = h.text("business").isEmpty ? "archive" : h.text("business")
        guard self == .all || rawValue == kind || (self == .article && kind == "article-list") else { return nil }
        let oid = h.int("oid")
        let kid = row.int("kid") > 0 ? row.int("kid") : oid
        let id: String
        switch kind {
        case "archive":
            var data = row
            if h.text("bvid").isEmpty && row.text("bvid").isEmpty && oid > 0, case .video(let bv) = SocialLink.archive(oid) {
                data["bvid"] = bv
            }
            guard var video = Video(data) else { return nil }
            if kid > 0 { video.historyKey = "archive_" + String(kid) }
            return video
        case "live" where oid > 0: id = "live:" + String(oid)
        case "pgc" where h.int("epid") > 0: id = "ep" + h.text("epid")
        case "article", "article-list":
            let cv = kind == "article-list" ? h.int("cid") : oid
            guard cv > 0 else { return nil }
            id = "cv" + String(cv)
        case "cheese":
            let uri = URL(string: row.text("uri"))?.lastPathComponent ?? ""
            let episode = uri.hasPrefix("ep") ? Int(uri.dropFirst(2)) ?? 0 : h.int("epid")
            guard episode > 0 && h.int("cid") > 0 && oid > 0 else { return nil }
            id = "course:" + String(episode)
        default: return nil
        }
        var video = Video(id: id, title: row.text("title").decodingHTMLEntities(), cover: https(row.text("cover")),
                          author: row.text("author_name"), duration: row.int("duration"))
        if row.int("author_mid") > 0 { video.mid = row.int("author_mid") }
        video.applyRecommendationLabels(row)
        if kid > 0 { video.historyKey = kind + "_" + String(kid) }
        video.resume = Double(max(0, row.int("progress")))
        video.cid = h.int("cid")
        if kind == "pgc" { video.requestedEpisode = h.int("epid") }
        if kind == "cheese" { video.aid = oid }
        return video
    }
}

struct CloudHistoryControl: View {
    @ObservedObject var library: Library
    private var confirming = State(initialValue: false)
    var body: some View {
        Group {
            if let paused = library.historyPaused {
                Button(paused ? "恢复云端历史" : "暂停云端历史", systemImage: paused ? "play.circle" : "pause.circle") {
                    confirming.wrappedValue = true
                }.confirmationDialog(paused ? "恢复账号的云端观看历史？" : "暂停账号的云端观看历史？", isPresented: confirming.projectedValue, titleVisibility: .visible) {
                    Button("确认更改") {
                        library.perform(.pauseHistory(!paused), "已提交，正在核对云端状态") {
                            Task { await library.checkCloudHistory() }
                        }
                    }
                } message: { Text("会影响账号「" + (library.historyProfile?.name ?? "") + "」的其他设备。本机无痕保持不变。") }
            } else {
                Button("检查云端历史状态", systemImage: "arrow.clockwise") { Task { await library.checkCloudHistory() } }
                    .help(library.historyStatusError ?? "读取此账号的云端记录开关")
            }
        }.task(id: library.historyProfile?.mid) { await library.checkCloudHistory() }
    }
}

struct LaterFilters: View {
    @ObservedObject var library: Library
    private var cleanup = State(initialValue: 0)
    var body: some View {
        Menu((library.category == "2" ? "未看完" : "全部") + (library.sort == "asc" ? " · 最早" : " · 最近")) {
            Toggle("只看未看完", isOn: Binding(get: { library.category == "2" }, set: {
                library.category = $0 ? "2" : "0"
                library.reload()
            }))
            Toggle("最早添加优先", isOn: Binding(get: { library.sort == "asc" }, set: {
                library.sort = $0 ? "asc" : "totalrank"
                library.reload()
            }))
            Divider()
            Button("清理失效视频…", role: .destructive) { cleanup.wrappedValue = 1 }
            Button("清理已看完的视频…", role: .destructive) { cleanup.wrappedValue = 2 }
        }.fixedSize().confirmationDialog(
            cleanup.wrappedValue == 1 ? "从稍后再看移除所有失效视频？" : "从稍后再看移除所有已看完的视频？",
            isPresented: Binding(get: { cleanup.wrappedValue > 0 }, set: { if !$0 { cleanup.wrappedValue = 0 } }),
            titleVisibility: .visible, presenting: cleanup.wrappedValue
        ) { kind in
            Button("确认清理", role: .destructive) {
                library.perform(.cleanLater(kind), "稍后再看已清理") { library.reload() }
            }
        } message: { _ in Text("范围包括未加载的页面，不受当前搜索条件限制。") }
    }
}
