import SwiftUI

private struct MessageFolder: Identifiable {
    let kind: Community
    let scope: SocialInbox
    let symbol: String
    let tint: Color
    var id: String { kind == .sessions ? scope.name : kind.rawValue }

    static let sections: [(String, [MessageFolder])] = [
        ("私信", [
            MessageFolder(kind: .sessions, scope: .recent, symbol: "bubble.left.and.bubble.right.fill", tint: .blue),
            MessageFolder(kind: .sessions, scope: .unread, symbol: "envelope.badge.fill", tint: .bili),
            MessageFolder(kind: .sessions, scope: .others, symbol: "person.crop.circle.badge.questionmark", tint: .purple),
            MessageFolder(kind: .sessions, scope: .groups, symbol: "person.3.fill", tint: .teal),
            MessageFolder(kind: .sessions, scope: .dustbin, symbol: "shield.lefthalf.filled", tint: .gray),
        ]),
        ("通知", [
            MessageFolder(kind: .reply, scope: .recent, symbol: "arrowshape.turn.up.left.fill", tint: .green),
            MessageFolder(kind: .at, scope: .recent, symbol: "at", tint: .indigo),
            MessageFolder(kind: .likes, scope: .recent, symbol: "hand.thumbsup.fill", tint: .orange),
            MessageFolder(kind: .system, scope: .recent, symbol: "bell.fill", tint: .red),
        ]),
    ]
}

struct MessageNavigation: View {
    @ObservedObject var model: PeopleModel
    let kind: Community
    let select: (Community, SocialInbox) -> Void
    var compact = false

    private func count(_ folder: MessageFolder) -> Int {
        if folder.scope == .dustbin { return model.dustbinCount }
        if folder.kind == .sessions && folder.scope != .unread { return 0 }
        return model.unread[folder.kind] ?? 0
    }
    private var selected: String { kind == .sessions ? model.scope.name : kind.rawValue }
    var body: some View {
        if compact {
            Menu {
                ForEach(MessageFolder.sections, id: \.0) { section in
                    Section(section.0) {
                        ForEach(section.1) { folder in
                            let badge = count(folder)
                            Button {
                                select(folder.kind, folder.scope)
                            } label: {
                                Label(badge > 0 ? "\(folder.id) · \(badge)" : folder.id,
                                      systemImage: selected == folder.id ? "checkmark" : folder.symbol)
                            }
                        }
                    }
                }
            } label: {
                Label(selected, systemImage: "sidebar.left").labelStyle(.titleAndIcon).font(.headline)
            }.hoverMenus(.borderlessButton).fixedSize().help("切换消息分类")
        } else {
            VStack(spacing: 0) {
                MessageSearch(model: model).padding(.horizontal, 12).frame(height: 54)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(MessageFolder.sections, id: \.0) { section in
                                Text(section.0).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.top, 10).padding(.bottom, 3).padding(.leading, 9)
                                ForEach(section.1) { folder in
                                    PanelSidebarRow(title: folder.id, symbol: folder.symbol, tint: folder.tint,
                                                    selected: selected == folder.id, count: count(folder)) {
                                        select(folder.kind, folder.scope)
                                    }
                                }
                            }
                        }.padding(.horizontal, 9).padding(.bottom, 12)
                    }.onChange(of: selected, initial: true) { _, page in proxy.scrollTo(page) }
                }
            }.frame(width: 210).background(.bar)
        }
    }
}

struct MessageSearch: View {
    @ObservedObject var model: PeopleModel
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            LocalSearchField("筛选已加载内容", text: $model.keyword).textFieldStyle(.plain)
            if !model.keyword.isEmpty {
                Button { model.keyword = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("清除搜索")
            }
        }.padding(.horizontal, 9).frame(height: 29).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct MessageSummary: View {
    let row: CommunityRow
    let kind: Community
    let group: Bool
    let hidePreview: Bool
    let open: () -> Void
    let profile: () -> Void

    @ViewBuilder private var portrait: some View {
        if !row.avatar.isEmpty {
            Avatar(url: row.avatar, diameter: 42)
        } else {
            let tint: Color = group ? .teal : (kind == .system ? .orange : .indigo)
            Circle().fill(tint.opacity(0.13)).frame(width: 42, height: 42).overlay {
                if group || kind == .system {
                    Image(systemName: group ? "person.3.fill" : "bell.fill")
                } else if !row.title.isEmpty && !row.title.hasPrefix("UID ") {
                    Text(verbatim: String(row.title.prefix(1))).font(.title3.weight(.medium))
                } else {
                    Image(systemName: "person.fill")
                }
            }.foregroundStyle(tint)
        }
    }
    var body: some View {
        let hasProfile = !group && row.mid > 0
        HStack(spacing: 10) {
            Button(action: hasProfile ? profile : open) { portrait.contentShape(Circle()) }
                .buttonStyle(.plain).pointerHighlight(in: Circle())
                .accessibilityLabel(hasProfile ? "打开\(row.title)的个人空间" : "打开\(row.title)")
            Button(action: open) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(verbatim: row.title).font(.headline).lineLimit(1)
                        if row.pinned { Image(systemName: "pin.fill").help("已置顶") }
                        if row.silenced { Image(systemName: "bell.slash.fill").help("免打扰") }
                        Spacer(minLength: 2)
                        if let date = row.timestamp {
                            Text(date, style: Calendar.current.isDateInToday(date) ? .time : .date)
                                .font(.caption).monospacedDigit().fixedSize().foregroundStyle(.secondary)
                        }
                        if row.unread > 0 {
                            Text(row.unread.formatted()).font(.caption.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                .background(row.silenced ? Color.secondary : Color.bili, in: Capsule())
                                .foregroundStyle(.white).accessibilityLabel("\(row.unread) 条未读")
                        }
                    }.font(.caption)
                    if !(kind == .sessions && hidePreview), !row.detail.isEmpty {
                        Text(verbatim: row.detail).foregroundStyle(.secondary).lineLimit(kind == .sessions ? 1 : 2)
                    }
                }.padding(.horizontal, 4).frame(minHeight: 48).contentShape(Rectangle())
            }.hoverButtons(.plain)
        }
    }
}
