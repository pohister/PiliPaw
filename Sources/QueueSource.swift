import Foundation

struct QueueSource: Codable {
    enum Kind: String, Codable { case later, favorites, collection }
    let kind: Kind
    let folder: Int?
    var order = "mtime"
    var category = "0"
    var keyword = ""
    var page: Int
    var seen: Set<String>
    var count: Int?
    var more = true

    mutating func next(_ api: BiliService) async throws -> [Video] {
        let index = page + 1
        let rows: [Video]
        switch kind {
        case .later, .favorites:
            let result = try await api.feed(kind == .later ? .later : .favorites, query: "", page: index,
                                            cursor: nil, folder: folder, order: order, category: category, keyword: keyword)
            rows = result.videos
            more = result.next != nil
        case .collection:
            guard let folder else { throw ClientError("缺少合集编号") }
            let data = try await api.request("/x/space/fav/season/list",
                ["season_id": String(folder), "pn": String(index), "ps": "20", "platform": "web"]).object("data")
            rows = data.items("medias").compactMap(Video.init)
            more = data["has_more"] as? Bool ?? (index * 20 < (count ?? 0))
        }
        try Task.checkCancellation()
        page = index
        return rows.filter { $0.queueable && seen.insert($0.id).inserted }
    }
}

struct SavedQueue: Codable {
    let pending: [Video]
    let played: [Video]
    let source: QueueSource?
    let owner: String?
}

struct SavedWindow: Codable {
    var video: Video
    var offline: Bool
    var frame: String?
    var mini: Bool?
    var collection: Bool?
    var ownsQueue: Bool?
}
