import SwiftUI

struct ReplyFilter: DynamicProperty {
    @AppStorage("regex.banWordForReply") var regex = false
    @AppStorage("banWordForReply") var words = ""
    @AppStorage("blockReplyAtCount") var count = 0
    @AppStorage("blockAtOnlyReply") var mentionsOnly = false
    @AppStorage("antiGoodsReply") var shopping = false
    @AppStorage("filterIntro") var duplicate = false
    func apply(_ rows: [Comment], intro: String = "") -> [Comment] {
        guard !rows.isEmpty, !words.isEmpty || count > 0 || mentionsOnly || shopping || (duplicate && !intro.isEmpty)
        else { return rows }
        let trimmedIntro = duplicate ? intro.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let pattern = regex && !words.isEmpty ? FilterPattern(words) : nil
        let filters = words.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter
        { !$0.isEmpty }
        return rows.filter { row in
            if count > 0 && row.mentions.count >= count { return false }
            if mentionsOnly && row.pictures.isEmpty && !row.mentions.isEmpty {
                let rest = row.mentions.sorted { $0.count > $1.count }.reduce(row.text) {
                    $0.replacingOccurrences(of: "@" + $1, with: "")
                }
                if rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            }
            if shopping && row.product { return false }
            if duplicate && !intro.isEmpty
                && row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    == trimmedIntro
            {
                return false
            }
            if let pattern { return !pattern.matches(row.text) }
            return !filters.contains { row.text.localizedCaseInsensitiveContains($0) }
        }
    }
}

struct ReplyPreferences: View {
    static let defaultLineLimit = 6
    @AppStorage("showVideoReply") var video = true
    @AppStorage("showBangumiReply") var pgc = true
    @AppStorage("defaultShowComment") var initial = false
    @AppStorage("replyLengthLimit") var length = ReplyPreferences.defaultLineLimit
    var filter = ReplyFilter()
    var body: some View {
        Section("评论区") {
            Toggle("普通视频显示评论", isOn: $video).id("comments")
            Toggle("番剧和影视显示评论", isOn: $pgc)
            Toggle("默认打开评论区", isOn: $initial)
            Stepper(length > 0 ? "评论超过 \(length) 行时折叠" : "评论不折叠", value: $length, in: 0...100).pointerHighlight()
        }
        Section("过滤评论") {
            Toggle("屏蔽带货评论", isOn: filter.$shopping).id("suppress")
            Toggle("屏蔽复制视频简介的评论", isOn: filter.$duplicate)
            Toggle("屏蔽只包含提及的评论", isOn: filter.$mentionsOnly)
            Stepper(filter.count > 0 ? "提及至少 \(filter.count) 人时屏蔽" : "不限制提及人数", value: filter.$count, in: 0...100).pointerHighlight()
            TextField("关键词，每行一个", text: filter.$words, axis: .vertical).pointerHighlight().lineLimit(2...6)
            PatternControl(title: "评论", value: filter.words, enabled: filter.$regex)
        }
    }
}

struct ReplyBody: View {
    let library: Library
    let entry: Comment
    var timeline: CommentTimeline?
    var limit = ReplyPreferences.defaultLineLimit
    let open: () -> Void
    var body: some View {
        if limit > 0 {
            ExpandableMessage(limit: limit, message: messageButton).id(limit)
        } else {
            messageButton
        }
    }

    // The complete original stays selectable in the new window. A selectable
    // Text here would consume the mouse-down intended for opening that window.
    private var messageButton: some View {
        Button(action: open) {
            CommentText(library: library, entry: entry, timeline: timeline,
                        probeLimit: limit > 0 && entry.text.contains(where: \.isNewline) ? limit : nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(ReplyTextStyle()).multilineTextAlignment(.leading)
    }
}

private struct ExpandableMessage<Message: View>: View {
    let limit: Int
    let message: Message
    // Keep disclosure local to this row. The list observes the user's limit
    // once, so mounting each reply needs neither a defaults nor a Combine subscription.
    private var expanded = State(initialValue: false)
    private var overLimit = State(initialValue: false)
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            message.lineLimit(expanded.wrappedValue ? nil : limit)
                .onPreferenceChange(Text.LayoutKey.self) { layouts in
                    let overflow = layouts.contains { $0.layout.isTruncated || $0.layout.count > limit }
                    if overLimit.wrappedValue != overflow { overLimit.wrappedValue = overflow }
                }
            if overLimit.wrappedValue {
                Button { expanded.wrappedValue.toggle() } label: {
                    Text(expanded.wrappedValue ? "收起" : "显示更多")
                        .font(.caption).foregroundStyle(Color(nsColor: .linkColor))
                        .padding(.horizontal, 5).frame(height: 17).contentShape(Rectangle())
                }.hoverButtons(.plain).padding(.leading, -5)
            }
        }
    }
}
