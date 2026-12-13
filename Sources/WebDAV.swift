import Security
import SwiftUI

enum BackupLocation: String, Codable, CaseIterable, Identifiable {
    case file = "指定文件"
    case native = "原生版"
    case desktop = "旧版桌面"
    case phone = "旧版手机"
    case pad = "旧版平板"
    var id: String { rawValue }
    var writable: Bool { self == .file || self == .native }
    var filename: String {
        switch self {
        case .file: return ""
        case .native: return "piliplus_settings_native_macos.json"
        case .desktop: return "piliplus_settings_desktop.json"
        case .phone: return "piliplus_settings_phone.json"
        case .pad: return "piliplus_settings_pad.json"
        }
    }
}

struct WebDAVTarget {
    let base: URL
    let folders: [URL]
    let file: URL
    let location: BackupLocation
    init(address: String, directory: String, location: BackupLocation) throws {
        guard let raw = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), raw.scheme == "https",
            raw.host != nil,
            raw.user == nil, raw.password == nil, raw.fragment == nil, raw.query == nil
        else { throw ClientError("请输入不含凭据和查询参数的 HTTPS 地址") }
        self.location = location
        if location == .file {
            guard !raw.hasDirectoryPath, !raw.lastPathComponent.isEmpty else { throw ClientError("请填写包含文件名的地址") }
            base = raw.deletingLastPathComponent()
            file = raw
            folders = []
        } else {
            base = raw
            var current = raw
            var paths = [URL]()
            let pieces = directory.split(separator: "/").map(String.init) + ["PiliPlus"]
            guard pieces.count <= 24 else { throw ClientError("备份目录过深") }
            for part in pieces {
                guard part != "..", part != ".", !part.contains("\\"), !part.contains("%") else {
                    throw ClientError("请使用普通的目录名")
                }
                current.appendPathComponent(part, isDirectory: true)
                paths.append(current)
            }
            file = current.appendingPathComponent(location.filename)
            folders = paths
        }
    }
    enum Action {
        case check, download
        case upload(Data)
    }
    func perform(_ action: Action, session: URLSession, username: String, password: String) async throws -> Data {
        func send(_ method: String, _ url: URL, body: Data? = nil) async throws -> (Data, Int) {
            try Task.checkCancellation()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
            request.httpMethod = method
            if !username.isEmpty {
                request.setValue(
                    "Basic " + Data((username + ":" + password).utf8).base64EncodedString(),
                    forHTTPHeaderField: "Authorization")
            }
            if method == "PROPFIND" { request.setValue("0", forHTTPHeaderField: "Depth") }
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let (data, response) = try await session.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode,
                (200..<300).contains(status) || (method == "PROPFIND" && status == 404)
            else {
                throw ClientError(
                    "WebDAV " + method + " 失败 · HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
            }
            try Task.checkCancellation()
            return (data, status)
        }
        switch action {
        case .check:
            guard try await send("PROPFIND", base).1 != 404 else { throw ClientError("WebDAV 根目录不存在") }
            return Data()
        case .download: return try await send("GET", file).0
        case .upload(let data):
            guard location.writable else { throw ClientError("原版设置文件只允许读取") }
            for folder in folders {
                if try await send("PROPFIND", folder).1 == 404 { _ = try await send("MKCOL", folder) }
            }
            return try await send("PUT", file, body: data).0
        }
    }
}

@MainActor final class DAVForm: ObservableObject {
    @Published var location = BackupLocation.file
    @Published var address = ""
    @Published var directory = ""
    @Published var user = ""
    @Published var password = ""
    func target() throws -> WebDAVTarget {
        try WebDAVTarget(address: address, directory: directory, location: location)
    }
    // Store a complete, user-approved profile as a single keychain item so
    // saved credentials can never be silently redirected by imported settings.
    private var key: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.piliplus.native.mac.webdav",
            kSecAttrAccount as String: "backup",
        ]
    }
    struct Profile: Codable {
        let address, directory, user, password: String
        let location: BackupLocation
    }
    func process(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw ClientError("钥匙串 · " + ((SecCopyErrorMessageString(status, nil) as String?) ?? String(status)))
        }
    }
    func store() throws {
        _ = try target()
        let data = try JSONEncoder().encode(
            Profile(address: address, directory: directory, user: user, password: password, location: location))
        let attrs = [kSecValueData as String: data]
        let status = SecItemUpdate(key as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            try process(SecItemAdd(key.merging(attrs) { _, v in v } as CFDictionary, nil))
        } else {
            try process(status)
        }
    }
    func retrieve() throws {
        var query = key
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &data)
        if status == errSecItemNotFound { throw ClientError("没有已保存的 WebDAV 配置") }
        try process(status)
        guard let bytes = data as? Data else { throw ClientError("钥匙串配置格式无效") }
        let profile = try JSONDecoder().decode(Profile.self, from: bytes)
        address = profile.address
        directory = profile.directory
        user = profile.user
        password = profile.password
        location = profile.location
    }
    func erase() throws {
        let status = SecItemDelete(key as CFDictionary)
        if status != errSecItemNotFound { try process(status) }
        password = ""
    }
}
