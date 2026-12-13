import SwiftUI

extension CatalogProduct {
    static func isBiliSite(_ url: URL) -> Bool {
        guard url.scheme == "https", url.port == nil, let host = url.host?.lowercased() else { return false }
        return host == "bilibili.com" || host.hasSuffix(".bilibili.com") || host == "b23.tv"
    }
}
@MainActor private final class CatalogMerchantState: ObservableObject {
    @Published var show = false
}
struct CatalogMerchant: View {
    @StateObject private var state = CatalogMerchantState()
    @ObservedObject var library: Library
    let url: URL
    let label: String
    var body: some View {
        if CatalogProduct.isBiliSite(url) {
            Button(label) { state.show = true }
                .childWindow("商品与店铺", isPresented: $state.show) {
                    SocialChild(title: "商品与店铺") { SiteView(library: library, url: url) }
                }
        } else {
            Link(label + " ↗", destination: url).pointerHighlight().help("在浏览器打开 " + (url.host ?? "商家页面"))
        }
    }
}
enum ShowcaseOrdering: String, CaseIterable, Identifiable {
    case original = "默认顺序"
    case ascending = "价格从低到高"
    case descending = "价格从高到低"
    var id: Self { self }
}
@MainActor final class ShowcaseBrowser: ObservableObject {
    @Published var search = ""
    @Published var order = ShowcaseOrdering.original
    @Published var promotions = false
    @Published var filtered = [CatalogRow]()
    func update(_ source: [CatalogRow]) {
        let term = search.trimmingCharacters(in: .whitespaces)
        var result = source
        if !term.isEmpty || promotions {
            result = result.filter { row in
                if promotions, case .present(.product(let product)) = row.target, product.benefits.isEmpty {
                    return false
                }
                return term.isEmpty || row.title.localizedCaseInsensitiveContains(term)
                    || row.summary.localizedCaseInsensitiveContains(term)
            }
        }
        if order != .original {
            result.sort { a, b in
                guard case .present(.product(let lhs)) = a.target, case .present(.product(let rhs)) = b.target else {
                    return false
                }
                guard let x = lhs.number else { return false }
                guard let y = rhs.number else { return true }
                return order == .ascending ? x < y : x > y
            }
        }
        filtered = result
    }
}
struct CatalogShowcase: View {
    @ObservedObject var model: CatalogModel
    let products: Bool
    @StateObject private var browser = ShowcaseBrowser()
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                TextField(products ? "筛选已加载商品或商家" : "搜索已加载漫画", text: $browser.search).pointerHighlight()
                if products {
                    Picker("排序", selection: $browser.order) {
                        ForEach(ShowcaseOrdering.allCases) { Text($0.rawValue).tag($0) }
                    }.pointerHighlight().labelsHidden().frame(width: 145)
                    Toggle("有优惠", isOn: $browser.promotions)
                }
                Text("\(browser.filtered.count) 项").foregroundStyle(.secondary).monospacedDigit()
            }
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 144, maximum: 222), spacing: 14, alignment: .top)],
                    spacing: 18
                ) {
                    ForEach(browser.filtered) { item in
                        Button {
                            if case .present(let detail) = item.target { model.presentation = detail }
                        } label: {
                            ShowcaseTile(row: item, product: products)
                        }.hoverButtons(.plain)
                            .contextMenu {
                                if case .present(.product(let item)) = item.target, let url = item.destination {
                                    Button("复制商品链接") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                    }
                                }
                                if !item.cover.isEmpty {
                                    Button("查看与保存封面") { model.presentation = .artwork(item.title, item.cover) }
                                }
                            }
                    }
                }
                if browser.filtered.isEmpty { Text("没有符合条件的内容").foregroundStyle(.secondary) }
            }.automaticPaging(id: model.queryID, more: model.page.more, busy: model.busy, error: model.pageError) {
                model.load(next: true)
            }
        }
        .onChange(of: model.page.items.count) { _, _ in browser.update(model.page.items) }
        .onChange(of: browser.order) { _, _ in browser.update(model.page.items) }
        .onChange(of: browser.promotions) { _, _ in browser.update(model.page.items) }
        .task(id: browser.search) {
            if !browser.search.isEmpty {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            browser.update(model.page.items)
        }
    }
}
private struct ShowcaseTile: View {
    let row: CatalogRow
    let product: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Cover(url: row.cover, width: 440).aspectRatio(product ? 1 : 0.75, contentMode: .fit).clipShape(
                .rect(cornerRadius: 12))
            Text(row.title).font(.body.weight(.medium)).lineLimit(2, reservesSpace: true)
            if case .present(.product(let item)) = row.target {
                if !item.tags.isEmpty { Text(item.tags).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                HStack {
                    Text(item.price).foregroundStyle(Color.bili).font(.headline)
                    Spacer()
                    if !item.benefits.isEmpty { Text(item.benefits).font(.caption).foregroundStyle(.red) }
                }.lineLimit(1)
                if !item.seller.isEmpty { Text(item.seller).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            } else {
                Text(row.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }.contentShape(Rectangle())
    }
}
