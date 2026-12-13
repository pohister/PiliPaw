import AVFoundation
import SwiftUI

private final class SocialVoiceRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
private enum VoiceDownload {
    static func load(_ url: URL) async throws -> Data {
        guard SocialMessageCard.image(url.absoluteString) != nil else { throw ClientError("不允许加载站外音频") }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 25
        let transport = URLSession(configuration: config, delegate: SocialVoiceRedirect(), delegateQueue: nil)
        defer { transport.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("https://message.bilibili.com/", forHTTPHeaderField: "Referer")
        let (stream, response) = try await transport.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ClientError("语音下载失败") }
        let limit = 8 * 1024 * 1024
        guard response.expectedContentLength <= limit else { throw ClientError("语音附件过大") }
        var bytes = Data()
        for try await byte in stream {
            if bytes.count >= limit { throw ClientError("语音附件过大") }
            bytes.append(byte)
        }
        return bytes
    }
}
@MainActor private final class VoiceMessagePlayer: ObservableObject {
    @Published var error: String?
    @Published var active = false
    private var task: Task<Void, Never>?
    private var player: AVAudioPlayer?
    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        active = false
    }
    func play(_ url: URL) {
        if active {
            stop()
            return
        }
        error = nil
        active = true
        task = Task {
            do {
                let bytes = try await VoiceDownload.load(url)
                try Task.checkCancellation()
                let audio = try AVAudioPlayer(data: bytes)
                guard audio.play() else { throw ClientError("无法播放语音") }
                player = audio
                while audio.isPlaying { try await Task.sleep(for: .milliseconds(150)) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { stop() }
        }
    }
}
struct SocialVoiceButton: View {
    @StateObject private var player = VoiceMessagePlayer()
    let url: URL
    var body: some View {
        Button(player.active ? "停止" : "播放语音", systemImage: player.active ? "stop.fill" : "waveform") {
            player.play(url)
        }
        .onDisappear { player.stop() }
        if let error = player.error { Text(error).font(.caption).foregroundStyle(.red) }
    }
}
