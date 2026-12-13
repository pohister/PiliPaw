import SwiftUI

struct Feed: View {
    @ObservedObject var library: Library
    @StateObject private var toolbar = FeedToolbarMaterial.Visibility()

    var body: some View {
        // A Group would distribute the overlay to each branch, rebuilding
        // the timeline and its scroll view every time the section changes.
        ZStack {
            if library.section == .downloads && library.query.isEmpty {
                OfflineView(cache: library.cache, library: library)
            } else if library.query.isEmpty && library.section.needsAccount && library.account == nil {
                ContentUnavailableView {
                    Label(library.section.rawValue, systemImage: library.section.icon)
                } description: {
                    Text("登录哔哩哔哩后查看\(library.section.rawValue)")
                } actions: {
                    Button("登录账号") { library.showLogin = true }.hoverButtons(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if library.section == .subscriptions && library.query.isEmpty {
                Color.clear
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                    .scrollEdgeEffectHidden(true, for: .top)
            } else if library.loading && library.items.isEmpty {
                ProgressView("正在加载…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = library.error, library.items.isEmpty {
                FailureView(message: error, retry: library.reload)
            } else if library.items.isEmpty {
                ContentUnavailableView(
                    emptyTitle, systemImage: library.query.isEmpty ? library.section.icon : "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    let top = geometry.safeAreaInsets.top
                    VideoGrid(library: library, topInset: top, toolbar: toolbar)
                        .overlay(alignment: .top) {
                            if top > 0 {
                                FeedToolbarMaterial(visibility: toolbar)
                                    .frame(height: top + FeedToolbarMaterial.reach)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .ignoresSafeArea(.container, edges: .top)
                }
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .scrollEdgeEffectHidden(true, for: .top)
            }
        }
        .overlay {
            if let posts = library.retainedTimeline {
                let visible = library.following === posts
                TimelineHost(library: library, posts: posts, visible: visible)
                    .id(ObjectIdentifier(posts))
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            FeedControls(library: library).background { VerticalScrollRelay() }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pullToRefresh(id: [library.section.rawValue, library.query, library.category, library.sort],
                       enabled: library.canPullRefresh) {
            library.refreshHead()
        }
        .overlay(alignment: .top) {
            if library.refreshing {
                ProgressView().controlSize(.small).padding(8)
                    .background(.regularMaterial, in: .circle)
                    .padding(.top, 8).allowsHitTesting(false)
            }
        }
    }

    var emptyTitle: String {
        if !library.query.isEmpty { return "未找到相关视频" }
        switch library.section {
        case .history: return "暂无观看记录"
        case .downloads: return "暂无离线视频"
        case .saved: return "右键点击视频卡片即可添加书签"
        default: return "暂无视频"
        }
    }

}

// Keep exactly one rendered timeline for as long as its model is cached.
// Detach the hosting view when leaving the page. Its scroll view, responders
// and local wheel monitors then have no window to handle events in.
private struct TimelineHost: NSViewRepresentable {
    let library: Library
    let posts: PostModel
    let visible: Bool

    final class Slot: NSView {
        var timeline: NSHostingView<AnyView>?
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Slot, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }
    func makeNSView(context: Context) -> Slot { Slot() }
    func updateNSView(_ slot: Slot, context: Context) {
        slot.isHidden = !visible
        guard visible else {
            slot.timeline?.removeFromSuperview()
            return
        }
        let page = AnyView(DynamicView(library: library, mid: nil, following: posts)
            .environment(\.self, context.environment))
        let host: NSHostingView<AnyView>
        if let cached = slot.timeline {
            host = cached
            host.rootView = page
        } else {
            host = NSHostingView(rootView: page)
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            slot.timeline = host
        }
        if host.superview == nil {
            host.frame = slot.bounds
            slot.addSubview(host)
        }
    }
}

struct FailureView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("载入失败", systemImage: "exclamationmark.circle")
        } description: {
            Text(message)
        } actions: {
            Button("重新载入", action: retry).hoverButtons(.borderedProminent)
        }
    }
}

struct GridCardActions: View {
    let video: Video
    let library: Library
    let bookmarked: Bool
    let inWatchLater: Bool
    var body: some View {
        Button(video.articleID == nil ? "播放" : "阅读", systemImage: video.articleID == nil ? "play.fill" : "doc.text") { library.open(video) }
        if video.queueable {
            Button("下一个播放", systemImage: "text.insert") { library.enqueue(video, first: true) }
            Button("添加到播放队列", systemImage: "text.badge.plus") { library.enqueue(video) }
        }
        if library.section == .home && library.query.isEmpty {
            Button("仅在本机隐藏此推荐", systemImage: "eye.slash") { library.hideRecommendation(video) }
            if video.reasons?.isEmpty == false {
                Button("向站点反馈不感兴趣…", systemImage: "hand.thumbsdown") { library.show(.feedback(video), login: true) }
            }
        }
        if let mid = video.mid {
            Button("UP 主空间", systemImage: "person.crop.circle") { library.show(.author(mid)) }
        }
        if video.id.hasPrefix("au:") { AudioSongActions(library: library, song: video) }
        if video.id.hasPrefix("BV") {
            let remove = library.laterState(video.id) ?? inWatchLater
            Button(remove ? "移出稍后再看" : "稍后再看", systemImage: "clock") {
                library.perform(.later(video, !remove), remove ? "已移出稍后再看" : "已加入稍后再看") {
                    if remove { library.reloadAfterChange() }
                }
            }
            if let aid = video.aid {
                Button("管理收藏", systemImage: "star") { library.show(.favorite([aid], nil), login: true) }
            }
        }
        Button(bookmarked ? "移除本机书签" : "加入本机书签", systemImage: "bookmark") {
            library.toggleBookmark(video)
        }
        Divider()
        if let link = video.link {
            Button("复制视频链接", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.absoluteString, forType: .string)
            }
            Link("在浏览器中打开", destination: link).pointerHighlight()
        }
    }
}

struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

struct CardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.snappy(duration: 0.16), value: configuration.isPressed)
    }
}
