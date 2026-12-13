import Foundation

/// Convert only the document structure and inline formatting. No scripts, remote
/// stylesheets, subframes or HTML rendering engine are involved.
struct ArticleHTML {
    struct Context {
        var span = ArticleRun(value: "")
        var align = 0
        var quote = false
        var indent = 0
        var heading = false
    }
    var body = [ArticlePart]()
    private var line = [ArticleRun]()
    private var prefix = ""
    init(_ input: String) throws {
        let html = "<html><head><meta charset=\"UTF-8\"></head><body>" + input + "</body></html>"
        let document = try XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement() else { throw ClientError("无法解析旧版专栏") }
        visit(root, Context(), depth: 0)
        flush(Context())
    }
    private mutating func flush(_ context: Context) {
        if !line.isEmpty {
            let last = line.count - 1
            line[last].value = line[last].value.trimmingCharacters(in: .newlines)
        }
        if line.contains(where: { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            body.append(
                ArticleLine(
                    runs: line, heading: context.heading, quote: context.quote,
                    alignment: context.align, depth: context.indent, prefix: prefix
                ).part)
            prefix = ""
        }
        line = []
    }
    private mutating func visit(_ node: XMLNode, _ parent: Context, depth: Int) {
        guard depth < 64 else { return }
        if node.kind == .text {
            guard let text = node.stringValue, !text.isEmpty else { return }
            var run = parent.span
            run.value = text
            line.append(run)
            return
        }
        guard let element = node as? XMLElement, let tag = node.name?.lowercased() else { return }
        func attr(_ name: String) -> String { element.attribute(forName: name)?.stringValue ?? "" }
        var ctx = parent
        let heading = ["h1", "h2", "h3", "h4", "h5", "h6"].contains(tag)
        let block =
            heading
            || ["div", "p", "section", "blockquote", "ul", "ol", "li", "figure", "figcaption", "pre", "table"]
                .contains(tag)
        if block { flush(parent) }
        if heading { ctx.heading = true }
        switch tag {
        case "head", "script", "iframe", "style", "object", "embed", "noscript": return
        case "hr":
            flush(parent)
            body.append(.divider)
            return
        case "br":
            line.append(ArticleRun(value: "\n"))
            return
        case "blockquote": ctx.quote = true
        case "ul", "ol": ctx.indent += 1
        case "li":
            if element.parent?.name == "ol" {
                let children = element.parent?.children?.prefix(element.index).filter { $0.name == "li" }.count ?? 0
                prefix = "\(children+1)."
            } else {
                prefix = "•"
            }
        case "strong", "b": ctx.span.bold = true
        case "em", "i": ctx.span.italic = true
        case "del", "s", "strike": ctx.span.struck = true
        case "u": ctx.span.underline = true
        case "a": ctx.span.link = ArticleRun.url(attr("href"))
        case "code": ctx.span.mono = true
        case "pre":
            body.append(.code(element.stringValue ?? ""))
            return
        case "img":
            flush(parent)
            let classes = attr("class").split(separator: " ")
            let media = attr("data-src").isEmpty ? attr("src") : attr("data-src")
            if let kind = classes.first(where: { $0.hasSuffix("-card") }), !attr("data-id").isEmpty {
                let entry: Object = ["id": attr("data-id"), "alt": attr("alt"), "url": media]
                body.append(.reference(ArticleReference(String(kind), entry)))
            } else if classes.contains("latex"), !attr("alt").isEmpty {
                let formula = attr("alt").removingPercentEncoding ?? attr("alt")
                body.append(
                    .styled(ArticleLine(runs: [ArticleRun(value: formula, mono: true, media: .formula(formula))])))
            } else if let bv = Video.identifier(in: attr("data-bvid")) {
                body.append(.clip(bv, attr("alt").isEmpty ? bv : attr("alt")))
            } else if let url = [attr("data-src"), attr("src")].compactMap(BiliService.catalogImageURL).first {
                body.append(.image(url.absoluteString))
            } else if !attr("alt").isEmpty {
                body.append(.paragraph(attr("alt")))
            }
            return
        case "table":
            let rows = tableRows(element, depth: 0)
            if !rows.isEmpty { body.append(.table(rows)) }
            return
        default: break
        }
        let style = attr("style").lowercased().replacingOccurrences(of: " ", with: "")
        if attr("align") == "center" || style.contains("text-align:center") { ctx.align = 1 }
        if attr("align") == "right" || style.contains("text-align:right") { ctx.align = 2 }
        if style.contains("font-weight:bold") { ctx.span.bold = true }
        if style.contains("font-style:italic") { ctx.span.italic = true }
        if let color = style.split(separator: ";").first(where: { $0.hasPrefix("color:#") && $0.count == 13 }) {
            ctx.span.tint = UInt32(color.suffix(6), radix: 16)
        }
        for child in element.children ?? [] { visit(child, ctx, depth: depth + 1) }
        if block { flush(ctx) }
    }
    private func tableRows(_ parent: XMLNode, depth: Int) -> [[String]] {
        guard depth < 4 else { return [] }
        var rows = [[String]]()
        for row in parent.children ?? [] {
            if row.name == "tr" {
                let cells = (row.children ?? []).filter { $0.name == "td" || $0.name == "th" }.map {
                    ($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !cells.isEmpty { rows.append(cells) }
            } else {
                rows += tableRows(row, depth: depth + 1)
            }
        }
        return rows
    }
}

extension CatalogArticle {
    mutating func operations(_ ops: [Object]) {
        var parts = [ArticleRun]()
        func flush() -> [ArticlePart] {
            guard !parts.isEmpty else { return [] }
            let result = ArticleLine(runs: parts).part
            parts = []
            return [result]
        }
        for op in ops {
            if let text = op["insert"] as? String {
                let a = op.object("attributes")
                let lines = text.components(separatedBy: "\n")
                for (i, fragment) in lines.enumerated() {
                    if i > 0 { body += flush() }
                    if !fragment.isEmpty {
                        var part = ArticleRun(
                            value: fragment, bold: a.int("bold") == 1, italic: a.int("italic") == 1,
                            struck: a.int("strike") == 1, underline: a.int("underline") == 1, mono: a.int("code") == 1
                        )
                        part.link = ArticleRun.url(a.text("link"))
                        parts.append(part)
                    }
                }
                continue
            }
            body += flush()
            let insert = op.object("insert")
            if !insert.text("formula").isEmpty {
                let formula = insert.text("formula")
                body.append(
                    .styled(ArticleLine(runs: [ArticleRun(value: formula, mono: true, media: .formula(formula))])))
            }
            let image = insert.object("image").text("url")
            if let url = BiliService.catalogImageURL(image.isEmpty ? insert.text("image") : image) {
                body.append(.image(url.absoluteString))
            }
            for key in ["article-card", "live-card", "goods-card", "video-card", "mall-card", "vote-card"] {
                if let card = insert[key] as? Object {
                    body.append(.reference(ArticleReference(key, card)))
                }
            }
        }
        body += flush()
    }
}
