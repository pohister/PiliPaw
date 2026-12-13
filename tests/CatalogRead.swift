import Foundation

enum CatalogRead {
    static func failure(_ error: Error) -> String {
        let text = error.localizedDescription
        if let code = text.range(of: #"（-?[0-9]{1,6}）$"#, options: .regularExpression) {
            return "API" + String(text[code])
        }
        if let network = error as? URLError { return "URL(\(network.errorCode))" }
        if text.contains("图文编号无效") { return "INVALID_ID" }
        if text.contains("不可读") { return "NO_PERMISSION" }
        if text.contains("正文") { return "EMPTY_BODY" }
        return "INVALID_RESPONSE"
    }
    static func run(_ api: BiliService, mid: Int) async {
        do {
            if let audio = CatalogAudio(Video(id: "au:1000000", title: "")) {
                _ = try await api.catalogCoin(audio)
                print("catalog.audio.coin", "PASS")
            }
        } catch { print("catalog.audio.coin", "FAIL", failure(error)) }
        for (name, source) in [
            ("catalog.creator.articles", CatalogSource.channel(mid, .article)),
            ("catalog.creator.series", .channel(mid, .series)),
            ("catalog.creator.audio", .channel(mid, .audio)),
            ("catalog.courses", .browse(.courses, "")),
            ("catalog.creator.comics", .channel(mid, .comics)),
            ("catalog.creator.shop", .channel(mid, .shop)),
        ] {
            do {
                _ = try await api.catalogPage(source, page: 1, filters: [:])
                print(name, "PASS")
            } catch { print(name, "FAIL", failure(error)) }
        }
        do {
            let page = try await api.catalogPage(.browse(.articles, ""), page: 1, filters: [:])
            guard let first = page.items.first, case .route(.article(let id)) = first.target else {
                throw ClientError("空列表")
            }
            let body = try await api.catalogArticle(id)
            if !body.dynamic.isEmpty {
                do {
                    let opus = try await api.catalogOpus(body.dynamic)
                    if opus.object("fallback").int("id") == 0 { _ = try CatalogArticle.opus(opus) }
                    print("catalog.opus", "PASS")
                } catch { print("catalog.opus", "FAIL", failure(error)) }
            }
            print("catalog.article", "PASS")
        } catch { print("catalog.article", "FAIL") }
    }
}
