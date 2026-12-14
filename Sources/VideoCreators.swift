import SwiftUI

struct VideoCreators: View {
    let library: Library
    @ObservedObject var player: Playback
    let detail: Detail

    @ViewBuilder private var publication: some View {
        let timestamp = player.video.season ? player.part?.stats.published ?? 0 : detail.published
        if timestamp > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
            Text(date, format: .dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
                .foregroundStyle(.secondary).font(.callout).lineLimit(1).fixedSize()
                .help("发布时间 · " + date.formatted(date: .long, time: .standard))
        }
    }

    var body: some View {
        if detail.creators.isEmpty {
            HStack(spacing: 10) {
                AuthorLink(library: library, mid: detail.video.mid, avatar: detail.avatar,
                           name: detail.video.author, diameter: 34, uploader: detail.video.showsUploader).font(.headline)
                if let mid = detail.video.mid, mid > 0, library.account?.mid != mid {
                    Button(player.engagement.following ? "已关注" : "关注") {
                        player.toggleFollow(library)
                    }.controlSize(.small)
                }
                Spacer()
                publication
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("创作团队").font(.headline)
                    Text("\(detail.creators.count) 人").font(.callout).foregroundStyle(.secondary)
                    if let error = player.creatorsError {
                        Button("重试关注状态", systemImage: "arrow.clockwise", action: player.readCreatorRelations)
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help(error)
                    }
                    Spacer()
                    publication
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 20) {
                        ForEach(detail.creators) { creator in
                            HStack(spacing: 7) {
                                profile(creator)
                                follow(creator)
                            }
                        }
                    }.padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .background(VerticalScrollRelay())
            }
        }
    }

    private func profile(_ creator: VideoCreator) -> some View {
        Button {
            library.show(.author(creator.id))
        } label: {
            HStack(spacing: 8) {
                Avatar(url: creator.avatar, diameter: 34, badge: creator.badge)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(verbatim: creator.name).font(.headline)
                            .foregroundStyle(creator.vip ? Color.red : .primary)
                        if creator.id == detail.video.mid {
                            Image(nsImage: BadgeArt.uploader).renderingMode(.original).accessibilityLabel("UP 主")
                        }
                    }
                    Text(verbatim: creator.role).font(.callout).foregroundStyle(.secondary)
                }.lineLimit(1).frame(maxWidth: 168, alignment: .leading)
            }.contentShape(Rectangle())
        }.hoverButtons(.plain).help(creator.name + " · " + creator.role)
         .accessibilityHint("打开个人空间")
    }

    @ViewBuilder private func follow(_ creator: VideoCreator) -> some View {
        if library.account?.mid != creator.id, library.account == nil || player.followedCreators != nil {
            let followed = player.followedCreators?.contains(creator.id) == true
            let title = followed ? "取消关注" : "关注"
            Button {
                if followed {
                    library.show(.confirm("取消关注", "确认取消关注 \(creator.name)？", .follow(creator.id, 2)),
                                 login: true, player: player)
                } else {
                    library.perform(.follow(creator.id, 1), "已关注 " + creator.name)
                }
            } label: {
                Image(systemName: followed ? "checkmark.circle" : "plus.circle.fill")
                    .font(.system(size: 16)).foregroundStyle(followed ? Color.secondary : .bili)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }.hoverButtons(.plain).help(title + creator.name).accessibilityLabel(title + creator.name)
        }
    }
}
