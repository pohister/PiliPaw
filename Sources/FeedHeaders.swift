import SwiftUI

struct FeedTab: Identifiable {
    let id: String
    let title: String
    var symbol: String?

    static let rankings: [Self] = {
        // Ranking uses the newer region IDs. Video search still uses its own zones.
        let regions = [
            ("0", "全站"), ("1005", "动画"), ("1003", "音乐"), ("1004", "舞蹈"), ("1008", "游戏"),
            ("1010", "知识"), ("1012", "科技"), ("1018", "运动"), ("1013", "汽车"), ("1020", "美食"),
            ("1024", "动物圈"), ("160", "生活"), ("1007", "鬼畜"), ("1014", "时尚"), ("1002", "娱乐"), ("1001", "影视"),
        ]
        var tabs = regions.map { Self(id: $0.0, title: $0.1, symbol: $0.0 == "0" ? "chart.bar.fill" : nil) }
        let seasons = SeasonCategory.all.map { Self(id: $0.rankingID, title: $0.section.rawValue) }
        tabs.insert(contentsOf: seasons.prefix(2), at: 1)
        return tabs + seasons.dropFirst(2)
    }()
}

private struct FeedTabButtons: View {
    let tabs: [FeedTab]
    let selected: String
    var secondary = false
    let action: (String) -> Void

    var body: some View {
        HStack(spacing: secondary ? 4 : 5) {
            ForEach(tabs) { tab in
                let active = selected == tab.id
                Button { action(tab.id) } label: {
                    HStack(spacing: 5) {
                        if let symbol = tab.symbol { Image(systemName: symbol) }
                        Text(verbatim: tab.title)
                    }
                    .font(secondary ? .callout : .body).fontWeight(active ? .semibold : .regular)
                    .foregroundStyle(active ? Color.bili : secondary ? Color.secondary : Color.primary)
                    .padding(.horizontal, 11).frame(height: secondary ? 26 : 31)
                    .background(active ? Color.bili.opacity(0.14) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }.buttonStyle(.plain).pointerHighlight(in: Capsule())
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

struct FeedTabStrip: View {
    let tabs: [FeedTab]
    let selected: String
    var secondary = false
    let action: (String) -> Void
    private let clipped = State(initialValue: Edge.Set())

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                FeedTabButtons(tabs: tabs, selected: selected, secondary: secondary, action: action)
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: [selected, tabs.last?.id ?? ""], initial: true) { _, _ in scroll.scrollTo(selected) }
                .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width } action: { previous, width in
                    if width < previous { scroll.scrollTo(selected) }
                }
                .onScrollGeometryChange(for: Edge.Set.self) { geometry in
                    var edges: Edge.Set = []
                    if geometry.visibleRect.minX > 0.5 { edges.insert(.leading) }
                    if geometry.visibleRect.maxX + 0.5 < geometry.contentSize.width { edges.insert(.trailing) }
                    return edges
                } action: { _, edges in clipped.wrappedValue = edges }
                .mask {
                    HStack(spacing: 0) {
                        if clipped.wrappedValue.contains(.leading) {
                            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 16)
                        }
                        Color.black
                        if clipped.wrappedValue.contains(.trailing) {
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 16)
                        }
                    }
                }
        }
    }
}

private struct HeaderIcon: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 30, height: 30).contentShape(Circle())
        }.buttonStyle(.plain).pointerHighlight(in: Circle()).help(title).accessibilityLabel(title)
    }
}

struct SearchResultsHeader: View {
    @ObservedObject var library: Library

    private static let orders = [
        ("totalrank", "综合排序"), ("click", "最多播放"), ("pubdate", "最新发布"), ("stow", "最多收藏"),
    ].map { FeedTab(id: $0.0, title: $0.1) }
    // The search endpoint takes tids, which differ from ranking region IDs.
    private static let zones = [
        ("0", "全部分区"), ("1", "动画"), ("3", "音乐"), ("4", "游戏"), ("5", "娱乐"),
        ("11", "电视剧"), ("13", "番剧"), ("23", "电影"), ("36", "知识"), ("129", "舞蹈"),
        ("155", "时尚"), ("160", "生活"), ("181", "影视"), ("188", "科技"), ("211", "美食"),
        ("217", "动物圈"), ("223", "汽车"), ("234", "运动"),
    ].map { FeedTab(id: $0.0, title: $0.1) }
    private static let durations = [
        ("0", "全部时长"), ("1", "10 分钟内"), ("2", "10 至 30 分钟"), ("3", "30 至 60 分钟"), ("4", "60 分钟以上"),
    ].map { FeedTab(id: $0.0, title: $0.1) }

    private func selection(_ key: ReferenceWritableKeyPath<Library, String>) -> Binding<String> {
        Binding(get: { library[keyPath: key] }, set: { id in
            guard !library.query.isEmpty, library[keyPath: key] != id else { return }
            library[keyPath: key] = id
            library.reload()
        })
    }

    private func menu(_ title: String, _ symbol: String, _ items: [FeedTab], _ value: Binding<String>) -> some View {
        let current = items.first { $0.id == value.wrappedValue } ?? items[0]
        let filtered = current.id != items[0].id
        return Menu {
            // Keep options directly in the native menu, without a second picker submenu.
            Picker(title, selection: value) {
                ForEach(items) { item in Text(item.title).tag(item.id) }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(verbatim: current.title)
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
            .foregroundStyle(filtered ? Color.bili : Color.primary)
            .padding(.horizontal, 10).frame(height: 30)
            .background(filtered ? Color.bili.opacity(0.12) : Color.secondary.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .pointerHighlight(in: Capsule()).accessibilityLabel(title).accessibilityValue(current.title)
        .help(title)
    }

    var body: some View {
        let order = selection(\.sort)
        HStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                FeedTabButtons(tabs: Self.orders, selected: library.sort) { order.wrappedValue = $0 }
                    .fixedSize()
                menu("排序", "arrow.up.arrow.down", Self.orders, order)
            }
            Spacer(minLength: 0)
            menu("分区", "square.grid.2x2", Self.zones, selection(\.category))
            menu("时长", "clock", Self.durations, selection(\.span))
            HeaderIcon(title: "重置搜索筛选", symbol: "arrow.counterclockwise") {
                library.sort = "totalrank"
                library.category = "0"
                library.span = "0"
                library.reload()
            }.disabled(library.sort == "totalrank" && library.category == "0" && library.span == "0")
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }
}

struct RankingHeader: View {
    @ObservedObject var library: Library

    private func choose(_ id: String) {
        guard id != library.category else { return }
        library.category = id
        library.reload()
    }

    var body: some View {
        HStack(spacing: 9) {
            FeedTabStrip(tabs: FeedTab.rankings, selected: library.category, action: choose)
            Divider().frame(height: 18)
            Menu {
                Picker("榜单", selection: Binding(get: { library.category }, set: choose)) {
                    ForEach(FeedTab.rankings) { tab in Text(tab.title).tag(tab.id) }
                }.pickerStyle(.inline)
            } label: {
                Image(systemName: "square.grid.2x2").frame(width: 28, height: 30)
            }.hoverMenus(.borderlessButton).fixedSize().menuIndicator(.hidden)
                .help("全部榜单").accessibilityLabel("全部榜单")
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }
}

struct SeasonHeader: View {
    @ObservedObject var library: Library
    let category: SeasonCategory

    private func choose(_ id: String) {
        guard id != category.order(library.sort) else { return }
        library.sort = id
        library.span = "0"
        library.reload()
    }

    var body: some View {
        let order = category.order(library.sort)
        let ascending = library.span == "1"
        HStack(spacing: 8) {
            FeedTabStrip(tabs: category.orders.map { FeedTab(id: $0, title: category.label($0)) },
                         selected: order, action: choose)
            HeaderIcon(title: ascending ? "升序 · 切换为降序" : "降序 · 切换为升序",
                       symbol: ascending ? "arrow.up" : "arrow.down") {
                library.span = ascending ? "0" : "1"
                library.reload()
            }.disabled(order == "4")
            Divider().frame(height: 18)
            Button {
                library.show(.catalogLink(.index, String(category.id)))
            } label: {
                Label("筛选", systemImage: "line.3.horizontal.decrease")
                    .padding(.horizontal, 11).frame(height: 30)
                    .background(.quaternary.opacity(0.55), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).pointerHighlight(in: Capsule()).fixedSize()
            .help("筛选" + category.section.rawValue)
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }
}

struct WeeklyHeader: View {
    @ObservedObject var library: Library
    private let picking = State(initialValue: false)

    private func choose(_ issue: WeeklyIssue) {
        picking.wrappedValue = false
        guard library.category != String(issue.id) else { return }
        library.category = String(issue.id)
        library.reload()
    }

    var body: some View {
        let issues = library.issues
        let index = issues.firstIndex { String($0.id) == library.category }
        let current = index.map { issues[$0] }
        HStack(spacing: 10) {
            Button { picking.wrappedValue = true } label: {
                HStack(spacing: 7) {
                    Image(systemName: "calendar")
                    Text(current?.number ?? "选择期数").fontWeight(.semibold).monospacedDigit()
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }.padding(.horizontal, 12).frame(height: 31)
                    .foregroundStyle(Color.bili).background(Color.bili.opacity(0.14), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).pointerHighlight(in: Capsule()).fixedSize()
            .help("选择期数").disabled(issues.isEmpty)
            .popover(isPresented: picking.projectedValue, arrowEdge: .bottom) {
                IssuePicker(issues: issues, selected: current?.id, choose: choose)
            }
            if let current {
                Text(verbatim: current.subject).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                    .help(current.subject)
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: current.period).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .fixedSize()
                    EmptyView()
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Button { if let latest = issues.first { choose(latest) } } label: {
                    Text("最新").padding(.horizontal, 9).frame(height: 30).contentShape(Capsule())
                }.buttonStyle(.plain)
                    .pointerHighlight(in: Capsule()).disabled(index == nil || index == 0).help("回到最新一期")
                HeaderIcon(title: "上一期", symbol: "chevron.left") {
                    if let index, index + 1 < issues.count { choose(issues[index + 1]) }
                }.disabled(index.map { $0 + 1 >= issues.count } ?? true)
                HeaderIcon(title: "下一期", symbol: "chevron.right") {
                    if let index, index > 0 { choose(issues[index - 1]) }
                }.disabled(index == nil || index == 0)
                Divider().frame(height: 18).padding(.horizontal, 4)
                HeaderIcon(title: "打开当期网页", symbol: "arrow.up.right.square") {
                    let query = current.map { "?num=\($0.id)" } ?? ""
                    library.show(.web("每周必看", URL(string: "https://www.bilibili.com/v/popular/weekly" + query)!))
                }
            }.fixedSize()
        }.padding(.horizontal, 17).padding(.vertical, 9)
    }
}

private struct IssuePicker: View {
    let issues: [WeeklyIssue]
    let selected: Int?
    let choose: (WeeklyIssue) -> Void
    private let search = State(initialValue: "")
    @FocusState private var focused: Bool

    var body: some View {
        let query = search.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = query.isEmpty ? issues : issues.filter { $0.matches(query) }
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索期号、日期或主题", text: search.projectedValue)
                    .textFieldStyle(.plain).focused($focused)
                    .onSubmit {
                        if let first = items.first(where: { String($0.id) == query }) ?? items.first { choose(first) }
                    }
                if !query.isEmpty {
                    Button("清除", systemImage: "xmark.circle.fill") { search.wrappedValue = ""; focused = true }
                        .labelStyle(.iconOnly).hoverButtons(.plain).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 10).frame(height: 30)
                .background(.quaternary.opacity(0.6), in: Capsule())
            if items.isEmpty {
                ContentUnavailableView("没有匹配的期数", systemImage: "calendar")
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(items) { issue in
                                let active = issue.id == selected
                                Button { choose(issue) } label: {
                                    HStack(spacing: 10) {
                                        Text(issue.number).monospacedDigit().foregroundStyle(active ? Color.bili : .secondary)
                                            .frame(width: 64, alignment: .leading)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(verbatim: issue.subject).lineLimit(1)
                                            Text(verbatim: issue.name).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                        if active { Image(systemName: "checkmark").foregroundStyle(Color.bili) }
                                    }.padding(.horizontal, 9).frame(height: 45)
                                        .background(active ? Color.bili.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
                                        .contentShape(.rect(cornerRadius: 8))
                                }.buttonStyle(.plain).pointerHighlight(in: RoundedRectangle(cornerRadius: 8))
                                    .accessibilityAddTraits(active ? .isSelected : [])
                            }
                        }
                    }.onChange(of: query, initial: true) { _, value in
                        if value.isEmpty, let selected { reader.scrollTo(selected, anchor: .center) }
                        else if let first = items.first { reader.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
        }.frame(width: 335, height: 340).padding(12).onAppear { focused = true }
    }
}
