import SwiftUI

/// Keep profile, live room and in-page feed targets independent.
struct FollowedCreator: View {
    let library: Library
    let person: CommunityRow
    let live: CommunityRow?
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ProfileAvatar(library: library, mid: person.mid, avatar: person.avatar, name: person.title)
                .help("打开个人空间")
                .overlay(alignment: .topTrailing) {
                    if live == nil && person.unread > 0 && !selected {
                        Circle().fill(Color.bili).frame(width: 7, height: 7).allowsHitTesting(false)
                    }
                }
            Button(action: choose) {
                HStack(spacing: 3) {
                    Text(verbatim: person.title).font(.callout.weight(.medium)).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle()).foregroundStyle(selected ? Color.bili : Color.primary)
            }
            .help("只看\(person.title)的动态")
            .accessibilityLabel("只看\(person.title)的动态")
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let live {
                Button {
                    library.open(Video(id: "live:" + live.id, title: live.detail, author: live.title))
                } label: {
                    Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(Color.bili)
                }
                .help("直播中 · " + live.detail).accessibilityLabel("进入\(live.title)的直播间")
            }
        }
        .buttonStyle(.plain).frame(width: live == nil ? 130 : 150)
    }
}

struct FollowingCreators: View {
    let library: Library
    @ObservedObject var model: PostModel
    @ObservedObject var people: SocialPeoplePage
    let owner: Int
    @StateObject private var search = SocialContactStore()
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

    private func page(reset: Bool) {
        if searching {
            Task { await search.find(owner: owner, reset: reset) }
        } else if reset {
            Task { await people.load(nil, reset: true, preserveTail: true) }
        } else {
            Task { await people.loadCreators(owner: owner) }
        }
    }

    var body: some View {
        let entries = rows
        let busy = searching ? search.busy : people.busy
        let error = searching ? search.error : people.error
        HStack(spacing: 10) {
            Button("全部关注") { Task { await model.selectCreator(nil) } }
                .buttonStyle(.plain).font(.callout.weight(.semibold))
                .foregroundStyle(model.selectedCreator == nil ? Color.bili : .primary)
                .disabled(model.busy)
            Divider().frame(height: 20)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(entries, id: \.mid) { item in
                            FollowedCreator(library: library, person: item,
                                            live: people.live.first { $0.mid == item.mid },
                                            selected: model.selectedCreator?.mid == item.mid) {
                                Task { await model.selectCreator(item) }
                            }
                        }
                        if entries.isEmpty && error == nil && !busy {
                            Text(term.isEmpty || searching ? "暂无匹配的关注用户" : "未找到，按回车搜索关注")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let error {
                            SocialPageFailure(message: error) { page(reset: searching ? entries.isEmpty : people.retryFromStart) }
                                .font(.caption).lineLimit(1)
                        } else if busy {
                            ProgressView().controlSize(.small)
                        } else if searching ? search.more : (term.isEmpty && (people.more || people.directoryPage != nil)) {
                            Color.clear.frame(width: 1).id("next-\(entries.count)").onAppear { page(reset: false) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    if let id = model.selectedCreator?.mid { reader.scrollTo(id, anchor: .center) }
                }
            }
            TextField("搜索关注", text: $people.term).localSearchTarget()
                .textFieldStyle(.roundedBorder).frame(width: 118)
                .help("输入名称或 UID 筛选，回车搜索全部关注")
                .onSubmit {
                    guard !term.isEmpty else { return }
                    search.text = term
                    search.restart()
                    page(reset: true)
                }
        }
        .frame(height: 38)
    }
}
