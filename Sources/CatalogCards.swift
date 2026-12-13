import SwiftUI

struct CatalogMusic {
    struct Point {
        let date: Int
        let value: Int
    }
    let image: String
    let metrics: String
    let badges: String
    let trend: [Point]
    init(_ song: Object) {
        image = https(song.text("mv_cover"))
        var facts = [String]()
        if song["listen_pv"] != nil { facts.append(countText(song.int("listen_pv")) + " 次收听") }
        if song["wish_count"] != nil { facts.append(countText(song.int("wish_count")) + " 人想听") }
        let heat = song.object("hot_song_heat")
        if heat["last_heat"] != nil { facts.append("热度 " + countText(heat.int("last_heat"))) }
        metrics = facts.joined(separator: " · ")
        let awards =
            (song["achievement"] as? [String] ?? []) + [song.text("music_rank"), song.text("recreation_rank")]
        badges = awards.filter { !$0.isEmpty }.joined(separator: " · ")
        trend = heat.items("song_heat").map { Point(date: $0.int("date"), value: $0.int("heat")) }.sorted {
            $0.date < $1.date
        }
    }
}
struct CatalogMatch {
    struct Team {
        let name: String
        let icon: String
        let mid: Int
        let note: String
        init(_ row: Object) {
            name = row.text("title")
            let path = row.text("logoFull").isEmpty ? row.text("logo") : row.text("logoFull")
            icon = path.hasPrefix("/") && !path.hasPrefix("//") ? "https://i1.hdslb.com" + path : https(path)
            mid = row.int("uid")
            note = [row.text("sub_title"), row.text("division_name")].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
    static func replay(_ row: Object, title: String) -> CatalogTarget? {
        let playback = https(row.text("playback"))
        if let media = Video.pgc(playback) { return .video(media) }
        if let bv = Video.identifier(in: playback) {
            var video = Video(id: bv, title: title)
            if let part = URLComponents(string: playback)?.queryItems?.first(where: { $0.name == "p" })?.value
                .flatMap(Int.init), part > 0
            {
                video.partIndex = part
            }
            return .video(video)
        }
        if let url = URL(string: playback) {
            let site =
                url.scheme == "https" && (url.host == "bilibili.com" || url.host?.hasSuffix(".bilibili.com") == true)
            let app = url.scheme == "bilibili" && url.host == "video"
            let suffix = url.lastPathComponent
            if app || (site && url.path.hasPrefix("/video/")) || (url.scheme == nil && playback.hasPrefix("av")) {
                let key = suffix.hasPrefix("av") ? String(suffix.dropFirst(2)) : suffix
                if let number = Int(key), number > 0 { return .aid(number) }
            }
        }
        if let bv = Video.identifier(in: row.text("bvid")) { return .video(Video(id: bv, title: title)) }
        if row.int("aid") > 0 { return .aid(row.int("aid")) }
        if let url = CatalogProduct.url(playback), let host = url.host,
            host.hasSuffix(".bilibili.com") || ["b23.tv", "bilibili.com"].contains(host)
        {
            return .route(.web("赛事回放", url))
        }
        return nil
    }
    let home: Team
    let away: Team
    let score: String
    let status: String
    init(_ row: Object) {
        home = Team(row.object("home_team"))
        away = Team(row.object("away_team"))
        let phase = row.int("contest_status")
        status = [1: "未开始", 2: "直播中", 3: "已结束"][phase] ?? ""
        score = phase == 1 ? "VS" : "\(row.int("home_score")) : \(row.int("away_score"))"
    }
}
enum CatalogFeature {
    case music(CatalogMusic)
    case match(CatalogMatch)
}
struct CatalogCardView: View {
    @ObservedObject var library: Library
    @ObservedObject var model: CatalogModel
    let feature: CatalogFeature
    var body: some View {
        switch feature {
        case .music(let info):
            HStack(spacing: 16) {
                if !info.image.isEmpty {
                    Button {
                        model.presentation = .artwork(model.page.title, info.image)
                    } label: {
                        Cover(url: info.image, width: 240).frame(width: 86, height: 86).clipShape(
                            .rect(cornerRadius: 10))
                    }
                    .hoverButtons(.plain)
                }
                VStack(alignment: .leading, spacing: 7) {
                    if !info.badges.isEmpty { Text(info.badges).bold().lineLimit(2) }
                    if !info.metrics.isEmpty { Text(info.metrics).font(.callout).foregroundStyle(.secondary) }
                    Button("搜索同名视频") {
                        library.search = model.page.title
                        library.submit()
                    }.hoverButtons(.borderless)
                }
                Spacer()
                if info.trend.count > 1 {
                    let values = info.trend.map { CGFloat($0.value) }
                    let low = values.min() ?? 0
                    let high = values.max() ?? 0
                    VStack {
                        Canvas { ctx, size in
                            var graph = Path()
                            for (i, number) in values.enumerated() {
                                let pt = CGPoint(
                                    x: CGFloat(i) / CGFloat(values.count - 1) * size.width,
                                    y: (1 - (number - low) / max(1, high - low)) * size.height)
                                if i == 0 { graph.move(to: pt) } else { graph.addLine(to: pt) }
                            }
                            ctx.stroke(graph, with: .color(.bili), lineWidth: 2)
                        }.frame(width: 145, height: 45)
                        Text("近 \(values.count) 日热度").font(.caption)
                    }
                }
            }.padding(10).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        case .match(let game):
            HStack {
                team(game.home)
                VStack(spacing: 6) {
                    Text(game.score).font(.title.bold().monospacedDigit())
                    Text(game.status).foregroundStyle(.secondary)
                }.frame(minWidth: 100)
                team(game.away)
            }.padding(.vertical, 10).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        }
    }
    private func team(_ team: CatalogMatch.Team) -> some View {
        Button {
            if team.mid > 0 { library.show(.author(team.mid)) }
        } label: {
            VStack(spacing: 6) {
                if !team.icon.isEmpty {
                    Cover(url: team.icon, width: 160).frame(width: 58, height: 58).clipShape(Circle())
                }
                Text(team.name).font(.headline).lineLimit(2)
                if !team.note.isEmpty { Text(team.note).font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity)
        }.hoverButtons(.plain)
    }
}
extension CatalogPage {
    static func shop(_ data: Object, after: Int) -> Self {
        var result = Self(title: ChannelSection.shop.rawValue)
        result.items = data.items("data").map {
            let item = CatalogProduct($0)
            return CatalogRow(item.id, item.title, item.summary, item.image, .present(.product(item)))
        }
        let cursor = data.int("nextSearchAfter")
        if data.int("haveNextPage") == 1, cursor > 0, cursor != after, !result.items.isEmpty {
            result.more = true
            result.cursor = cursor
        }
        if data.int("showMoreTab") == 1 {
            result.store = CatalogProduct.url(data.text("clickUrl"))
            if !data.text("showMoreDesc").isEmpty { result.storeTitle = data.text("showMoreDesc") }
        }
        return result
    }
}
