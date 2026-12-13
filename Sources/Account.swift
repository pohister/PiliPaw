import CoreImage.CIFilterBuiltins
import SwiftUI
import WebKit

@MainActor final class LoginCode: ObservableObject {
    @Published var image: NSImage?
    @Published var prompt = "正在获取二维码…"
    @Published var problem: String?
    @Published var generation = 0
    @Published var site = false
    func scan(_ library: Library) async {
        let transport = URLSession(configuration: .ephemeral)
        defer { transport.invalidateAndCancel() }
        image = nil
        problem = nil
        prompt = "正在获取二维码…"
        func passport(_ action: String, key: String? = nil) async throws -> Object {
            var components = URLComponents(
                string: "https://passport.bilibili.com/x/passport-login/web/qrcode/" + action)!
            if let key { components.queryItems = [URLQueryItem(name: "qrcode_key", value: key)] }
            var request = URLRequest(url: components.url!, timeoutInterval: 15)
            request.setValue(BiliService.agent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://passport.bilibili.com/", forHTTPHeaderField: "Referer")
            let (data, reply) = try await transport.data(for: request)
            try Task.checkCancellation()
            guard (reply as? HTTPURLResponse)?.statusCode == 200,
                let root = try JSONSerialization.jsonObject(with: data) as? Object, root["code"] != nil,
                root.int("code") == 0
            else { throw ClientError("无法连接哔哩哔哩登录服务") }
            return root.object("data")
        }
        do {
            let data = try await passport("generate")
            let key = data.text("qrcode_key")
            guard !key.isEmpty, let url = URL(string: data.text("url")), url.scheme == "https",
                url.host?.hasSuffix(".bilibili.com") == true
            else { throw ClientError("登录二维码无效") }
            let qr = CIFilter.qrCodeGenerator()
            qr.message = Data(url.absoluteString.utf8)
            guard let code = qr.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
                let bitmap = CIContext().createCGImage(code, from: code.extent)
            else { throw ClientError("生成二维码失败") }
            image = NSImage(cgImage: bitmap, size: NSSize(width: 210, height: 210))
            prompt = "使用哔哩哔哩手机端扫码登录"
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2))
                let result = try await passport("poll", key: key)
                guard result["code"] != nil else { throw ClientError("登录服务未返回状态") }
                switch result.int("code") {
                case 86101: continue
                case 86090: prompt = "请在手机上确认登录"
                case 86038: throw ClientError("二维码已过期")
                case 0:
                    let cookies = (transport.configuration.httpCookieStorage?.cookies ?? []).filter {
                        $0.domain == "bilibili.com" || $0.domain.hasSuffix(".bilibili.com")
                    }
                    guard cookies.contains(where: { $0.name == "SESSDATA" }) else {
                        throw ClientError("登录服务未返回会话，请使用网页登录")
                    }
                    let store = library.webStore.httpCookieStore
                    for cookie in cookies {
                        try Task.checkCancellation()
                        await store.setCookie(cookie)
                    }
                    try Task.checkCancellation()
                    await library.refreshAccount(fromLogin: true)
                    return
                default: throw ClientError("未能完成登录，请刷新二维码")
                }
            }
        } catch {
            if !Task.isCancelled {
                image = nil
                problem = error.localizedDescription
            }
        }
    }
}

extension BiliService {
    func devices() async throws -> [Object] {
        let cookies =
            session.configuration.httpCookieStorage?.cookies(for: URL(string: "https://passport.bilibili.com/")!)
            ?? []
        let buvid = cookies.first(where: { $0.name == "buvid3" })?.value ?? ""
        let csrf = cookies.first(where: { $0.name == "bili_jct" })?.value ?? ""
        let data = try await request(
            "/x/safecenter/user_login_devices",
            [
                "device_name": "macOS", "device_platform": "web", "platform": "web", "buvid": buvid,
                "local_id": buvid, "csrf": csrf,
            ], host: "passport.bilibili.com", referer: "https://passport.bilibili.com/"
        ).object("data")
        guard let list = data["devices"] as? [Object] else { throw ClientError("此会话未获得设备列表") }
        return list
    }
}
@MainActor final class PrivacyModel: ObservableObject {
    @Published var rows = [Object]()
    @Published var original = [String: Bool]()
    @Published var values = [String: Bool]()
    @Published var problem: String?
    @Published var busy = false
    @Published var confirm = false
    @Published var info: String?
    let options = [
        ("fav_video", "收藏"), ("bangumi", "追番追剧"), ("comic", "追漫"), ("coins_video", "最近投币的视频"),
        ("likes_video", "最近点赞的视频"), ("played_game", "最近玩的游戏"), ("dress_up", "粉丝装扮"), ("disable_following", "关注列表"),
        ("disable_show_fans", "粉丝列表"), ("close_space_medal", "佩戴的勋章"), ("only_show_wearing", "勋章墙全部勋章"),
        ("disable_show_school", "学校信息"), ("live_playback", "投稿中的直播回放"), ("charge_video", "充电专属视频"),
        ("lesson_video", "课堂视频"),
    ]
    let reversed: Set<String> = [
        "disable_following", "disable_show_fans", "close_space_medal", "only_show_wearing", "disable_show_school",
    ]
    func load(_ mid: Int?) async {
        busy = true
        problem = nil
        defer { busy = false }
        do {
            if let mid {
                let flags = try await BiliService.shared.request("/x/space/setting/app", ["mid": String(mid)]).object(
                    "data"
                ).object("privacy")
                var next = [String: Bool]()
                for (key, _) in options where flags[key] is NSNumber {
                    next[key] = (flags.int(key) == 1) != reversed.contains(key)
                }
                guard !next.isEmpty else { throw ClientError("账号没有可编辑的空间设置") }
                original = next
                values = next
            } else {
                rows = try await BiliService.shared.devices()
            }
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
    var updates: [String: String] {
        var result = [String: String]()
        for (key, value) in values where original[key] != value {
            result[key] = (value != reversed.contains(key)) ? "1" : "0"
        }
        return result
    }
    func save(_ user: Int) async {
        let pending = updates
        busy = true
        problem = nil
        info = nil
        defer { busy = false }
        do {
            _ = try await BiliService.shared.request("/x/space/privacy/batch/modify", form: pending, user: user)
            await load(user)
            if problem == nil { info = "已重新读取空间设置" }
        } catch { problem = error.localizedDescription }
    }
}

struct PrivacyEditor: View {
    @ObservedObject var library: Library
    @StateObject var state = PrivacyModel()
    var body: some View {
        VStack {
            if let uid = library.account?.mid {
                if let error = state.problem { Text(error).foregroundStyle(.red) }
                Form {
                    Section("公开以下内容") {
                        ForEach(state.options.indices, id: \.self) { i in
                            let row = state.options[i]
                            if state.values[row.0] != nil {
                                Toggle(
                                    row.1,
                                    isOn: Binding(
                                        get: { state.values[row.0] == true }, set: { state.values[row.0] = $0 }))
                            }
                        }
                    }
                }.formStyle(.grouped)
                HStack {
                    if state.busy { ProgressView().controlSize(.small) }
                    if let info = state.info { Text(info).foregroundStyle(.secondary) }
                    Spacer()
                    Button("重新读取") { Task { await state.load(uid) } }
                    Button("保存更改") { state.confirm = true }.disabled(state.updates.isEmpty).hoverButtons(
                        .borderedProminent
                    )
                    .confirmationDialog("确认同步这些公开范围的变化？", isPresented: $state.confirm) {
                        Button("同步到当前账号") { Task { await state.save(uid) } }
                    } message: {
                        Text(
                            state.options.filter { state.updates[$0.0] != nil }.map {
                                $0.1 + (state.values[$0.0] == true ? " · 公开" : " · 隐藏")
                            }.joined(separator: "\n"))
                    }
                }
            }
        }.padding().disabled(state.busy).task { if let mid = library.account?.mid { await state.load(mid) } }
    }
}
struct DeviceList: View {
    @StateObject var state = PrivacyModel()
    var body: some View {
        VStack {
            if let problem = state.problem {
                FailureView(message: problem + "。可在账号记录中查看最近的登录地点和时间。") { Task { await state.load(nil) } }
            } else if state.busy {
                ProgressView()
            } else if state.rows.isEmpty {
                ContentUnavailableView("没有返回设备", systemImage: "desktopcomputer")
            } else {
                List(state.rows.indices, id: \.self) { index in
                    let row = state.rows[index]
                    HStack {
                        Image(systemName: "display")
                        VStack(alignment: .leading) {
                            Text(row.text("device_name")).font(.headline)
                            Text(row.text("source")).foregroundStyle(.secondary)
                        }
                        if row.int("is_current_device") == 1 { Text("本机").foregroundStyle(Color.bili) }
                        Spacer()
                        Text(row.text("latest_login_at")).foregroundStyle(.secondary)
                    }.padding(6)
                }
            }
        }.task { await state.load(nil) }
    }
}
