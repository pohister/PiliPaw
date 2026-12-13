import SwiftUI

// The signed media addresses come from a single DASH representation. Do not
// forward the account session or persist signed URLs in preferences.
final class LineSample: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let length = 2 * 1024 * 1024
    private var continuation: CheckedContinuation<Double, Error>?
    private var total = 0
    private var accepted = false
    private var started: CFTimeInterval = 0
    func run(_ raw: String) async throws -> Double {
        guard let url = URL(string: raw), url.scheme == "https", url.host != nil else { throw ClientError("媒体地址无效") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        req.setValue("bytes=0-\(Self.length-1)", forHTTPHeaderField: "Range")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        req.setValue(BiliService.agent, forHTTPHeaderField: "User-Agent")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 8
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: req)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { callback in
                continuation = callback
                started = CACurrentMediaTime()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, http.statusCode == 206,
            (1...Int64(Self.length)).contains(response.expectedContentLength),
            http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes 0-") == true
        {
            accepted = true
        }
        completionHandler(accepted ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        total += data.count
        if total > Self.length { dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { continuation = nil }
        if !accepted && task.response != nil {
            continuation?.resume(throwing: ClientError("未提供分段测速"))
        } else if let error {
            continuation?.resume(throwing: error)
        } else if total == 0 || Int64(total) != task.response?.expectedContentLength {
            continuation?.resume(throwing: ClientError("样本长度不符"))
        } else {
            continuation?.resume(returning: Double(total) / max(0.001, CACurrentMediaTime() - started) / 1_000_000)
        }
    }
}

@MainActor final class PlaybackRouteModel: ObservableObject {
    @Published var reading = false
    @Published var samples = [String: String]()
    func test(_ source: Source) async {
        samples = [:]
        for url in source.routes {
            guard !Task.isCancelled else { return }
            do { samples[url] = String(format: "%.2f MB/s", try await LineSample().run(url)) } catch {
                if !Task.isCancelled { samples[url] = error.localizedDescription }
            }
        }
        reading = false
    }
}
struct PlaybackRoutes: View {
    @Environment(\.closePanel) private var closePanel
    @ObservedObject var library: Library
    @ObservedObject var player: Playback
    @StateObject private var model = PlaybackRouteModel()
    @AppStorage("preferredMediaHost") private var preferred = ""
    var body: some View {
        if let source = player.source {
            VStack(alignment: .leading, spacing: 12) {
                Text([source.label, source.codec, source.frameRate + " fps"].joined(separator: " · ")).font(.headline)
                Text("每条线路最多读取 2 MiB，结果包含连接时间。测速会占用带宽。只切换当前视频流，音频和播放进度会保留。").foregroundStyle(.secondary)
                List(source.routes.indices, id: \.self) { i in
                    let url = source.routes[i]
                    let host = URL(string: url)?.host ?? ""
                    HStack {
                        VStack(alignment: .leading) {
                            Text(i == 0 ? "主线路" : "备用线路 \(i)")
                            Text(host).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let result = model.samples[url] { Text(result).monospacedDigit().lineLimit(2) }
                        Button {
                            preferred = preferred == host ? "" : host
                        } label: {
                            Image(systemName: preferred == host ? "star.fill" : "star")
                        }.help("以后有相同域名时优先使用")
                        Button(source.video == url ? "使用中" : "切换") {
                            player.switchQuality(source.usingRoute(url))
                            closePanel()
                        }.disabled(source.video == url)
                    }.padding(.vertical, 6)
                }.hoverButtons(.borderless)
                HStack {
                    Button(model.reading ? "取消测速" : "开始测速") { model.reading.toggle() }
                    if model.reading { ProgressView().controlSize(.small) }
                    Spacer()
                    if !preferred.isEmpty {
                        Text("优先使用 " + preferred).lineLimit(1).font(.caption)
                        Button("清除偏好") { preferred = "" }
                    }
                }
            }.padding().task(id: model.reading) { if model.reading { await model.test(source) } }
        } else {
            ContentUnavailableView("当前没有可测速的线路", systemImage: "network.slash")
        }
    }
}
