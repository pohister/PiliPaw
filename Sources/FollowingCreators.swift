import SwiftUI

/// Keep profile, live room and in-page feed targets independent.
struct FollowedCreator: View {
    let library: Library
    let person: CommunityRow
    let live: CommunityRow?
    let selected: Bool
    let choose: () -> Void

    private var filterTitle: String {
        selected ? "取消筛选，返回全部关注" : "只看\(person.title)的动态"
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: choose) {
                HStack(spacing: 6) {
                    Avatar(url: person.avatar, diameter: 38)
                        .overlay {
                            if selected { Circle().strokeBorder(Color.bili, lineWidth: 2) }
                        }
                        .overlay(alignment: .topTrailing) {
                            if live == nil && person.unread > 0 && !selected {
                                Circle().fill(Color.bili).frame(width: 7, height: 7)
                            }
                        }
                    Text(verbatim: person.title).font(.callout.weight(.medium)).lineLimit(1)
                        .foregroundStyle(selected ? Color.bili : Color.primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .help(filterTitle).accessibilityLabel(filterTitle)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button { library.show(.author(person.mid)) } label: {
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                    .frame(width: 18, height: 32).contentShape(Rectangle())
            }
            .help("打开个人空间").accessibilityLabel("打开\(person.title)的个人空间")
            if let live {
                Button {
                    library.open(Video(id: "live:" + live.id, title: live.detail, author: live.title))
                } label: {
                    Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(Color.bili)
                }
                .help("直播中 · " + live.detail).accessibilityLabel("进入\(live.title)的直播间")
            }
        }
        .buttonStyle(.plain)
    }
}

struct FollowingCreators: View {
    let library: Library
    @ObservedObject var model: PostModel
    @ObservedObject var people: SocialPeoplePage
    let owner: Int
    @StateObject private var search = SocialContactStore()
    @State private var leadingID: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var selectionTask = State<Task<Void, Never>?>(initialValue: nil)
    private var term: String { people.term.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var searching: Bool { !term.isEmpty && term == search.term }

    private var rows: [CommunityRow] {
        if searching { return search.results }
        var seen = Set<Int>()
        return (people.live + people.items + people.directory).filter {
            seen.insert($0.mid).inserted &&
                (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) || String($0.mid).contains(term))
        }
    }

    private func select(_ creator: CommunityRow?) {
        selectionTask.wrappedValue?.cancel()
        selectionTask.wrappedValue = Task { [model] in await model.selectCreator(creator) }
    }

    private func page(reset: Bool) {
        if searching {
            Task { await search.find(owner: owner, reset: reset) }
        } else if reset {
            Task { await people.load(nil, reset: true, preserveTail: true) }
        } else {
            Task { await people.loadCreators(owner: owner) }
        }
    }

    private static let arrowWidth: CGFloat = 22

    private func step(back: Bool, to target: Int?) -> some View {
        let title = back ? "上一组关注" : "下一组关注"
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { leadingID = target }
        } label: {
            Image(systemName: back ? "chevron.left" : "chevron.right")
                .font(.callout.weight(.medium)).frame(width: Self.arrowWidth, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerHighlight().disabled(target == nil)
        .accessibilityLabel(title).help(title)
    }

    private func strip(_ entries: [CommunityRow], more: Bool) -> some View {
        GeometryReader { proxy in
            // Fit whole creators between the arrows, including the last page.
            let gap: CGFloat = 14
            let inset: CGFloat = 4
            let minimum: CGFloat = 144
            let width = proxy.size.width
            let overflow = CGFloat(entries.count) * (minimum + gap) - gap > width
            let available = width - (overflow ? 2 * (Self.arrowWidth + inset) : 0)
            let columns = max(1, Int((available + gap) / (minimum + gap)))
            let cell = overflow ? max(1, (available + gap) / CGFloat(columns) - gap) : minimum
            let first = entries.firstIndex { $0.mid == leadingID } ?? 0
            let last = max(0, entries.count - columns)
            HStack(spacing: inset) {
                if overflow {
                    step(back: true, to: first > 0 ? entries[max(0, first - columns)].mid : nil)
                }
                ScrollView(.horizontal) {
                    LazyHStack(spacing: gap) {
                        ForEach(entries, id: \.mid) { item in
                            let selected = model.selectedCreator?.mid == item.mid
                            FollowedCreator(library: library, person: item,
                                            live: people.live.first { $0.mid == item.mid }, selected: selected) {
                                select(selected ? nil : item)
                            }
                            .frame(width: cell)
                            .background {
                                // An extra trailing cell can sit just beyond the last aligned page.
                                if more && item.mid == entries.last?.mid {
                                    Color.clear.onAppear { page(reset: false) }
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                // A legacy mouse scroller takes height away from the 38 pt avatars.
                .scrollIndicators(.never, axes: .horizontal)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                .scrollPosition(id: $leadingID, anchor: .leading)
                .onAppear { leadingID = model.selectedCreator?.mid }
                .onChange(of: term) { leadingID = entries.first?.mid }
                if overflow {
                    step(back: false, to: first < last ? entries[min(last, first + columns)].mid : nil)
                }
            }
        }
    }

    var body: some View {
        let entries = rows
        let busy = searching ? search.busy : people.busy
        let error = searching ? search.error : people.error
        let more = searching ? search.more : (term.isEmpty && (people.more || people.directoryPage != nil))
        HStack(spacing: 10) {
            Button("全部关注") { select(nil) }
                .buttonStyle(.plain).font(.callout.weight(.semibold))
                .foregroundStyle(model.selectedCreator == nil ? Color.bili : .primary)
                .disabled(model.busy)
            Divider().frame(height: 20)
            if entries.isEmpty {
                if let error {
                    SocialPageFailure(message: error) { page(reset: searching || people.retryFromStart) }
                        .font(.caption).lineLimit(1)
                } else if busy {
                    ProgressView().controlSize(.small)
                } else if more {
                    ProgressView().controlSize(.small).onAppear { page(reset: false) }
                } else {
                    Text(term.isEmpty || searching ? "暂无匹配的关注用户" : "未找到，按回车搜索关注")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            } else {
                strip(entries, more: more && !busy && error == nil)
                if let error {
                    Button("重试", systemImage: "arrow.clockwise") { page(reset: !searching && people.retryFromStart) }
                        .labelStyle(.iconOnly).help(error)
                } else if busy {
                    ProgressView().controlSize(.small)
                }
            }
            LocalSearchField("搜索关注", text: $people.term)
                .textFieldStyle(.roundedBorder).frame(width: 118)
                .help("输入名称或 UID 筛选，回车搜索全部关注")
                .onSubmit {
                    guard !term.isEmpty else { return }
                    search.text = term
                    search.restart()
                    page(reset: true)
                }
        }
        .frame(height: 46)
    }
}
