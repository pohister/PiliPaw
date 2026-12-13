import SwiftUI
import WebKit

// Some originals have a separate creator editor. Only use identities from
// the owner's verified detail. Never accept a destination from an imported patch.
enum DynamicOriginalRoute: Equatable {
    case column(Int)
    case opus(String)
    case dynamic(String)

    static func columnID(post: Post, source: Object, expanded: Object?) throws -> Int? {
        // fallback.id is polymorphic. Only the article variant (type 2)
        // carries a CV number. A dynamic ID must never open the CV editor.
        let fallback = expanded?.object("fallback") ?? [:]
        let article = source.text("type") == "DYNAMIC_TYPE_ARTICLE"
        if !fallback.isEmpty {
            let id = fallback.int("id")
            guard post.hasOpus, fallback.int("type") == 2, id > 0,
                post.articleID == 0 || post.articleID == id
            else { throw ClientError("无法核实专栏编号，已停止载入原稿") }
            return id
        }
        return article && post.articleID > 0 ? post.articleID : nil
    }

    init?(post: Post, source: Object, columnID: Int?) {
        guard post.mid > 0, UInt64(post.id) ?? 0 > 0 else { return nil }
        let article = source.text("type") == "DYNAMIC_TYPE_ARTICLE"
        if let columnID, columnID > 0 {
            self = .column(columnID)
        } else if post.hasOpus || article {
            self = .opus(post.id)
        } else if post.editable {
            self = .dynamic(post.id)
        } else {
            return nil
        }
    }

    var url: URL {
        switch self {
        case .column(let id): URL(string: "https://member.bilibili.com/platform/upload/text/new-edit?aid=\(id)")!
        case .opus(let id): URL(string: "https://www.bilibili.com/opus/\(id)")!
        case .dynamic(let id): URL(string: "https://t.bilibili.com/\(id)")!
        }
    }
    var guidance: String {
        switch self {
        case .column: "在创作中心核对稿件与排版，修改后在站内提交。"
        case .dynamic, .opus: "从原文的「更多」菜单选择「编辑」。能否修改取决于站点是否提供该操作。"
        }
    }

    /// Only replace an exact user selection on this original. A single
    /// text node keeps adjacent media, formatting and mentions outside the edit.
    @MainActor func apply(_ change: SocialLayoutDraft.Change, to editor: WKWebView) async throws {
        let script = """
            const expected = new URL(original);
            const current = new URL(location.href);
            if (current.origin !== expected.origin || current.pathname !== expected.pathname ||
                current.searchParams.get('aid') !== expected.searchParams.get('aid')) return 'route';
            const input = document.activeElement;
            if (!input || !input.getClientRects().length) return 'field';
            const plain = input instanceof HTMLTextAreaElement || (input instanceof HTMLInputElement && input.type === 'text');
            let start;
            if (plain) {
                if (input.disabled || input.readOnly || input.value.slice(input.selectionStart, input.selectionEnd) !== before)
                    return 'selection';
                start = input.selectionStart;
            } else {
                const selection = getSelection();
                if (!input.isContentEditable || !selection || selection.rangeCount !== 1) return 'field';
                const range = selection.getRangeAt(0);
                if (!input.contains(range.startContainer) || range.startContainer !== range.endContainer ||
                    (!range.collapsed && range.startContainer.nodeType !== Node.TEXT_NODE) ||
                    range.toString() !== before) return 'selection';
                const prefix = range.cloneRange();
                prefix.selectNodeContents(input);
                prefix.setEnd(range.startContainer, range.startOffset);
                start = prefix.toString().length;
            }
            const text = () => plain ? input.value : input.textContent;
            const expectedText = text().slice(0, start) + after + text().slice(start + before.length);
            // WebKit can turn a literal apostrophe into a smart quote.
            const spelling = input.getAttribute('spellcheck');
            try {
                input.spellcheck = false;
                if (!document.execCommand(after === '' ? 'delete' : 'insertText', false, after)) return 'field';
            } finally {
                if (spelling === null) input.removeAttribute('spellcheck');
                else input.setAttribute('spellcheck', spelling);
            }
            return text() === expectedText ? 'ok' : 'review';
            """
        let result = try await editor.callAsyncJavaScript(
            script, arguments: ["original": url.absoluteString, "before": change.old, "after": change.new],
            in: nil, contentWorld: .defaultClient)
        switch result as? String {
        case "ok": return
        case "route": throw ClientError("当前页面与原稿地址不同，请返回对应稿件或手动复制文字。")
        case "selection": throw ClientError("请在站内编辑器选中这一处的完整原文，保留相邻图片和格式。")
        case "review": throw ClientError("站内编辑器调整了文字或分段，请先核对结果，必要时按 ⌘Z 撤销。")
        default: throw ClientError("请先进入站内编辑状态并定位文字。不支持直接填入时可手动复制。")
        }
    }
}

extension SocialLayoutDraft {
    struct Change: Identifiable {
        let id: Int
        let name: String
        let old: String
        let new: String
    }

    var changes: [Change] {
        var result = [Change]()
        if originalTitle != title {
            result.append(Change(id: -1, name: "标题", old: originalTitle, new: title))
        }
        for (index, range) in ranges.enumerated() {
            for field in range {
                guard let value = edits[field], value != fields[field] else { continue }
                let label = index == ranges.count - 1 ? "追加内容" : "第 \(index + 1) 段"
                result.append(Change(id: field, name: label, old: fields[field], new: value))
            }
        }
        return result
    }

    func readback(_ fresh: Self) throws -> String {
        guard owner == fresh.owner, id == fresh.id, route == fresh.route else {
            throw ClientError("账号或原文标识已变化，无法核对")
        }
        if fresh.signature == signature { return "暂未读到原文更新，内容也可能正在审核。" }
        guard hasChanges else { return "已读取更新后的原文。" }
        let revised = fields.indices.map { edits[$0] ?? fields[$0] }
        if fresh.originalTitle == title && fresh.fields == revised {
            return "回读的标题与可编辑文字和修改稿一致。图片与排版请在原文核对。"
        }
        return "原文已更新，文字或分段与修改稿不同，请核对。"
    }
}

@MainActor private final class DynamicRevisionState: ObservableObject {
    @Published var result: String?
    @Published var issue: String?
    @Published var checking = false
    @Published var applying = false
    @Published var copied: Int?
}

// The site handles editing and submission of structures the flat dynamic
// API cannot express. Keep each change visible without flattening the article.
struct DynamicRevisionView: View {
    @ObservedObject var library: Library
    let draft: SocialLayoutDraft
    let route: DynamicOriginalRoute
    let refreshed: () -> Void
    @StateObject private var session = SiteSession()
    @StateObject private var model = DynamicRevisionState()
    @Environment(\.closePanel) private var closePanel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("返回") { session.browser?.goBack() }.keyboardShortcut(.cancelAction).disabled(!session.back)
                Button("刷新") { session.browser?.reload() }
                Text((session.current ?? route.url).host ?? "").foregroundStyle(.secondary)
                Spacer()
                Button("回读原文", action: check).disabled(model.checking || model.applying)
                Button("关闭") { closePanel() }.disabled(model.applying || model.checking)
            }
            Text(route.guidance).font(.callout)
            if let error = model.issue ?? session.error { Text(error).foregroundStyle(.red) }
            if let result = model.result { Text(result).foregroundStyle(.secondary) }
            HStack(spacing: 12) {
                if !draft.changes.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            Text("对照修改稿").font(.headline)
                            Text("在右侧编辑器中选中对应原文，再点替换。新增文字请先定位光标。提交前请核对排版。").foregroundStyle(.secondary)
                            ForEach(draft.changes) { edit in
                                Divider()
                                Text(edit.name).font(.headline)
                                if !edit.old.isEmpty { Text(edit.old).foregroundStyle(.secondary) }
                                if edit.new.isEmpty {
                                    Text("删除这段文字")
                                } else {
                                    Text(edit.new)
                                    Button(model.copied == edit.id ? "已复制" : "复制修改后文字") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(edit.new, forType: .string)
                                        model.copied = edit.id
                                    }
                                }
                                Button(edit.new.isEmpty ? "删除选中文字" : edit.old.isEmpty ? "插入到光标处" : "替换选中文字") {
                                    apply(edit)
                                }.disabled(model.applying || model.checking)
                            }
                        }.textSelection(.enabled)
                    }.frame(width: 215)
                    Divider()
                }
                EmbeddedSite(store: library.webStore, url: route.url, session: session)
            }
        }
        .padding(14)
        .frame(idealWidth: 1180, idealHeight: 780)
        .panelCloseDisabled(model.applying || model.checking)
        .onChange(of: library.account?.mid) { _, _ in closePanel() }
    }

    private func apply(_ change: SocialLayoutDraft.Change) {
        guard library.account?.mid == draft.owner, let browser = session.browser, !model.applying else { return }
        model.applying = true
        model.result = nil
        model.issue = nil
        Task {
            defer { model.applying = false }
            do {
                guard library.account?.mid == draft.owner else { throw ClientError("账号已切换") }
                try await route.apply(change, to: browser)
                model.result = "\(change.name)已填入站内编辑器，请核对后在站内提交。"
            } catch { model.issue = error.localizedDescription }
        }
    }

    private func check() {
        guard !model.checking, library.account?.mid == draft.owner else { return }
        model.issue = nil
        model.result = nil
        model.checking = true
        Task {
            defer { model.checking = false }
            do {
                let plan = try await BiliService.shared.revisionPlan(draft.id, owner: draft.owner, asCopy: true)
                guard library.account?.mid == draft.owner, case .local(let current) = plan else {
                    throw ClientError("当前账号或原文已变化")
                }
                model.result = try draft.readback(current)
                if draft.signature != current.signature { refreshed() }
            } catch { model.issue = error.localizedDescription }
        }
    }
}
