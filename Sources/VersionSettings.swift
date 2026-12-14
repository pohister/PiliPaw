import SwiftUI
import UniformTypeIdentifiers

struct NativeRelease: Codable {
    static let bundleID = "local.piliplus.native.mac"
    let bundle: String
    let version: String
    let build: Int
    var page: URL?
    var label: String { "\(version)（\(build)）" }

    static func webURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }
    func checked() throws -> Self {
        guard bundle == Self.bundleID, build > 0, version.range(of: #"^[0-9]+(\.[0-9]+){1,3}$"#, options: .regularExpression) != nil,
              page.map(Self.webURL) != false else { throw ClientError("不是可用的 PiliPaw 版本信息") }
        return self
    }
    static func info(_ dict: [String: Any]) throws -> Self {
        guard let bundle = dict["CFBundleIdentifier"] as? String, let version = dict["CFBundleShortVersionString"] as? String,
              let code = dict["CFBundleVersion"] as? String, let build = Int(code) else { throw ClientError("无法读取版本信息") }
        return try Self(bundle: bundle, version: version, build: build).checked()
    }
    static func fetch(_ address: String) async throws -> Self {
        guard let url = URL(string: address), webURL(url) else { throw ClientError("请填写不含登录凭据的 HTTPS 地址") }
        let session = URLSession(configuration: .ephemeral, delegate: BackupTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ClientError("读取清单失败，请核对地址和站点响应") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 64 * 1024 else { throw ClientError("发布清单过大") }
            data.append(byte)
        }
        return try JSONDecoder().decode(Self.self, from: data).checked()
    }
}

struct VersionSettings: View {
    @AppStorage("nativeReleaseFeed") private var address = ""
    @StateObject private var model = Model()
    @MainActor private final class Model: ObservableObject {
        @Published var release: NativeRelease?
        @Published var error: String?
        @Published var busy = false
        var current: NativeRelease? { try? NativeRelease.info(Bundle.main.infoDictionary ?? [:]) }
        func compare(_ read: @escaping () async throws -> NativeRelease) {
            busy = true
            release = nil
            error = nil
            Task {
                defer { busy = false }
                do { release = try await read() } catch { self.error = error.localizedDescription }
            }
        }
    }
    var body: some View {
        Section("关于本机版本") {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text("PiliPaw").font(.headline)
                    Text(model.current?.label ?? "开发构建").foregroundStyle(.secondary).textSelection(.enabled)
                    Link("GitHub 项目主页", destination: URL(string: "https://github.com/pohister/PiliPaw")!)
                }
                Spacer()
                Button("对比本地应用…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.applicationBundle]
                    guard panel.runModal() == .OK, let file = panel.url else { return }
                    model.compare {
                        let data = try Data(contentsOf: file.appending(path: "Contents/Info.plist"))
                        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
                        return try NativeRelease.info(plist as? [String: Any] ?? [:])
                    }
                }
            }
        }
        Section("手动检查更新") {
            TextField("PiliPaw 发布清单", text: $address, prompt: Text("https://…/release.json"))
                .onChange(of: address) { model.release = nil; model.error = nil }
            SettingsNote("此构建未预设更新服务器。只填写你信任的 PiliPaw 版本清单。仅在你检查时访问，不携带登录信息，不会自动下载或安装。")
            Button("检查更新") {
                let url = address
                model.compare { try await NativeRelease.fetch(url) }
            }.disabled(address.isEmpty)
            if model.busy { ProgressView().controlSize(.small) }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if let item = model.release {
                LabeledContent("目标版本", value: item.label)
                if let current = model.current {
                    Text(item.build > current.build ? "发现较新的构建" : item.build == current.build ? "构建号相同" : "当前构建更新")
                }
                if let page = item.page { Link("查看发布页 · " + (page.host ?? ""), destination: page) }
            }
        }.disabled(model.busy)
    }
}
