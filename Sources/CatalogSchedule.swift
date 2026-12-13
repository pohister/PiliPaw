import SwiftUI

struct ScheduleProgram: Identifiable {
    let id: String
    let time: String
    let description: String
    let video: Video
    let kind: Int
    let published: Bool
    init?(_ row: Object, kind: Int) {
        guard row.int("season_id") > 0 else { return nil }
        self.kind = kind
        time = row.text("pub_time")
        published = row.int("published") == 1
        let ep = row.int("episode_id")
        var show = Video(id: "ss" + row.text("season_id"), title: row.text("title"), cover: https(row.text("cover")))
        if published && ep > 0 { show.requestedEpisode = ep }
        video = show
        let status = row.int("delay") == 1 ? "延期 " + row.text("delay_reason") : published ? "已更新" : "预告"
        let label = row.text("pub_index")
        description = [kind == 1 ? "番剧" : "国创", label, status].filter { !$0.isEmpty }.joined(separator: " · ")
        id = "\(show.id)-\(ep)-\(time)-\(label)"
    }
}
struct ScheduleDay: Identifiable {
    let id: Int
    let label: String
    let today: Bool
    var programs: [ScheduleProgram]
    static func merged(_ calendars: [(Int, [Object])]) -> [Self] {
        var days = [Int: Self]()
        for (kind, calendar) in calendars {
            for row in calendar {
                let stamp = row.int("date_ts")
                guard stamp > 0 else { continue }
                let date = row.text("date")
                let today = row.int("is_today") == 1
                let weekdays = ["", "一", "二", "三", "四", "五", "六", "日"]
                let week = weekdays.indices.contains(row.int("day_of_week")) ? weekdays[row.int("day_of_week")] : ""
                let label = today ? "今天 · " + date : date + " 周" + week
                let shows = row.items("episodes").compactMap { ScheduleProgram($0, kind: kind) }
                if days[stamp] == nil { days[stamp] = Self(id: stamp, label: label, today: today, programs: []) }
                days[stamp]?.programs += shows
            }
        }
        return days.values.sorted { $0.id < $1.id }.map { day in
            var unique = Set<String>()
            var item = day
            item.programs = day.programs.filter { unique.insert($0.id).inserted }.sorted { $0.time < $1.time }
            return item
        }
    }
}

extension BiliService {
    func catalogCalendar(_ kind: Int) async throws -> [Object] {
        try await request("/pgc/web/timeline", ["types": String(kind), "before": "6", "after": "6"]).items("result")
    }
}
@MainActor final class ScheduleModel: ObservableObject {
    @Published var days = [ScheduleDay]()
    @Published var selected = 0
    @Published var filter = 0
    @Published var loading = false
    @Published var issues = [String]()
    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        var data = [(Int, [Object])]()
        issues = []
        for kind in [1, 4] {
            do {
                let rows = try await BiliService.shared.catalogCalendar(kind)
                guard !Task.isCancelled else { return }
                data.append((kind, rows))
            } catch {
                if Task.isCancelled { return }
                issues.append((kind == 1 ? "番剧" : "国创") + " · " + error.localizedDescription)
            }
        }
        days = ScheduleDay.merged(data)
        if !days.contains(where: { $0.id == selected }) {
            selected = days.first(where: { $0.today })?.id ?? days.first?.id ?? 0
        }
    }
}
struct ScheduleView: View {
    @ObservedObject var library: Library
    @StateObject private var schedule = ScheduleModel()
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("类型", selection: $schedule.filter) {
                    Text("全部").tag(0)
                    Text("番剧").tag(1)
                    Text("国创").tag(4)
                }.pointerHighlight().labelsHidden().pickerStyle(.segmented).frame(width: 172)
                Spacer()
                if let index = schedule.days.firstIndex(where: { $0.id == schedule.selected }) {
                    Button("前一天", systemImage: "chevron.left") { schedule.selected = schedule.days[index - 1].id }
                        .labelStyle(.iconOnly).disabled(index == 0)
                    Picker("日期", selection: $schedule.selected) {
                        ForEach(schedule.days) { day in Text(day.label).tag(day.id) }
                    }.pointerHighlight().labelsHidden().frame(width: 144)
                    Button("后一天", systemImage: "chevron.right") { schedule.selected = schedule.days[index + 1].id }
                        .labelStyle(.iconOnly).disabled(index + 1 >= schedule.days.count)
                }
                Button("刷新", systemImage: "arrow.clockwise") { Task { await schedule.load() } }.labelStyle(.iconOnly)
            }.disabled(schedule.loading)
            ForEach(schedule.issues, id: \.self) { Text($0).foregroundStyle(.red) }
            let all = schedule.days.first(where: { $0.id == schedule.selected })?.programs ?? []
            let rows = all.filter { schedule.filter == 0 || $0.kind == schedule.filter }
            if schedule.loading {
                ProgressView("正在读取更新表…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                ContentUnavailableView("当日暂无更新", systemImage: "calendar")
            } else {
                List(rows) { show in
                    Button {
                        library.open(show.video)
                    } label: {
                        HStack(spacing: 14) {
                            Text(show.time).font(.headline.monospacedDigit()).frame(width: 50)
                            Cover(url: show.video.cover, width: 180).frame(width: 52, height: 70).clipShape(
                                .rect(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(show.video.title).font(.headline).lineLimit(2)
                                Text(show.description).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: show.published ? "play.circle" : "rectangle.stack").foregroundStyle(
                                .secondary)
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.hoverButtons(.plain)
                }
            }
        }
        .pullToRefresh(id: [schedule.filter, schedule.selected], enabled: !schedule.loading) {
            Task { await schedule.load() }
        }
        .padding(.horizontal).task { await schedule.load() }
    }
}
