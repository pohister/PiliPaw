import SwiftUI

struct Shelf: Identifiable {
    let number: Int
    let season: Bool
    let title: String
    let count: Int
    var id: String { (season ? "season:" : "folder:") + String(number) }

    init?(_ row: Object, collected: Bool) {
        let type = row.int("type")
        guard row.int("id") > 0, !collected || type == 11 || type == 21 else { return nil }
        number = row.int("id")
        season = collected && type == 21
        title = row.text("title")
        count = row.int("media_count")
    }
}

@MainActor final class Shelves: ObservableObject {
    @Published var entries = [Shelf]()
    @Published var selected: Shelf?
    @Published var videos = [Video]()
    @Published var expandedPage = 0
    @Published var page = 0
    @Published var more = false
    @Published var moreVideos = false
    @Published var term = ""
    @Published var busy = false
    @Published var error: String?
    @Published var confirm = false
    private(set) var retryRefresh = false
    let api = BiliService.shared
    func load(mid: Int, collected: Bool, refresh: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            if let current = selected {
                let page = refresh ? 1 : expandedPage + 1
                let path = current.season ? "/x/space/fav/season/list" : "/x/v3/fav/resource/list"
                let data = try await api.request(
                    path,
                    [
                        current.season ? "season_id" : "media_id": String(current.number),
                        "pn": String(page), "ps": "20", "platform": "web",
                    ]
                ).object("data")
                try Task.checkCancellation()
                var ids = refresh ? Set<String>() : Set(videos.map(\.id))
                let rows = data.items("medias").compactMap(Video.init).filter { ids.insert($0.id).inserted }
                if refresh { videos = rows } else { videos += rows }
                expandedPage = page
                moreVideos = data["has_more"] as? Bool ?? (page * 20 < current.count)
            } else {
                let path = "/x/v3/fav/folder/" + (collected ? "collected" : "created") + "/list"
                let number = refresh ? 1 : page + 1
                let data = try await api.request(
                    path, ["up_mid": String(mid), "pn": String(number), "ps": "20", "platform": "web"]
                ).object("data")
                try Task.checkCancellation()
                var ids = refresh ? Set<String>() : Set(entries.map(\.id))
                let rows = data.items("list").compactMap { Shelf($0, collected: collected) }.filter {
                    ids.insert($0.id).inserted
                }
                if refresh { entries = rows } else { entries += rows }
                page = number
                more = !rows.isEmpty && data["has_more"] as? Bool == true
            }
        } catch {
            if !Task.isCancelled {
                retryRefresh = refresh
                self.error = error.localizedDescription
            }
        }
    }
    func select(_ value: Shelf?) {
        selected = value
        videos = []
        expandedPage = 0
        moreVideos = false
        term = ""
        error = nil
    }
}
struct ShelvesView: View {
    @ObservedObject var library: Library
    let mid: Int
    let collected: Bool
    @StateObject var model = Shelves()
    private var pageID: String { "\(mid)-\(collected)-\(model.selected?.id ?? "folders")" }
    func load() {
        let retry = model.error != nil && model.retryRefresh
        Task { await model.load(mid: mid, collected: collected, refresh: retry) }
    }
    var body: some View {
        VStack {
            if let current = model.selected {
                HStack {
                    Button("返回") { model.select(nil) }.keyboardShortcut(.cancelAction).disabled(model.busy)
                    Text(current.title).font(.headline).lineLimit(1)
                    Spacer()
                    if collected {
                        Button("取消订阅", role: .destructive) { model.confirm = true }
                            .confirmationDialog("取消订阅「\(current.title)」？", isPresented: $model.confirm) {
                                Button("取消订阅", role: .destructive) {
                                    library.perform(.uncollect(current.number, current.season), "已取消订阅") {
                                        model.entries.removeAll { $0.id == current.id }
                                        model.select(nil)
                                    }
                                }
                            }.disabled(model.busy)
                    } else if library.account?.mid != mid {
                        Button("订阅收藏夹") { library.perform(.collectFolder(current.number), "已订阅收藏夹") }
                    }
                    Menu("播放") {
                        Button("顺序播放 · 自动续页") {
                            library.playShelf(current, videos: model.videos, page: model.expandedPage, more: model.moreVideos, reversed: false)
                        }
                        Button("倒序播放") {
                            library.playShelf(current, videos: model.videos, page: model.expandedPage, more: model.moreVideos, reversed: true)
                        }
                    }.fixedSize().disabled(model.videos.isEmpty)
                }
            }
            HStack {
                TextField("筛选已加载的内容", text: $model.term).localSearchTarget().pointerHighlight()
                if model.busy { ProgressView().controlSize(.small) }
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            List {
                if model.selected != nil {
                    ForEach(
                        model.videos.filter {
                            model.term.isEmpty || $0.title.localizedCaseInsensitiveContains(model.term)
                        }
                    ) { video in
                        Button {
                            library.open(video)
                        } label: {
                            HStack {
                                Cover(url: video.cover, width: 256).frame(width: 96, height: 54).clipShape(
                                    .rect(cornerRadius: 8)).pointerHighlight()
                                Text(video.title).lineLimit(2)
                                Spacer()
                                Text(video.author).foregroundStyle(.secondary).lineLimit(1)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } else {
                    ForEach(
                        model.entries.filter {
                            model.term.isEmpty || $0.title.localizedCaseInsensitiveContains(model.term)
                        }
                    ) { shelf in
                        Button {
                            model.select(shelf)
                            load()
                        } label: {
                            HStack {
                                Image(systemName: shelf.season ? "rectangle.stack" : "folder")
                                Text(shelf.title)
                                Spacer()
                                Text("\(shelf.count) 项").foregroundStyle(.secondary)
                            }.padding(.vertical, 6).contentShape(Rectangle())
                        }.hoverButtons(.plain).disabled(model.busy)
                    }
                }
            }.automaticPaging(
                id: pageID,
                more: model.selected == nil ? model.more : model.moreVideos, busy: model.busy, error: model.error
            ) { load() }
            .pullToRefresh(id: pageID, enabled: !model.busy && !model.confirm) {
                Task { await model.load(mid: mid, collected: collected, refresh: true) }
            }
            if model.error != nil {
                Button("重试", action: load).disabled(model.busy)
            } else if !model.busy && (model.selected == nil ? model.entries.isEmpty : model.videos.isEmpty) {
                Text("暂无可见内容").foregroundStyle(.secondary)
            }
        }.padding().task { await model.load(mid: mid, collected: collected) }
    }
}

struct OrderItem: Identifiable {
    let id: Int
    let title: String
}
@MainActor final class ManualOrder: ObservableObject {
    @Published var rows = [OrderItem]()
    @Published var changes = [String]()
    func move(_ index: Int, to destination: Int) {
        let entry = rows.remove(at: index)
        rows.insert(entry, at: destination)
        let previous = destination == 0 ? "0:0" : "\(rows[destination-1].id):2"
        changes.append(previous + ":\(entry.id):2")
    }
}
struct OrderEditor: View {
    @Environment(\.closePanel) private var closePanel
    @ObservedObject var library: Library
    let folder: Int?
    @StateObject var order = ManualOrder()
    @StateObject var state = SheetState()
    var body: some View {
        VStack {
            if folder != nil { Text("可调整已加载视频的顺序，保存后同步到收藏夹。").foregroundStyle(.secondary) }
            if let error = state.error { Text(error).foregroundStyle(.red) }
            List {
                ForEach(Array(order.rows.enumerated()), id: \.element.id) { index, row in
                    HStack {
                        Text(row.title).lineLimit(1)
                        Spacer()
                        Button("置顶") { order.move(index, to: 0) }.disabled(index == 0)
                        Button("上移", systemImage: "chevron.up") { order.move(index, to: index - 1) }.labelStyle(
                            .iconOnly
                        ).disabled(index == 0)
                        Button("下移", systemImage: "chevron.down") { order.move(index, to: index + 1) }.labelStyle(
                            .iconOnly
                        ).disabled(index + 1 == order.rows.count)
                    }.hoverButtons(.borderless).padding(.vertical, 4)
                }
            }
            Button("保存排序") {
                guard let user = library.account?.mid else { return }
                let change =
                    folder.map { Interaction.orderItems($0, order.changes) } ?? .orderFolders(order.rows.map(\.id))
                state.run {
                    try await BiliService.shared.submit(change, user: user)
                    if user == library.account?.mid {
                        closePanel()
                        library.reloadAfterChange()
                        library.flash("排序已保存")
                    }
                }
            }.hoverButtons(.borderedProminent).disabled(order.changes.isEmpty)
        }.padding().disabled(state.busy).onAppear {
            if folder != nil {
                order.rows = library.items.compactMap { video in
                    video.aid.map { OrderItem(id: $0, title: video.title) }
                }
            } else {
                order.rows = library.folders.map { OrderItem(id: $0.id, title: $0.title) }
            }
        }
    }
}
