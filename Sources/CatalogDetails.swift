import SwiftUI
import UniformTypeIdentifiers

enum CatalogDetail: Identifiable {
    case artwork(String, String)
    case comic(Int, String, String, String)
    case product(CatalogProduct)
    case text(String, String)
    var id: String {
        switch self {
        case .artwork(_, let url): "art:" + url
        case .comic(let id, _, _, _): "mc\(id)"
        case .product(let item): "item:" + item.id
        case .text(let title, _): "text:" + title
        }
    }
}

struct CatalogProduct: Identifiable {
    let id: String
    let title: String
    let image: String
    let price: String
    let number: Decimal?
    let benefits: String
    let seller: String
    let tags: String
    let destination: URL?
    var summary: String { [price, seller, tags, benefits].filter { !$0.isEmpty }.joined(separator: " · ") }
    init(_ row: Object) {
        title = row.text("title")
        image = https(row.object("cover").text("url"))
        let amount = row.object("netPrice")
        price = amount.text("pricePrefix") + amount.text("priceSymbol") + amount.text("netPrice")
        number = Decimal(
            string: amount.text("netPrice").replacingOccurrences(of: ",", with: ""),
            locale: Locale(identifier: "en_US_POSIX"))
        seller = row.text("itemSourceName")
        tags = row.items("belowLabels").map { $0.text("title") }.joined(separator: "  ·  ")
        benefits = row.items("benefitInfos").map { $0.text("prefix") + $0.text("amount") + $0.text("suffix") }.joined(
            separator: "  ·  ")
        destination = Self.url(row.text("cardUrl"))
        id = destination?.absoluteString ?? title + image
    }
    static func url(_ text: String) -> URL? {
        guard let url = URL(string: https(text)), url.scheme == "https", url.host != nil,
            url.user == nil, url.password == nil
        else { return nil }
        return url
    }
}
struct CatalogDetailView: View {
    @Environment(\.closePanel) private var dismiss
    @ObservedObject var library: Library
    let detail: CatalogDetail
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("详情").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            switch detail {
            case .artwork(let title, let location):
                CatalogArtwork(title: title, location: location)
            case .product(let item):
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !item.image.isEmpty {
                            CatalogPicture(url: item.image, width: 720).frame(maxHeight: 280).frame(
                                maxWidth: .infinity)
                        }
                        Text(item.title).font(.title2.bold())
                        if !item.price.isEmpty { Text(item.price).font(.title.bold()).foregroundStyle(Color.bili) }
                        if !item.tags.isEmpty { Text(item.tags).font(.headline) }
                        if !item.benefits.isEmpty { Label(item.benefits, systemImage: "ticket") }
                        if !item.seller.isEmpty { Label(item.seller, systemImage: "storefront") }
                        if let link = item.destination {
                            HStack {
                                CatalogMerchant(library: library, url: link, label: "查看商品 · " + (link.host ?? ""))
                                    .hoverButtons(.borderedProminent)
                                Button("复制链接") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(link.absoluteString, forType: .string)
                                }
                                ShareLink(item: link)
                            }
                            Text("优惠与库存以商家页面为准。").foregroundStyle(.secondary)
                        }
                    }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            case .comic(let id, let title, let notes, let cover):
                CatalogComicView(library: library, id: id, title: title, notes: notes, cover: cover)
            case .text(let title, let body):
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        Text(title).font(.title2.bold())
                        Text(body).lineSpacing(5)
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
        }
        .padding(18)
        .frame(
            idealWidth: min(680, (NSScreen.main?.visibleFrame.width ?? 820) - 120),
            idealHeight: min(680, (NSScreen.main?.visibleFrame.height ?? 800) - 120))
    }
}
@MainActor final class ArtworkModel: ObservableObject {
    @Published var image: NSImage?
    @Published var failure: String?
    @Published var zoom = 1.0
    private var original: Data?
    private var contentType: UTType?
    func load(_ location: String) async {
        do {
            let bytes = try await BiliService.shared.catalogImage(location)
            try Task.checkCancellation()
            guard let image = NSImage(data: bytes), let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                let kind = CGImageSourceGetType(source), let type = UTType(kind as String), type.conforms(to: .image)
            else { throw ClientError("无法识别图片格式") }
            self.image = image
            self.contentType = type
            self.original = bytes
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
    func save(_ title: String) {
        guard let original, let contentType else { return }
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [contentType]
        dialog.nameFieldStringValue = String(title.prefix(90)).replacingOccurrences(of: "/", with: "-")
        guard dialog.runModal() == .OK, let destination = dialog.url else { return }
        do { try original.write(to: destination, options: .atomic) } catch { failure = error.localizedDescription }
    }
}
extension BiliService {
    static func catalogImageURL(_ input: String) -> URL? {
        guard let url = CatalogProduct.url(input), let host = url.host?.lowercased(), url.port == nil,
            host.hasSuffix(".hdslb.com") || host.hasSuffix(".biliimg.com") || host.hasSuffix(".bilibili.com")
        else { return nil }
        return url
    }
    func catalogImage(_ input: String) async throws -> Data {
        guard let url = Self.catalogImageURL(input) else { throw ClientError("无效的站点图片地址") }
        var request = URLRequest(url: url)
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let (bytes, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
            let url = response.url, Self.catalogImageURL(url.absoluteString) != nil,
            (response.mimeType ?? "").hasPrefix("image/")
        else { throw ClientError("图片暂不可用") }
        return bytes
    }
}
struct CatalogArtwork: View {
    let title: String
    let location: String
    @StateObject private var model = ArtworkModel()
    var body: some View {
        VStack(spacing: 12) {
            if let image = model.image {
                HStack {
                    Text(title).lineLimit(1)
                    Spacer()
                    Slider(value: $model.zoom, in: 0.5...3).pointerHighlight().frame(width: 140)
                    Button("原始图片另存为…") { model.save(title) }
                }
                GeometryReader { area in
                    ScrollView([.vertical, .horizontal]) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(width: area.size.width * model.zoom).frame(
                                minWidth: area.size.width, minHeight: area.size.height)
                    }
                }
            } else if model.failure == nil {
                ProgressView().frame(maxHeight: .infinity)
            }
            if let error = model.failure { Text(error).foregroundStyle(.red) }
        }.frame(maxHeight: .infinity).task(id: location) { await model.load(location) }
    }
}
