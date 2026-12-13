import SwiftUI

let zones = [
    "0": "全部分区", "1": "动画", "3": "音乐", "4": "游戏", "5": "娱乐", "11": "电视剧", "13": "番剧", "23": "电影", "36": "知识",
    "129": "舞蹈", "155": "时尚", "160": "生活", "181": "影视", "188": "科技", "211": "美食", "217": "动物圈", "223": "汽车",
    "234": "运动",
]

struct FeedControls: View {
    @ObservedObject var library: Library
    @StateObject var state = SheetState()
    var section: SectionID { library.section }
    func liveBinding<T>(_ key: ReferenceWritableKeyPath<Library, T>) -> Binding<T> {
        Binding(
            get: { library[keyPath: key] },
            set: {
                library[keyPath: key] = $0
                library.reload()
            })
    }
    var category: some View {
        Menu(zones[library.category] ?? "全部分区") {
            Picker("分区", selection: liveBinding(\.category)) {
                ForEach(zones.keys.sorted { Int($0)! < Int($1)! }, id: \.self) { id in Text(zones[id]!).tag(id) }
            }.pointerHighlight()
        }.fixedSize()
    }

    var body: some View {
        if !library.query.isEmpty {
            HStack {
                Picker("排序", selection: liveBinding(\.sort)) {
                    Text("综合").tag("totalrank")
                    Text("最多播放").tag("click")
                    Text("最新发布").tag("pubdate")
                    Text("最多收藏").tag("stow")
                }.pointerHighlight().pickerStyle(.segmented).labelsHidden().frame(maxWidth: 340)
                category
                Picker("时长", selection: liveBinding(\.span)) {
                    Text("全部时长").tag("0")
                    Text("10 分钟内").tag("1")
                    Text("10 至 30 分钟").tag("2")
                    Text("30 至 60 分钟").tag("3")
                    Text("60 分钟以上").tag("4")
                }.pointerHighlight().labelsHidden().frame(width: 120)
            }.padding(.vertical, 8)
        } else if section == .live {
            HStack {
                Picker(
                    "直播",
                    selection: Binding(
                        get: { library.category },
                        set: {
                            library.category = $0
                            library.span = "0"
                            library.reload()
                        })
                ) {
                    Text("推荐直播").tag("0")
                    if library.account != nil { Text("我关注的直播").tag("following") }
                    ForEach(library.areas) { parent in Text(parent.title).tag(parent.id) }
                }.pointerHighlight().frame(width: 180)
                if let parent = library.areas.first(where: { $0.id == library.category }) {
                    Picker("子分区", selection: liveBinding(\.span)) {
                        Text("全部").tag("0")
                        ForEach(parent.children) { area in Text(area.title).tag(String(area.id)) }
                    }.pointerHighlight().frame(maxWidth: 205)
                }
                if let error = state.error { Text(error).font(.caption).lineLimit(1).help(error) }
                Button("分区网页") {
                    let path =
                        Int(library.category).map {
                            $0 > 0 ? "p/eden/area-tags?parentAreaId=\($0)&areaId=\(library.span)" : "all"
                        } ?? "all"
                    library.show(.web("直播分区", URL(string: "https://live.bilibili.com/" + path)!))
                }
            }.padding(.vertical, 8).task {
                guard library.areas.isEmpty else { return }
                do { library.areas = try await BiliService.shared.liveAreas() } catch {
                    if !Task.isCancelled { state.error = error.localizedDescription }
                }
            }
        } else if [.series, .cartoon, .tv, .film, .documentary, .variety].contains(section) {
            Button("影视筛选", systemImage: "line.3.horizontal.decrease") { library.show(.catalog(.index)) }.padding(
                .vertical, 8)
        } else if section == .ranking {
            category.padding(.vertical, 8)
        } else if section == .weekly && !library.issues.isEmpty {
            Picker("期数", selection: liveBinding(\.category)) {
                ForEach(library.issues) { item in Text(item.title).tag(String(item.id)) }
            }.pointerHighlight().frame(maxWidth: 410).padding(.vertical, 8)
            if library.error != nil {
                Button("打开当期网页") {
                    library.show(
                        .web(
                            "每周必看", URL(string: "https://www.bilibili.com/v/popular/weekly?num=" + library.category)!)
                    )
                }.padding(.bottom, 8)
            }
        } else if [.favorites, .history, .later, .saved].contains(section)
            && (!section.needsAccount || library.account != nil)
        {
            HStack(spacing: 10) {
                if section == .history && library.account != nil {
                    historySource
                }
                if library.selecting {
                    Button("全选已加载") { library.selection = Set(library.items.map(\.id)) }
                    Text("已选 \(library.selection.count)").foregroundStyle(.secondary)
                    Spacer()
                    if section == .favorites || section == .later {
                        Button("复制或移动") {
                            let ids = library.items.filter { library.selection.contains($0.id) }.compactMap(\.aid)
                            if ids.count == library.selection.count {
                                library.show(.favorite(ids, section == .later ? nil : library.folder, later: section == .later))
                            } else {
                                library.flash("有不支持批量管理的条目")
                            }
                        }.disabled(library.selection.isEmpty)
                    }
                    Button("移除", role: .destructive) { library.requestRemoval(library.selection) }.disabled(
                        library.selection.isEmpty
                    )
                } else if section == .favorites {
                    favoritesBar
                } else {
                    if section == .saved { SmartFolderPicker(library: library) }
                    if section == .later { LaterFilters(library: library) }
                    if section == .history && library.cloudHistory {
                        Picker("类型", selection: liveBinding(\.category)) {
                            ForEach(HistoryKind.allCases) { Text($0.title).tag($0.rawValue) }
                        }.labelsHidden().fixedSize().pointerHighlight()
                        CloudHistoryControl(library: library).labelStyle(.iconOnly)
                    }
                    LocalSearchField("搜索" + section.rawValue, text: $library.filter, onExit: clearFilter)
                        .pointerHighlight().onSubmit(library.reload).frame(
                        maxWidth: 215)
                    if !library.filter.isEmpty {
                        Button("清除", systemImage: "xmark.circle.fill", action: clearFilter)
                            .labelStyle(.iconOnly).hoverButtons(.plain)
                    }
                    Spacer()
                    playlist
                }
                if library.selecting || section != .favorites {
                    Button(library.selecting ? "完成" : "管理", action: toggleSelection)
                        .disabled(!library.selecting && library.items.isEmpty)
                }
            }
            .frame(minHeight: section == .favorites ? 30 : nil)
            .padding(.horizontal, 22).padding(.vertical, 9)
            .confirmationDialog(
                "从「\(section.rawValue)」移除这 \(library.pendingRemoval.count) 条记录？",
                isPresented: Binding(get: { !library.pendingRemoval.isEmpty },
                                     set: { if !$0 { library.pendingRemoval.removeAll() } }),
                presenting: (ids: library.pendingRemoval, section: section, folder: library.folder, cloud: library.cloudHistory, uid: library.historyProfile?.mid)
            ) { request in
                Button("确认移除", role: .destructive) {
                    guard request.section == section, request.folder == library.folder,
                          request.cloud == library.cloudHistory, request.uid == library.historyProfile?.mid, library.query.isEmpty else { return }
                    library.removeSelected(request.ids)
                }
            }
        }
    }

    private var historySource: some View {
        HStack(spacing: 0) {
            historyButton(true)
            historyButton(false)
        }
        .background(.quaternary, in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .contain).accessibilityLabel("历史记录")
    }

    private func historyButton(_ cloud: Bool) -> some View {
        let selected = library.cloudHistory == cloud
        let role = cloud ? library.roles[.history]?.profile.name : nil
        let title = cloud ? "云端" + (role.map { " · " + $0 } ?? "") : "本机"
        return Button {
            guard !selected else { return }
            library.cloudHistory = cloud
            library.reload()
        } label: {
            Text(verbatim: title).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(selected ? Color.white : .primary)
                .padding(.horizontal, 6).frame(width: role == nil ? 55 : 98, height: 24)
                .background(selected ? Color.bili : .clear, in: .rect(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).pointerHighlight(in: RoundedRectangle(cornerRadius: 6))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(cloud ? "云端历史 · " + (library.historyProfile?.name ?? "") : "本机历史")
    }

    private func clearFilter() {
        guard !library.filter.isEmpty else { return }
        library.filter = ""
        library.reload()
    }

    private func toggleSelection() {
        library.selection.removeAll()
        library.selecting.toggle()
    }

    private var playlist: some View {
        Menu("播放列表", systemImage: "play.fill") {
            Button(section == .favorites || section == .later ? "顺序播放 · 自动续页" : "播放已加载内容") { library.playFeed(reversed: false) }
            Button("倒序播放") { library.playFeed(reversed: true) }
        }.fixedSize().disabled(library.items.isEmpty)
    }

    private var newFolder: some View {
        Button("新建收藏夹", systemImage: "folder.badge.plus") { library.show(.folder(nil)) }
    }

    @ViewBuilder private var favoritesBar: some View {
        if let folder = library.folders.first(where: { $0.id == library.folder }) {
            Menu {
                Picker("收藏夹", selection: liveBinding(\.folder)) {
                    ForEach(library.folders) { folder in
                        Text(verbatim: folder.title).tag(Optional(folder.id))
                    }
                }.pickerStyle(.inline)
            } label: {
                Label {
                    Text(verbatim: folder.title).lineLimit(1).truncationMode(.tail)
                } icon: {
                    Image(systemName: folder.privateFolder ? "folder.badge.lock" : "folder.fill")
                }
            }
            .font(.headline).hoverMenus(.borderlessButton)
            .frame(minWidth: 108, maxWidth: 245, alignment: .leading)
            .help("切换收藏夹 · " + folder.title)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                LocalSearchField("搜索此收藏夹", text: $library.filter, onExit: clearFilter)
                    .textFieldStyle(.plain).onSubmit(library.reload)
                if !library.filter.isEmpty {
                    Button("清除搜索", systemImage: "xmark.circle.fill", action: clearFilter)
                        .labelStyle(.iconOnly).hoverButtons(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).frame(minWidth: 126, maxWidth: 220, minHeight: 28)
            .background(.quaternary.opacity(0.55), in: .capsule)
            .pointerHighlight(in: Capsule())
            Picker("排序", selection: Binding(
                get: { library.sort == "totalrank" ? "mtime" : library.sort },
                set: { library.sort = $0; library.reload() }
            )) {
                Text("最近收藏").tag("mtime")
                Text("最多播放").tag("view")
                Text("最近投稿").tag("pubtime")
            }.labelsHidden().fixedSize().help("收藏排序").pointerHighlight()
            // A native ControlGroup merges the three triggers into one control
            // and drops their individual hover regions.
            HStack(spacing: 0) {
                playlist.menuIndicator(.hidden).help("播放列表").frame(width: 26, height: 24)
                    .pointerHighlight().disabled(library.items.isEmpty)
                Divider().frame(height: 13)
                Button(action: toggleSelection) {
                    Label("批量选择", systemImage: "checkmark.circle")
                        .frame(width: 26, height: 24).contentShape(Rectangle())
                }.hoverButtons(.plain).disabled(library.items.isEmpty).help("批量选择")
                Divider().frame(height: 13)
                Menu("更多操作", systemImage: "ellipsis") {
                    newFolder
                    Button("编辑收藏夹", systemImage: "pencil") { library.show(.folder(folder)) }
                    Divider()
                    Button("调整收藏夹顺序") { library.show(.reorder(nil)) }.disabled(library.folders.count < 2)
                    Button("调整视频顺序") { library.show(.reorder(folder.id)) }
                        .disabled(library.items.count < 2 || !library.filter.isEmpty
                            || !["mtime", "totalrank"].contains(library.sort) || library.items.contains { $0.aid == nil })
                }.menuIndicator(.hidden).help("管理收藏夹与视频顺序")
                    .frame(width: 26, height: 24).pointerHighlight()
            }.labelStyle(.iconOnly).buttonStyle(.automatic).menuStyle(.borderlessButton)
                .foregroundStyle(.primary).fixedSize().background(.quaternary, in: .rect(cornerRadius: 5))
        } else {
            if !library.loading { newFolder }
            Spacer()
        }
    }
}
