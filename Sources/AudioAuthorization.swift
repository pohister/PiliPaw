import CryptoKit
import Foundation
import Security

/// This is an application registration, not a user's web session. No default
/// key, emulated Android identity, cookie exchange or foreign account import.
struct MobileRegistration {
    let key: String
    let app: String
    let build: Int

    init?(info: Object) {
        guard let key = info["PiliPlusMobileAppKey"] as? String,
            let app = info["PiliPlusMobileMobiApp"] as? String,
            Self.identifier(key), Self.identifier(app), info.int("CFBundleVersion") > 0
        else { return nil }
        self.key = key
        self.app = app
        build = info.int("CFBundleVersion")
    }
    static func identifier(_ text: String) -> Bool {
        (1...128).contains(text.utf8.count)
            && text.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
                    || $0 == 46
            }
    }
    // Read only the deployer's dedicated signing item, only after the user
    // has explicitly started a QR flow. The secret never goes into Info.plist.
    private func signingKey() throws -> Data {
        guard let bundle = Bundle.main.bundleIdentifier, !bundle.isEmpty else { throw ClientError("未配置移动应用身份") }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: bundle + ".mobile.authorization",
            kSecAttrAccount: key,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnData: true,
        ]
        var result: CFTypeRef?
        let code = SecItemCopyMatching(query as CFDictionary, &result)
        guard code == errSecSuccess, let data = result as? Data, !data.isEmpty else {
            throw ClientError("此安装未配置移动接口授权签名或未允许读取。请使用已获授权的发行版本。")
        }
        return data
    }

    func passport(code: String?, signingKey: Data, timestamp: Int) throws -> URLRequest {
        var fields = ["appkey": key, "local_id": "0", "ts": String(timestamp)]
        let route: String
        if let code {
            guard Self.identifier(code) else { throw ClientError("移动接口授权码无效") }
            fields["auth_code"] = code
            route = "poll"
        } else {
            fields["platform"] = "macos"
            fields["mobi_app"] = app
            route = "auth_code"
        }
        // All keys and values are restricted to URI unreserved characters.
        let body = fields.keys.sorted().map { $0 + "=" + fields[$0]! }.joined(separator: "&")
        var digest = Insecure.MD5()
        digest.update(data: Data(body.utf8))
        digest.update(data: signingKey)
        let signature = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let endpoint = URL(string: "https://passport.bilibili.com/x/passport-tv-login/qrcode/\(route)")!
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data((body + "&sign=" + signature).utf8)
        return request
    }

    static func challenge(_ fields: Object) throws -> (url: String, code: String) {
        let code = fields.text("auth_code")
        let raw = fields.text("url")
        guard Self.identifier(code), raw.count < 2048, let link = URLComponents(string: raw),
            link.scheme == "https", link.host == "passport.bilibili.com", link.port == nil, link.user == nil,
            link.password == nil, link.fragment == nil,
            link.path == "/x/passport-tv-login/h5/qrcode/auth",
            link.queryItems == [URLQueryItem(name: "auth_code", value: code)]
        else { throw ClientError("移动接口授权二维码来源或内容不正确") }
        return (raw, code)
    }

    func authorize(mid: Int, scope: MobileScope, display: @escaping @MainActor (String) -> Void) async throws
        -> MobileGrant
    {
        var key = try signingKey()
        defer { key.resetBytes(in: 0..<key.count) }
        func fetch(_ code: String?) async throws -> Object {
            let request = try passport(code: code, signingKey: key, timestamp: Int(Date().timeIntervalSince1970))
            let (bytes, http) = try await AudioTransport.fetch(request)
            guard http.statusCode == 200,
                let body = try? JSONSerialization.jsonObject(with: bytes) as? Object,
                let result = Int(body.text("code"))
            else { throw ClientError("移动接口授权服务响应异常") }
            switch result {
            case 0: return body.object("data")
            case 86039 where code != nil: return [:]
            case 86038: throw ClientError("移动接口授权二维码已过期，请重新获取")
            default: throw ClientError("移动接口授权未获批准（\(result)）")
            }
        }
        let challenge = try Self.challenge(await fetch(nil))
        try Task.checkCancellation()
        await display(challenge.url)
        let deadline = ContinuousClock.now.advanced(by: .seconds(180))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(2))
            let fields = try await fetch(challenge.code)
            try Task.checkCancellation()
            guard !fields.isEmpty else { continue }
            return try MobileGrant(registration: self, scope: scope, expected: mid, response: fields)
        }
        throw ClientError("移动接口授权二维码已过期，请重新获取")
    }
}

// The grant is confined to one sheet, one service and one UID. No web cookies or
// refresh token are retained. Closing the sheet releases the short-lived grant.
enum MobileScope: Equatable {
    case audio(Int)
    case imSettings
    case recommendation(Int)
    var purpose: String {
        switch self {
        case .audio(let id): return "查询 AU\(id) 的互动状态，并在确认后点赞、取消赞或三连"
        case .recommendation(let aid): return "对视频 av\(aid) 提交或撤回一次推荐反馈"
        case .imSettings: return "读取私信设置，并在确认后更新设备提醒"
        }
    }
}

struct MobileGrant {
    let mid: Int
    let scope: MobileScope
    private let registration: MobileRegistration
    private let access: String
    private let expiry: Date
    init(registration: MobileRegistration, scope: MobileScope, expected: Int, response: Object, now: Date = Date())
        throws
    {
        guard expected > 0, response.int("mid") == expected else { throw ClientError("扫码账号与当前账号不一致，已放弃授权") }
        if response.object("cookie_info").items("cookies").contains(where: {
            $0.text("name") == "DedeUserID" && $0.int("value") != expected
        }) {
            throw ClientError("扫码账号校验失败")
        }
        guard let access = response["access_token"] as? String, MobileRegistration.identifier(access),
            response.int("expires_in") > 0
        else { throw ClientError("未获得有效的移动接口授权") }
        self.registration = registration
        self.scope = scope
        mid = expected
        self.access = access
        expiry = now.addingTimeInterval(Double(min(response.int("expires_in"), 600)))
    }

    private func request(_ path: String, payload: Data, current: Int?, now: Date) throws -> URLRequest {
        guard current == mid else { throw ClientError("账号已切换，请重新授权") }
        guard now < expiry else { throw ClientError("移动接口授权已过期，请重新打开") }
        let url = URL(string: "https://app.bilibili.com/" + path)!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("identity,gzip", forHTTPHeaderField: "grpc-accept-encoding")
        request.setValue("identify_v1 " + access, forHTTPHeaderField: "Authorization")
        typealias P = AudioProto
        let metadata =
            P.field(1, access) + P.field(2, registration.app) + P.field(3, "macos")
            + P.field(4, registration.build) + P.field(7, "macos")
        request.setValue(metadata.base64EncodedString(), forHTTPHeaderField: "x-bili-metadata-bin")
        request.httpBody = AudioListenerCall.frame(payload)
        return request
    }

    func request(_ call: AudioListenerCall, current: Int?, now: Date = Date()) throws -> URLRequest {
        guard case .audio(let sid) = scope else { throw ClientError("该授权仅限私信设置") }
        return try request(
            "bilibili.app.listener.v1.Listener/" + call.method, payload: call.payload(sid: sid), current: current,
            now: now)
    }
    func feedback(_ reason: FeedbackReason, undo: Bool, current: Int?) async throws {
        guard case .recommendation(let aid) = scope, current == mid, Date() < expiry else { throw ClientError("请重新授权此推荐反馈") }
        let path = "/x/feed/dislike" + (undo ? "/cancel" : "")
        var url = URL(string: "https://app.bilibili.com" + path)!
        url.append(queryItems: [
            .init(name: "goto", value:"av"), .init(name:"id", value:String(aid)),
            .init(name:reason.feedback ? "feedback_id" : "reason_id", value:String(reason.id)),
            .init(name:"mobi_app", value:registration.app), .init(name:"build", value:String(registration.build))
        ])
        var request = URLRequest(url: url)
        request.setValue("identify_v1 " + access, forHTTPHeaderField: "Authorization")
        let (data, http) = try await AudioTransport.fetch(request)
        guard http.statusCode == 200, let body = try JSONSerialization.jsonObject(with: data) as? Object,
              body.text("code") == "0" else { throw ClientError("站点未接受此反馈，未改变本机隐藏设置") }
    }
    func settingsRequest(write: Bool, payload: Data, current: Int?, now: Date = Date()) throws -> URLRequest {
        guard scope == .imSettings else { throw ClientError("该授权仅限音频操作") }
        return try request(
            "bilibili.app.im.v1.im/" + (write ? "SetImSettings" : "GetImSettings"), payload: payload,
            current: current, now: now)
    }
    func settings(write: Bool, payload: Data, current: Int?) async throws -> AudioProto {
        let req = try settingsRequest(write: write, payload: payload, current: current)
        let (data, http) = try await AudioTransport.fetch(req)
        return try AudioListenerCall.response(data, http: http)
    }
    func execute(_ call: AudioListenerCall, current: Int?) async throws -> AudioProto {
        let req = try request(call, current: current)
        let (data, http) = try await AudioTransport.fetch(req)
        return try AudioListenerCall.response(data, http: http)
    }
}

/// The QR and Listener transports never share a cookie jar with WebKit, never
/// follow redirects, and never emit server text or credentials into diagnostics.
enum AudioTransport {
    static let limit = 2 * 1024 * 1024
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
    static func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard let url = request.url, url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
            url.query == nil || (url.host == "app.bilibili.com" && ["/x/feed/dislike", "/x/feed/dislike/cancel"].contains(url.path)),
            url.host == "passport.bilibili.com" || url.host == "app.bilibili.com"
        else { throw ClientError("移动接口地址无效") }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url, http.expectedContentLength <= limit else {
                throw AudioProto.malformed
            }
            var data = Data()
            for try await byte in stream {
                guard data.count < limit else { throw AudioProto.malformed }
                data.append(byte)
            }
            try Task.checkCancellation()
            return (data, http)
        } catch let error as ClientError { throw error } catch {
            try Task.checkCancellation()
            throw ClientError("移动接口通信失败，请检查网络后重新核对状态")
        }
    }
}
