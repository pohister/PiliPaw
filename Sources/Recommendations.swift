import SwiftUI

struct RecommendationRules: Equatable {
    let source: String
    let titles: [String]
    let categories: [String]
    private let titlePattern: FilterPattern?
    private let zonePattern: FilterPattern?
    let seconds: Int
    let minViews: Int
    let percent: Int
    let exempt: Bool
    let related: Bool
    let retain: Bool
    var active: Bool { !titles.isEmpty || !categories.isEmpty || seconds > 0 || minViews > 0 || percent > 0 }

    init(_ defaults: UserDefaults = .standard) {
        func terms(_ key: String) -> [String] {
            (defaults.string(forKey: key) ?? "").split(whereSeparator: { "|,，、\n".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        func regex(_ field: String) -> FilterPattern? {
            defaults.bool(forKey: FilterPattern.key(field))
                ? FilterPattern(defaults.string(forKey: field) ?? "") : nil
        }
        source = defaults.string(forKey: "recommendationSource") ?? "web"
        titlePattern = regex("recommendationTitles")
        zonePattern = regex("recommendationZones")
        titles = terms("recommendationTitles")
        categories = terms("recommendationZones")
        seconds = max(0, defaults.integer(forKey: "recommendationSeconds"))
        minViews = max(0, defaults.integer(forKey: "recommendationViews"))
        percent = min(100, max(0, defaults.integer(forKey: "recommendationLikes")))
        exempt = defaults.object(forKey: "recommendationExempt") as? Bool ?? true
        related = defaults.bool(forKey: "recommendationRelated")
        retain = defaults.object(forKey: "recommendationRetain") == nil || defaults.bool(forKey: "recommendationRetain")
    }

    func permits(_ video: Video) -> Bool {
        if exempt && video.followedCreator == true { return true }
        if video.duration > 0 && video.duration < seconds { return false }
        if let count = video.recommendationViews, count >= 0 {
            if count < minViews { return false }
            if let likes = video.recommendationLikes, likes >= 0,
                Double(likes) * 100 < Double(count) * Double(percent)
            {
                return false
            }
        }
        if titlePattern?.matches(video.title)
            ?? titles.contains(where: { video.title.localizedCaseInsensitiveContains($0) })
        {
            return false
        }
        if let zone = video.recommendationZone,
            zonePattern?.matches(zone) ?? categories.contains(where: { zone.localizedCaseInsensitiveContains($0) })
        {
            return false
        }
        return true
    }
    func apply(_ videos: [Video], toRelated: Bool = false) -> [Video] {
        guard active, !toRelated || related else { return videos }
        return videos.filter(permits)
    }
    func previous(_ videos: [Video]) -> [Video] {
        guard retain else { return [] }
        // Match the original client's bound for a long scrolling session.
        return apply(videos.count > 200 ? Array(videos.prefix(50)) : videos)
    }

    /// Advance the actual server page even when the filter hides every entry.
    /// Bound automatic pagination so an all-blocking rule can't poll forever.
    func fetch(after page: Int, keeping previous: [Video], read: (Int) async throws -> Page) async throws -> (
        page: Int, result: Page
    ) {
        var index = page
        var seen = Set(previous.map(\.id))
        let limit = 3
        var next: String?
        for _ in 0..<limit {
            try Task.checkCancellation()
            index += 1
            let response = try await read(index)
            try Task.checkCancellation()
            let added = response.videos.filter { seen.insert($0.id).inserted }
            if !added.isEmpty {
                let all = page == 0 ? added + previous : previous + added
                return (index, Page(videos: all, next: response.next))
            }
            next = response.next
            if next == nil { break }
        }
        return (index, Page(videos: previous, next: next))
    }
}

struct RecommendationPreferences: View {
    @AppStorage("regex.recommendationTitles") private var titleRegex = false
    @AppStorage("regex.recommendationZones") private var zoneRegex = false
    @AppStorage("recommendationTitles") private var titles = ""
    @AppStorage("recommendationZones") private var categories = ""
    @AppStorage("recommendationSeconds") private var seconds = 0
    @AppStorage("recommendationViews") private var views = 0
    @AppStorage("recommendationLikes") private var percent = 0
    @AppStorage("recommendationExempt") private var exempt = true
    @AppStorage("recommendationRelated") private var related = false
    @AppStorage("recommendationRetain") private var retain = true
    @AppStorage("savedRcmdTip") private var showTip = true
    var body: some View {
        Section("推荐过滤") {
            TextField("屏蔽标题关键词", text: $titles, prompt: Text("预告 | 剧透")).pointerHighlight().id("filters")
            PatternControl(title: "标题", value: titles, enabled: $titleRegex)
            TextField("屏蔽分区关键词", text: $categories, prompt: Text("单机游戏 | 电子竞技")).pointerHighlight()
            PatternControl(title: "分区", value: categories, enabled: $zoneRegex)
            Text("普通关键词用 | 或逗号分隔，忽略大小写。分区过滤只对接口提供了分区名的视频生效。首页通常不返回分区名。").font(.caption).foregroundStyle(.secondary)
            threshold("最短时长（秒）", value: $seconds, maximum: 86400)
            threshold("最低播放量", value: $views, maximum: 1_000_000_000)
            threshold("最低点赞率（%）", value: $percent, maximum: 100)
            Text("设为 0 可关闭对应条件。点赞率按点赞数占播放量的百分比计算。").font(.caption).foregroundStyle(.secondary)
        }
        Section("推荐范围") {
            Toggle("豁免已关注的 UP 主", isOn: $exempt).id("scope")
            Toggle("也过滤播放页的相关视频", isOn: $related)
            Toggle("刷新首页时保留上次推荐", isOn: $retain)
            Toggle("显示上次看到位置提示", isOn: $showTip).disabled(!retain)
            Text("刷新首页或重新打开视频后生效。只有标记了关注状态的视频可豁免。搜索、热门和排行榜保持原样。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func threshold(_ title: String, value: Binding<Int>, maximum: Int) -> some View {
        TextField(
            title,
            value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(maximum, max(0, $0)) }),
            format: .number.grouping(.never)).pointerHighlight()
    }
}
