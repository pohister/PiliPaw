import SwiftUI
import CoreSpotlight
import UniformTypeIdentifiers

struct IndexedEntry: Equatable, Sendable {
    static let domain = "PiliPlusNative.Library"
    var id: String
    var title: String
    var detail: String
    var note = false

    func searchable() -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: note ? .text : .movie)
        attributes.title = title
        attributes.contentDescription = detail
        let item = CSSearchableItem(uniqueIdentifier: id, domainIdentifier: Self.domain, attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }
}

@MainActor final class LocalSearchIndex: ObservableObject {
    @Published private(set) var status = ""
    private var pending: Task<Void, Never>?
    private var revision = 0
    private let marker = "spotlightHasIndex"

    func refresh(_ library: Library) {
        revision += 1
        let work = revision
        let previous = pending
        // Serialize delete and add. A cancelled indexing request can still complete in the OS.
        previous?.cancel()
        pending = Task { [weak library] in
            await previous?.value
            guard !Task.isCancelled, let library else { return }
            let index = CSSearchableIndex.default()
            let d = UserDefaults.standard
            let enabled = d.bool(forKey: "spotlight") && !d.bool(forKey: "incognito")
            do {
                if enabled { try await Task.sleep(for: .milliseconds(350)) }
                if d.bool(forKey: marker) {
                    try await index.deleteSearchableItems(withDomainIdentifiers: [IndexedEntry.domain])
                    d.removeObject(forKey: marker)
                }
                try Task.checkCancellation()
                guard enabled && library.libraryReady else { status = ""; return }
                guard CSSearchableIndex.isIndexingAvailable() else { throw ClientError("系统未开放 Spotlight 索引") }
                let entries = try library.spotlightEntries()
                if !entries.isEmpty {
                    d.set(true, forKey: marker)
                    try await index.indexSearchableItems(entries.map { $0.searchable() })
                }
                if work == revision { status = "已提交 \(entries.count) 条本机记录，系统可能需要一些时间完成索引。" }
            } catch {
                if work == revision { status = "更新 Spotlight 失败 · " + error.localizedDescription }
            }
        }
    }
}

extension Library {
    func spotlightEntries() throws -> [IndexedEntry] {
        let scope = localSuffix + "|"
        var entries = bookmarks.map {
            IndexedEntry(id: scope + "b|" + $0.id, title: $0.title, detail: "书签 · " + $0.author)
        }
        entries += cache.items.map {
            IndexedEntry(id: scope + "d|" + $0.id, title: $0.video.title, detail: "离线 · " + $0.part + " · " + $0.video.author)
        }
        entries += try LocalNote.load(key: localKey("notes")).map {
            IndexedEntry(id: scope + "n|" + $0.id.uuidString, title: $0.video.title + " · " + clockText($0.position),
                         detail: "笔记 · " + $0.text, note: true)
        }
        return entries
    }
    func openIndexed(_ id: String) {
        let scope = localSuffix + "|"
        guard UserDefaults.standard.bool(forKey: "spotlight"), !UserDefaults.standard.bool(forKey: "incognito"),
              id.hasPrefix(scope) else { flash("当前资料库未启用此索引"); return }
        let key = id.dropFirst(scope.count)
        if key.hasPrefix("b|"), let video = bookmarks.first(where: { $0.id == key.dropFirst(2) }) {
            open(video)
        } else if key.hasPrefix("d|"), let item = cache.items.first(where: { $0.id == key.dropFirst(2) }) {
            openOffline(item)
        } else if key.hasPrefix("n|") {
            do {
                guard let note = try LocalNote.load(key: localKey("notes")).first(where: { $0.id.uuidString == key.dropFirst(2) })
                else { throw ClientError("本机笔记已移除") }
                openNote(note)
            } catch { flash(error.localizedDescription) }
        } else { flash("这条记录已移除或离线卷未连接") }
    }
    func openNote(_ note: LocalNote) {
        if let item = cache.items.first(where: { $0.video.id == note.video.id && $0.video.cid == note.video.cid }) {
            openOffline(item, at: note.position)
        } else {
            var video = note.video
            if let episode = video.requestedEpisode { video.id = "ep" + String(episode) }
            video.resume = note.position
            openWindow(video)
        }
    }
}

struct SpotlightMonitor: View {
    @ObservedObject var library: Library
    @ObservedObject var cache: OfflineCache
    @AppStorage("spotlight") private var enabled = false
    @AppStorage("incognito") private var hidden = false
    @AppStorage var notes: Data?
    init(library: Library) {
        self.library = library
        self.cache = library.cache
        _notes = AppStorage(library.localKey("notes"))
    }
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: [enabled, hidden, library.libraryReady], initial: true) { update() }
            .onChange(of: notes) { if enabled { update() } }
            .onReceive(cache.$items.dropFirst()) { _ in if enabled { update() } }
            .onReceive(library.$bookmarks.dropFirst()) { _ in if enabled { update() } }
            .onChange(of: [library.libraryReady, cache.indexing], initial: true) { resume() }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                library.pendingSpotlight = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
                resume()
            }
    }
    private func update() { library.localIndex.refresh(library) }
    private func resume() {
        if library.libraryReady, !cache.indexing, let key = library.pendingSpotlight {
            library.pendingSpotlight = nil
            library.openIndexed(key)
        }
    }
}
