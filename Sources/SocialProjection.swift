import SwiftUI

// Rebuild only for a new page, a mutation, or a change in search terms.
// SwiftUI body evaluations (scrolling, progress, typing chat text) do no scanning.
struct SocialProjectionKey: Equatable {
    var version: Int
    var words = ""
    var search = ""
    var regex = false
    var hideGoods = false
    var unread = false
    var hideImages = false
    var chatOwner: Int?
    var empty: Bool { words.isEmpty && search.isEmpty && !hideGoods && !unread && chatOwner == nil }
}

struct SocialMatcher {
    let key: SocialProjectionKey
    let words: [String]
    let pattern: FilterPattern?
    init(_ key: SocialProjectionKey) {
        self.key = key
        words =
            key.regex
            ? []
            : key.words.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter {
                !$0.isEmpty
            }
        pattern = key.regex && !key.words.isEmpty ? FilterPattern(key.words) : nil
    }
    func hidden(_ text: String) -> Bool {
        if let pattern { return pattern.matches(text) }
        return words.contains { text.localizedCaseInsensitiveContains($0) }
    }
    func contains(_ name: String, _ detail: String) -> Bool {
        key.search.isEmpty || name.localizedCaseInsensitiveContains(key.search)
            || detail.localizedCaseInsensitiveContains(key.search)
    }
}

protocol SocialFilterable: SendableMetatype {
    func passes(_ filter: SocialMatcher) -> Bool
}
extension Post: SocialFilterable {
    func passes(_ filter: SocialMatcher) -> Bool {
        !(filter.key.hideGoods && metadata.goods) && !filter.hidden(metadata.matchText)
            && filter.contains(name, metadata.matchText)
    }
}
extension CommunityRow: SocialFilterable {
    func passes(_ filter: SocialMatcher) -> Bool {
        (!filter.key.unread || unread > 0) && !filter.hidden(detail) && filter.contains(title, detail)
    }
}
extension ChatLine: SocialFilterable {
    func passes(_ filter: SocialMatcher) -> Bool {
        if type == 5 || (type == 8 && !target.isEmpty) { return false }
        if withdrawn || sender == filter.key.chatOwner { return true }
        if filter.key.hideImages
            && ([2, 6].contains(type) || card?.images.isEmpty == false
                || card?.actions.contains(where: { !$0.cover.isEmpty }) == true)
        {
            return false
        }
        return !filter.hidden(content)
    }
}

@MainActor final class SocialProjection<Row: SocialFilterable>: ObservableObject {
    @Published private var result: (key: SocialProjectionKey, rows: [Row])?
    func visible(_ data: [Row], _ key: SocialProjectionKey) -> [Row] {
        if key.empty { return data }
        guard let result, result.key.words == key.words, result.key.hideImages == key.hideImages,
            result.key.hideGoods == key.hideGoods, result.key.regex == key.regex,
            result.key.chatOwner == key.chatOwner, !data.isEmpty
        else { return [] }
        return result.rows
    }
    func ready(_ key: SocialProjectionKey) -> Bool { key.empty || key == result?.key }
    func refresh(_ data: [Row], _ key: SocialProjectionKey) async {
        if key.empty {
            if result != nil { result = nil }
            return
        }
        guard key != result?.key else { return }
        do {
            if let result, result.key.version == key.version, result.key.search != key.search {
                try await Task.sleep(for: .milliseconds(100))
            }
            let filtered = try await Self.project(data, key)
            try Task.checkCancellation()
            result = (key, filtered)
        } catch is CancellationError { return } catch { assertionFailure(error.localizedDescription) }
    }
    nonisolated static func project(_ rows: [Row], _ key: SocialProjectionKey) async throws -> [Row] {
        let filter = SocialMatcher(key)
        var visible = [Row]()
        visible.reserveCapacity(rows.count)
        for row in rows {
            try Task.checkCancellation()
            if row.passes(filter) { visible.append(row) }
        }
        return visible
    }
}

enum SocialDecode {
    static func posts(_ data: [Object]) async throws -> [Post] {
        try data.compactMap { row in
            try Task.checkCancellation()
            return Post(row)
        }
    }
    static func messages(_ current: [ChatLine], _ data: [Object]) async throws -> [ChatLine] {
        try Task.checkCancellation()
        return ChatLine.merge(current, data)
    }
}
