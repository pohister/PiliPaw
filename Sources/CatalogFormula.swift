import SwiftUI

/// Use the same public MathJax renderer as Opus, with no account cookies.
/// The response is plain vector artwork, never a web view or a script.
actor CatalogEquations {
    static let shared = CatalogEquations()
    private let cache = NSCache<NSString, NSImage>()
    private let network: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForRequest = 12
        network = URLSession(configuration: config)
        cache.countLimit = 96
        cache.totalCostLimit = 12 * 1024 * 1024
    }
    static func endpoint(_ formula: String) throws -> URL {
        guard !formula.isEmpty, formula.utf8.count <= 4096,
            let encoded = formula.addingPercentEncoding(
                withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))),
            let url = URL(string: "https://api.bilibili.com/x/web-frontend/mathjax/tex?formula=" + encoded)
        else { throw ClientError("公式为空或过长") }
        return url
    }
    static func image(_ svg: Data) throws -> NSImage {
        let failure = ClientError("公式未提供可显示的 SVG")
        guard svg.count < 1024 * 1024, svg.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw failure }
        let document = try XMLDocument(data: svg, options: .nodeLoadExternalEntitiesNever)
        guard let root = document.rootElement(), root.name == "svg" else { throw failure }
        let tags: Set<String> = [
            "svg", "title", "g", "defs", "path", "rect", "use", "line", "text", "tspan", "polygon", "polyline",
            "circle", "ellipse", "desc",
        ]
        func validate(_ tag: XMLElement, _ depth: Int) throws {
            guard depth < 48, let key = tag.name, tags.contains(key) else { throw failure }
            for attr in tag.attributes ?? [] {
                let value = attr.stringValue ?? ""
                guard attr.localName != "href" || value.hasPrefix("#"), !value.lowercased().contains("url("),
                    attr.name?.lowercased().hasPrefix("on") != true
                else { throw failure }
            }
            for case let child as XMLElement in tag.children ?? [] { try validate(child, depth + 1) }
        }
        try validate(root, 0)
        // AppKit's SVG importer interprets ex values as points. Set a 32pt
        // reference size before decoding and scale the vector for each line.
        for key in ["width", "height"] {
            guard let attr = root.attribute(forName: key), let value = attr.stringValue, value.hasSuffix("ex"),
                let length = Double(value.dropLast(2)), (0.01...256).contains(length)
            else { throw failure }
            attr.stringValue = String(length * 16)
        }
        guard let image = NSImage(data: document.xmlData) else { throw failure }
        image.isTemplate = true
        return image
    }
    func load(_ formula: String) async throws -> NSImage {
        if let hit = cache.object(forKey: formula as NSString) { return hit }
        let (bytes, response) = try await network.data(from: Self.endpoint(formula))
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.host == "api.bilibili.com"
        else { throw ClientError("未能获取公式") }
        let value = try Self.image(bytes)
        cache.setObject(value, forKey: formula as NSString, cost: bytes.count)
        return value
    }
}

enum ArticleMedia: Hashable {
    case formula(String)
    case emoji(String)
}

@MainActor private final class LineRenderer: ObservableObject {
    struct Rendered {
        let id = UUID()
        let elements: [InlineElement]
    }
    @Published var line: Rendered?
    func render(_ paragraph: ArticleLine, size: Double, dark: Bool) async {
        var result = [InlineElement]()
        var group = AttributedString()
        func flush() {
            if !group.characters.isEmpty {
                result.append(.text(Text(group)))
                group = AttributedString()
            }
        }
        for run in paragraph.runs {
            if Task.isCancelled { return }
            if case .emoji(let url) = run.media {
                flush()
                result.append(.sticker(run.value, url, run.scale >= 2))
                continue
            }
            if case .formula(let value) = run.media {
                do {
                    let source = try await CatalogEquations.shared.load(value)
                    let factor = min(size / 32, 570 / max(1, source.size.width))
                    try Task.checkCancellation()
                    if let scaled = source.copy() as? NSImage {
                        let dimensions = NSSize(
                            width: source.size.width * factor, height: source.size.height * factor)
                        scaled.size = dimensions
                        let symbol = Image(nsImage: scaled).renderingMode(source.isTemplate ? .template : .original)
                        let content = Text(symbol).baselineOffset(-max(0, (dimensions.height - size * 0.64) * 0.5))
                        flush()
                        result.append(.text(content))
                        continue
                    }
                } catch {
                    // Keep the original, selectable TeX if rendering fails.
                    if Task.isCancelled { return }
                }
            }
            group.append(run.display(size: size, heading: paragraph.heading, dark: dark))
        }
        flush()
        if !Task.isCancelled { line = Rendered(elements: result) }
    }
}
struct ArticleMediaLine: View {
    let line: ArticleLine
    let size: Double
    let dark: Bool
    @StateObject private var renderer = LineRenderer()
    var body: some View {
        Group {
            if let prepared = renderer.line {
                InlineStickerText(prepared.elements).id(prepared.id)
            } else {
                Text(line.content).font(.system(size: size))
            }
        }
            .accessibilityLabel(line.content)
            .task(id: RenderKey(line: line, size: size, dark: dark)) {
                await renderer.render(line, size: size, dark: dark)
            }
    }
    private struct RenderKey: Equatable {
        let line: ArticleLine
        let size: Double
        let dark: Bool
    }
}
