import SwiftUI

enum SocialMention {
    // Match a plain nickname only outside email addresses and URL paths.
    // An annotated mention always uses the server's account ID instead.
    static let pattern = #"(?<![a-zA-Z0-9_./%+@-])[@＠][\p{L}\p{M}\p{N}_-]{1,32}(?![\p{L}\p{M}\p{N}_-]|\.[a-zA-Z])"#

    static func id(_ node: Object) -> Int {
        let mid = node.int("rid")
        if mid > 0 { return mid }
        if case .author(let uid) = SocialLink(node.text("jump_url")), uid > 0 { return uid }
        return 0
    }

    static func label(_ text: String) -> String {
        text.isEmpty || text.hasPrefix("@") || text.hasPrefix("＠") ? text : "@" + text
    }

    static func url(_ label: String, mid: Int) -> URL? {
        if mid > 0 { return URL(string: "https://space.bilibili.com/\(mid)") }
        let name = label.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        var search = URLComponents()
        search.scheme = "https"
        search.host = "search.bilibili.com"
        search.path = "/upuser"
        search.queryItems = [URLQueryItem(name: "keyword", value: name)]
        return search.url
    }

    // A known nickname can contain characters outside the plain-text
    // pattern. Prefer the full server spelling, including embedded spaces.
    static func resolve(_ word: String, in text: NSString, at start: Int, ids: [String: Int]) -> (String, URL?) {
        let name = String(word.dropFirst())
        let tail = NSRange(location: start + 1, length: text.length - start - 1)
        let matches = ids.keys.filter { candidate in
            guard candidate.hasPrefix(name),
                  text.range(of: candidate, options: [.anchored, .literal], range: tail).location != NSNotFound else { return false }
            let end = start + 1 + candidate.utf16.count
            return end == text.length || text.character(at: end) != 46 || !name.isEmpty
        }
        if let match = matches.max(by: { $0.count < $1.count }), let mid = ids[match] {
            let display = String(word.prefix(1)) + match
            return (display, url(display, mid: mid))
        }
        return (word, url(word, mid: 0))
    }
}

// A picker can outlive focus in the editor. Remember the actual selection,
// including the typed @, instead of appending the result to the end.
struct MentionInsertion {
    private let original: String
    private let range: Range<String.Index>

    init(_ text: String, selection: TextSelection? = nil) {
        original = text
        let indices: Range<String.Index>
        if case .selection(let selected) = selection?.indices { indices = selected }
        else { indices = text.endIndex..<text.endIndex }
        if indices.isEmpty, indices.lowerBound > text.startIndex,
           ["@", "＠"].contains(text[text.index(before: indices.lowerBound)]) {
            range = text.index(before: indices.lowerBound)..<indices.lowerBound
        } else {
            range = indices
        }
    }

    @MainActor static func typed(from old: String, to text: String) -> Self? {
        guard text.utf16.count == old.utf16.count + 1, text.contains("@") || text.contains("＠"),
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return nil }
        let prefix = text.commonPrefix(with: old, options: .literal)
        let index = text.index(text.startIndex, offsetBy: prefix.count)
        guard index < text.endIndex, text[index] == "@" || text[index] == "＠",
              text[text.index(after: index)...] == old.dropFirst(prefix.count) else { return nil }
        if let previous = prefix.last, previous.isASCII,
           previous.isLetter || previous.isNumber || "_./%+@-".contains(previous) { return nil }
        return Self(text, selection: TextSelection(range: index..<text.index(after: index)))
    }

    func split(_ text: String) throws -> (prefix: String, suffix: String) {
        guard original == text else { throw ClientError("正文已变化，请在新位置重新提及") }
        let rest = original[range.upperBound...]
        return (String(original[..<range.lowerBound]), (rest.first?.isWhitespace == true ? "" : " ") + rest)
    }
}
