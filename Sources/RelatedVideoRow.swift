import SwiftUI

// Related-only metadata stays out of saved videos, bookmarks and the play queue.
struct RelatedVideo: Identifiable {
    let video: Video
    var id: String { video.id }
    var avatar = ""
    var date = ""
    var danmaku: Int?
    var badge: String?
}

extension RelatedVideo {
    init?(_ row: Object) {
        guard let video = Video.recommendation(row) else { return nil }
        self.init(video: video)
        avatar = https(row.object("owner").text("face"))
        if let count = Int(row.object("stat").text("danmaku")), count >= 0 { danmaku = count }
        let timestamp = row.int("pubdate")
        if timestamp > 0 {
            date = Date(timeIntervalSince1970: Double(timestamp)).formatted(date: .numeric, time: .omitted)
        }
        // Use the same badge precedence as the original horizontal video card.
        if !row.object("charging_pay").text("level").isEmpty {
            badge = "充电专属"
        } else if row.object("rights").int("is_cooperation") == 1 {
            badge = "合作"
        } else if !row.text("pgc_label").isEmpty {
            badge = row.text("pgc_label")
        } else if row.int("season_id") > 0 && row["is_ogv"] as? Bool == false {
            badge = "合集"
        } else if row.int("videos") > 1 {
            badge = "\(row.int("videos")) P"
        }
    }
}

struct SidebarThumbnail: View {
    let url: String
    let duration: Int
    let badge: String?
    var body: some View {
        Cover(url: url, width: 320).frame(width: 112, height: 68)
            .overlay(alignment: .topLeading) {
                if let badge {
                    Text(verbatim: badge).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.bili.mix(with: .black, by: 0.16), in: .rect(cornerRadius: 4))
                        .padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if duration > 0 {
                    Text(clockText(Double(duration))).font(.caption.monospacedDigit())
                        .foregroundStyle(.white).padding(3)
                        .background(.black.opacity(0.65), in: .rect(cornerRadius: 4)).padding(4)
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .allowsHitTesting(false)
    }
}

struct RelatedVideoRow: View {
    let library: Library
    let item: RelatedVideo
    private var video: Video { item.video }

    @ViewBuilder private var author: some View {
        let label = HStack(spacing: 5) {
            Avatar(url: item.avatar, diameter: 16)
            VideoByline(video: video, follows: library.recommendationFollows)
        }.contentShape(Rectangle())
        if let mid = video.mid, mid > 0 {
            Button { library.show(.author(mid)) } label: { label }
                .hoverButtons(.plain).accessibilityHint("打开个人空间")
        } else {
            label.allowsHitTesting(false)
        }
    }

    private var counts: some View {
        HStack(spacing: 9) {
            if let views = video.recommendationViews, views >= 0 {
                Label(countText(views), systemImage: "play.rectangle").accessibilityLabel("播放量 \(views)")
            }
            if let danmaku = item.danmaku {
                Label(countText(danmaku), systemImage: "text.bubble").accessibilityLabel("弹幕 \(danmaku)")
            }
            if !item.date.isEmpty {
                Spacer(minLength: 0)
                Text(item.date).layoutPriority(-1)
            }
        }
        .labelStyle(CompactLabel()).font(.caption).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.85).allowsHitTesting(false)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button { library.open(video) } label: {
                SidebarThumbnail(url: video.cover, duration: video.duration, badge: item.badge)
                    .contentShape(Rectangle())
            }.hoverButtons(.plain).accessibilityLabel("播放" + video.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: video.title).font(.system(size: 13, weight: .medium))
                    .lineLimit(2, reservesSpace: true).allowsHitTesting(false)
                author.font(.caption)
                counts
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            Button { library.open(video) } label: { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("播放\(video.title)")
        }
    }
}
