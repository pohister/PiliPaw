import Foundation
import WebKit

/// The default checks are offline. A separate signed-in reader may only
/// query the public AU sample using the app's normal web session.
@main struct AudioCheck {
    typealias P = AudioProto
    @MainActor static func read(_ library: Library) async throws {
        guard let user = library.account?.mid else { throw ClientError("未能核对网页账号") }
        let sid = 13598
        let call = AudioListenerCall.playlist
        let url = URL(string: "https://app.bilibili.com/bilibili.app.listener.v1.Listener/Playlist")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("identity,gzip", forHTTPHeaderField: "grpc-accept-encoding")
        request.httpBody = AudioListenerCall.frame(try call.payload(sid: sid))
        let session = await BiliService.shared.session
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw AudioProto.malformed }
        let status = http.value(forHTTPHeaderField: "grpc-status").flatMap(Int.init)
        let code = http.value(forHTTPHeaderField: "grpc-message").flatMap(Int.init)
        print("AU Playlist web session HTTP", http.statusCode, "grpc-status", status.map(String.init) ?? "absent",
            "code", code.map(String.init) ?? "absent", "bytes", data.count)
        if status == 0 {
            _ = try AudioListenerCall.current(AudioListenerCall.response(data, http: http), sid: sid)
            print("PASS · AU sample status readable")
        }
        guard let audio = CatalogAudio(Video(id: "au:\(sid)", title: "样例")) else { throw ClientError("AU 编号异常") }
        _ = try await BiliService.shared.audioWebState(audio, user: user)
        print("PASS · AU web coin and collection state readable")
    }
    static func check(_ value: Bool, _ message: String) throws { if !value { throw ClientError(message) } }
    static func rejects(_ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw ClientError("非法请求没有被拒绝")
    }
    static func grant() throws {
        let now = Date(timeIntervalSince1970: 100)
        guard
            let reg = MobileRegistration(info: [
                "PiliPlusMobileAppKey": "fixture", "PiliPlusMobileMobiApp": "test_macos", "CFBundleVersion": "6",
            ])
        else { throw ClientError("合成配置失败") }
        try check(MobileRegistration(info: [:]) == nil, "缺少配置应停用")
        let start = try reg.passport(code: nil, signingKey: Data([9, 8, 7]), timestamp: 100)
        let next = try reg.passport(code: "test-only", signingKey: Data([9, 8, 7]), timestamp: 101)
        try check(
            start.url?.host == "passport.bilibili.com" && start.url?.lastPathComponent == "auth_code"
                && next.url?.lastPathComponent == "poll" && next.url?.query == nil
                && next.value(forHTTPHeaderField: "Cookie") == nil, "扫码请求目的地")
        let link = "https://passport.bilibili.com/x/passport-tv-login/h5/qrcode/auth?auth_code=test-only"
        _ = try MobileRegistration.challenge(["url": link, "auth_code": "test-only"])
        for url in [
            link + "&redirect=example.invalid",
            link.replacingOccurrences(of: "passport.bilibili.com", with: "example.invalid"),
            link.replacingOccurrences(of: "https:", with: "http:"), link + "2",
        ] {
            try rejects { _ = try MobileRegistration.challenge(["url": url, "auth_code": "test-only"]) }
        }
        let response: Object = ["mid": 17, "access_token": "offline-only", "expires_in": 3600]
        func make(_ data: Object, _ scope: MobileScope = .audio(234)) throws -> MobileGrant {
            try MobileGrant(registration: reg, scope: scope, expected: 17, response: data, now: now)
        }
        try rejects { _ = try make(response.merging(["mid": 18]) { $1 }) }
        try rejects { _ = try make(response.merging(["expires_in": 0]) { $1 }) }
        try rejects {
            _ = try make(
                response.merging(["cookie_info": ["cookies": [["name": "DedeUserID", "value": "18"]]]]) { $1 })
        }
        let grant = try make(response)
        try rejects { _ = try grant.request(.like, current: 18, now: now) }
        try rejects { _ = try grant.request(.triple, current: 17, now: now.addingTimeInterval(601)) }
        try rejects { _ = try grant.settingsRequest(write: true, payload: Data(), current: 17, now: now) }
        let im = try make(response, .imSettings)
        try rejects { _ = try im.request(.triple, current: 17, now: now) }
        for write in [true, false] {
            let call = try im.settingsRequest(write: write, payload: Data(), current: 17, now: now)
            try check(
                call.url?.path == "/bilibili.app.im.v1.im/" + (write ? "SetImSettings" : "GetImSettings"), "私信授权错误")
        }
        let like = try grant.request(.like, current: 17, now: now)
        let cancel = try grant.request(.unlike, current: 17, now: now)
        let triple = try grant.request(.triple, current: 17, now: now)
        try check(
            like.url?.absoluteString == "https://app.bilibili.com/bilibili.app.listener.v1.Listener/ThumbUp"
                && cancel.url == like.url && triple.url?.lastPathComponent == "TripleLike", "AU 地址错误")
        try check(
            like.value(forHTTPHeaderField: "Authorization") != nil && like.value(forHTTPHeaderField: "Cookie") == nil
                && like.url?.query == nil && like.httpMethod == "POST", "AU 授权通道错误")
        // Independently spelled out: PlayItem{item_type:3,oid:234,sub_id:[234]}
        let item = Data([10, 9, 8, 3, 24, 234, 1, 34, 2, 234, 1])
        try check(
            like.httpBody == Data([0, 0, 0, 0, 13]) + item + Data([16, 0])
                && cancel.httpBody == Data([0, 0, 0, 0, 13]) + item + Data([16, 1])
                && triple.httpBody == Data([0, 0, 0, 0, 11]) + item, "AU 点赞、取消赞、三连请求体")
        let playlist = try P(AudioListenerCall.playlist.payload(sid: 234))
        try check(
            playlist.value(1) == 3 && playlist.value(2) == 234 && playlist.repeated(3).first == item.dropFirst(2),
            "AUDIO_CARD 选择项")
        try check(try playlist.message(7).value(1) == 1 && playlist.message(8).value(1) == 20, "AU 列表顺序和分页")
        print(
            "PASS · app configuration, QR destination, mismatched UID, expiry, service scope, AU and IM wire contracts"
        )
    }

    static func framing() throws {
        func http(_ status: String?, code: String? = nil) -> HTTPURLResponse {
            var headers = ["Content-Type": "application/grpc", "Grpc-Encoding": "gzip"]
            headers["grpc-status"] = status
            headers["grpc-message"] = code
            return HTTPURLResponse(
                url: URL(string: "https://app.bilibili.com")!, statusCode: 200, httpVersion: "HTTP/2",
                headerFields: headers)!
        }
        let full = Data([0, 0, 0, 0, 6, 16, 1, 24, 1, 32, 1])
        let gzip = Data([
            1, 0, 0, 0, 26, 31, 139, 8, 0, 0, 0, 0, 0, 2, 255, 19, 96, 148, 96, 84, 96, 4, 0, 251, 139, 152, 249, 6,
            0, 0, 0,
        ])
        for frame in [full, gzip] {
            let ack = try AudioListenerCall.response(frame, http: http("0"))
            try check(try AudioListenerCall.tripleReceipt(ack).complete, "三连回执错误")
        }
        for frame in [
            full.dropLast(), full + full, gzip.dropLast(), Data([1, 0, 0, 0, 2, 1, 2]), Data([0, 0, 0, 0, 1, 255]),
        ] {
            try rejects { _ = try AudioListenerCall.response(frame, http: http("0")) }
        }
        for status in ["7", "16", nil] {
            try rejects { _ = try AudioListenerCall.response(full, http: http(status)) }
        }
        for (code, hint) in [("-101", "授权"), ("-403", "权限")] {
            var detail = ""
            do {
                _ = try AudioListenerCall.response(Data(), http: http("2", code: code))
            } catch let problem as ClientError {
                detail = problem.message
            }
            try check(detail.contains(hint), "移动登录或权限错误未区分")
        }
        try rejects { _ = try AudioListenerCall.tripleReceipt(P(Data([24, 2]))) }
        print(
            "PASS · bounded identity and gzip frames, invalid lengths, response flags, permission and status failures"
        )
    }

    static func row(_ mask: Int, sid: Int = 234, type: Int = 3) throws -> P {
        let item = P.field(1, type) + P.field(3, sid)
        let stat = P.field(7, mask & 1) + P.field(8, (mask >> 1) & 1) + P.field(9, (mask >> 2) & 1)
        return try P(P.field(4, P.field(1, item) + P.field(5, stat)))
    }
    @MainActor static func actions() async throws {
        for amount in 0...2 {
            let state = try AudioWebState(coin: ["data": amount], collection: ["data": amount != 0])
            try check(state.spent == amount && state.favorite == (amount != 0), "网页 AU 核验状态错误")
        }
        try rejects { _ = try AudioWebState(coin: ["data": 3], collection: ["data": true]) }
        try rejects { _ = try AudioWebState(coin: ["data": true], collection: ["data": true]) }
        try rejects { _ = try AudioWebState(coin: ["data": 1], collection: ["data": 1]) }
        try rejects { _ = try AudioWebState(coin: ["data": 0], collection: [:]) }
        print("PASS · AU coin and collection state reject malformed web fields")
        try rejects { _ = try AudioListenerCall.current(row(7, type: 1), sid: 234) }
        try rejects { _ = try AudioListenerCall.current(row(7, sid: 235), sid: 234) }
        guard let au = CatalogAudio(Video(id: "au:234", title: "模拟")) else { throw ClientError("缺少音频资源") }
        let coin = try CatalogCoin(au, info: ["id": 234, "limit": 0, "crtype": 1], state: ["data": 0])
        func proposal(_ mask: Int, _ triple: Bool) throws -> AudioProposal {
            let state = try AudioListenerCall.current(row(mask), sid: 234)
            return try AudioProposal(sid: 234, state: state, triple: triple, coin: triple ? coin : nil)
        }
        for (action, first, last) in [
            (AudioListenerCall.like, 0, 1), (.unlike, 1, 0), (.triple, 0, 7), (.triple, 0, 5),
        ] {
            let offer = try proposal(first, action == .triple)
            var calls = [AudioListenerCall]()
            let result = try await offer.submit(refreshed: offer) { call in
                calls.append(call)
                if call == .playlist { return try row(last) }
                return try P(P.field(2, 1) + P.field(3, last == 5 ? 0 : 1) + P.field(4, 1))
            }
            try check(calls == [action, .playlist] && result.note.contains("成功") == (last != 5), "回读状态或部分失败处理错误")
        }
        try rejects { _ = try proposal(2, true) }
        let old = try proposal(0, true)
        var calls = 0
        do {
            _ = try await old.submit(refreshed: proposal(1, true)) { _ in
                calls += 1
                return try row(7)
            }
        } catch {}
        try check(calls == 0, "投币前状态更新应再次确认")
        do {
            _ = try await old.submit(refreshed: old) { _ in
                calls += 1
                throw ClientError("模拟通信中断")
            }
        } catch {}
        try check(calls == 1, "不应自动重发三连")
        print(
            "PASS · synthetic AU state, like, unlike, full and partial triple, stale offer, mismatched coins and no replay"
        )
    }

    @MainActor static func notifications() async throws {
        typealias N = MobileNoticePage
        func entry(_ key: Int, _ data: Data) -> Data {
            P.field(1, key) + P.field(2, data)
        }
        func list(_ selected: Int, _ field: Int) -> Data {
            var bytes = Data()
            for i in 0..<2 {
                let item = P.field(1, 10 + i) + P.field(2, "选择\(i)") + P.field(3, i == selected ? 1 : 0)
                bytes.append(P.field(field, item))
            }
            return bytes
        }
        func toggle(_ on: Bool) -> Data {
            P.field(1, P.field(1, on ? 1 : 0) + P.field(2, "提醒") + P.field(3, "开关"))
        }
        func options(_ selected: Int) -> Data { P.field(2, list(selected, 1)) }
        func window(_ selected: Int) -> Data {
            let popup = P.field(1, "弹出选择") + list(selected, 2)
            return P.field(3, P.field(3, "通知") + P.field(4, "变更") + P.field(5, "选择\(selected)") + P.field(7, popup))
        }
        func link(_ url: String) -> Data { P.field(3, P.field(2, P.field(1, url)) + P.field(3, "说明")) }
        func reply(_ key: Int, _ data: Data) throws -> P {
            try P(P.field(1, "标题") + P.field(2, entry(key, data)))
        }
        for type in [0, 17, 18, 19] {
            try check(try N.readRequest(type) == Data([8, UInt8(type)]), "私信提醒读取类型错误")
        }
        let nested = P.field(1, entry(17, options(1))) + P.field(4, 17)
        let page = P.field(3, P.field(1, nested) + P.field(3, "回复"))
        var bytes = P.field(1, "标题")
        let root: [(Int, Data)] = [
            (15, P.field(4, P.field(1, "提示"))), (1, page), (2, link("https://www.bilibili.com/help")),
            (12, link("bilibili://blacklist")), (26, link("bilibili://keywords")),
            (3, link("https://example.invalid/")),
        ]
        for (id, data) in root { bytes.append(P.field(2, entry(id, data))) }
        let rows = try N(type: 0, reply: P(bytes)).rows
        try check(
            rows.map(\.id) == [1, 2, 3, 12, 15, 26] && rows[0].kind == .subpage(17)
                && rows[0].summary == "选择1" && rows[2].kind == .text && rows[3].kind == .blocked
                && rows[4].title == "提示" && rows[5].kind == .keywords, "子页、摘要、文本和原生重定向")
        guard case .link(let path) = rows[1].kind, path.host == "www.bilibili.com" else { throw ClientError("站内帮助页") }
        for address in [
            "file:///tmp/test", "http://www.bilibili.com", "https://www.bilibili.com@other.invalid",
            "https://otherbilibili.com", "https://bilibili.com:81/", "https://www.bilibili.com.invalid/",
        ] {
            try check(N.site(address) == nil, "站外地址未拒绝")
        }
        try rejects { _ = try MobileNoticeChange(page: 0, row: rows[1], choice: 0) }
        try rejects { _ = try N.readRequest(-1) }
        let pairs: [(Data, Data)] = [(toggle(false), toggle(true)), (options(0), options(1)), (window(0), window(1))]
        for (old, new) in pairs {
            let page = try N(type: 17, reply: reply(17, old))
            let change = try MobileNoticeChange(page: 17, row: page.rows[0], choice: 1)
            try check(change.payload == P.field(1, entry(17, new)), "设置变更应仅包含一个键")
            try rejects { _ = try MobileNoticeChange(page: 17, row: page.rows[0], choice: 0) }
            var calls = [Bool]()
            let updated = try await change.confirmed { write, request in
                calls.append(write)
                if write { return try P(Data()) }
                try check(request == Data([8, 17]), "写前或写后查询的页面有误")
                return try reply(17, calls.count == 1 ? old : new)
            }
            try check(calls == [false, true, false] && updated.rows != page.rows, "未核对保存结果")
            for failure in 0...2 {
                var accepted = false
                calls = []
                do {
                    _ = try await change.confirmed { write, _ in
                        calls.append(write)
                        if write && failure == 1 { throw ClientError("拒绝写入") }
                        return try reply(17, failure == 0 ? new : old)
                    }
                    accepted = true
                } catch {}
                try check(!accepted && calls.count == failure + 1, "过期状态、服务器拒绝或回读不一致误报成功")
            }
        }
        print(
            "PASS · IM pages 0/17/18/19, switches, inline and window choices, redirects, link policy, stale state and readback"
        )
    }
    @MainActor static func main() async {
        do {
            if CommandLine.arguments.contains("--signed-in") {
                _ = NSApplication.shared
                NSApp.finishLaunching()
                let library = Library()
                await BiliService.shared.useWebSession(await library.webStore.httpCookieStore.allCookies())
                library.account = try await BiliService.shared.account()
                try await read(library)
                return
            }
            try grant()
            try framing()
            try await actions()
            try await notifications()
        } catch {
            print("FAIL", error.localizedDescription)
            exit(1)
        }
    }
}
