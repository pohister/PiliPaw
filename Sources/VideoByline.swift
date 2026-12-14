import Combine
import SwiftUI

// One set of lookups per signed-in account, shared by visible grids and
// compact cards. Never put a relationship fetched here in a saved Video.
@MainActor final class CreatorFollows: ObservableObject {
    @Published private(set) var changed = Set<Int>()
    private let api: BiliService
    private let owner: Int?
    private var states = [Int: Bool]()
    private var pending = Set<Int>()
    private var reading = Set<Int>()
    private var task: Task<Void, Never>?

    init(api: BiliService, owner: Int?) {
        self.api = api
        self.owner = owner
    }

    func isFollowing(_ video: Video) -> Bool {
        if let mid = video.mid {
            if mid == owner { return false }
            if let known = states[mid] { return known }
        }
        return video.followedCreator == true
    }

    func update(_ mid: Int, followed: Bool) {
        pending.remove(mid)
        states[mid] = followed
        changed = [mid]
    }

    func request(_ video: Video) {
        guard let owner, video.showsUploader, let mid = video.mid, mid > 0, mid != owner,
              video.followedCreator == nil, states[mid] == nil, !reading.contains(mid) else { return }
        pending.insert(mid)
        guard task == nil else { return }
        task = Task { [weak self] in
            // Coalesce the newly visible rows of a scroll into one read.
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard let self else { return }
            defer { task = nil }
            while !pending.isEmpty {
                reading = Set(pending.prefix(50))
                pending.subtract(reading)
                do {
                    let followed = try await api.followedCreators(Array(reading))
                    // A follow/unfollow submitted after this request wins.
                    for id in reading where states[id] == nil { states[id] = followed.contains(id) }
                    changed = reading
                } catch {
                    if !Task.isCancelled { NSLog("读取视频作者关注状态失败 · %@", error.localizedDescription) }
                }
                reading.removeAll()
            }
        }
    }
}

enum VideoHint {
    static func color(follow: Bool, dark: Bool) -> CGColor {
        if follow {
            return dark ? CGColor(srgbRed: 1, green: 0.61, blue: 0.73, alpha: 1)
                        : CGColor(srgbRed: 0.72, green: 0.14, blue: 0.35, alpha: 1)
        }
        return dark ? CGColor(srgbRed: 1, green: 0.73, blue: 0.43, alpha: 1)
                    : CGColor(srgbRed: 0.64, green: 0.30, blue: 0.03, alpha: 1)
    }
}

// Keep the UP mark and the follow status intact when long text is truncated.
struct VideoByline: View {
    @Environment(\.colorScheme) private var scheme
    let video: Video
    @ObservedObject var follows: CreatorFollows
    var text: String? = nil

    private func pill(_ title: String, follow: Bool) -> some View {
        let color = Color(cgColor: VideoHint.color(follow: follow, dark: scheme == .dark))
        return Text(verbatim: title).font(.system(size: 10, weight: .medium)).foregroundStyle(color)
            .padding(.horizontal, 4).frame(height: 15)
            .background(color.opacity(0.12), in: .rect(cornerRadius: 4))
    }

    var body: some View {
        HStack(spacing: 4) {
            if let reason = video.recommendationReason { pill(reason, follow: false) }
            if follows.isFollowing(video) { pill("已关注", follow: true).fixedSize() }
            if video.showsUploader {
                Image(nsImage: BadgeArt.uploaderOutline).renderingMode(.template)
                    .fixedSize().accessibilityLabel("UP 主")
            }
            Text(verbatim: text ?? video.author).lineLimit(1)
                .frame(minWidth: video.author.isEmpty ? 0 : 38, alignment: .leading)
        }
        .lineLimit(1).foregroundStyle(.secondary)
        .onChange(of: video.mid, initial: true) { follows.request(video) }
        .id(ObjectIdentifier(follows))
    }
}
