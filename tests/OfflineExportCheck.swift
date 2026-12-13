import AVFoundation
import Foundation

/// Pass a temporary fixture folder containing a 60 fps H.264 video.mp4 and audio.m4a.
@main struct OfflineExportCheck {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw ClientError("请提供测试素材文件夹") }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default
        let sandbox = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: sandbox) }
        var video = Video(id: "BV1YRxn6jE6e", title: "本地合成色卡")
        video.cid = 1234
        let item = CachedItem(video: video, part: "测试", quality: "60 帧", separateAudio: true, created: Date())
        let dir = sandbox.appendingPathComponent(item.id, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        for file in item.files {
            try fm.copyItem(at: root.appendingPathComponent(file), to: dir.appendingPathComponent(file))
        }
        try JSONEncoder().encode(item).write(to: dir.appendingPathComponent("entry.json"))
        let result = await OfflineTransfer.movies([item], to: sandbox, from: sandbox)
        guard result.items.count == 1 else { throw ClientError(result.message) }
        let second = await OfflineTransfer.movies([item], to: sandbox, from: sandbox)
        guard second.skipped == 1 && second.items.isEmpty else { throw ClientError("已有视频被覆盖") }
        let asset = AVURLAsset(url: sandbox.appendingPathComponent(item.id + ".mp4"))
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
            try await asset.loadTracks(withMediaType: .audio).count == 1,
            try await track.load(.nominalFrameRate) == 60,
            try await track.load(.naturalSize) == CGSize(width: 3840, height: 2160)
        else { throw ClientError("音轨或视频分辨率、帧率不匹配") }
        print("PASS native passthrough MP4 mux 3840×2160 at 60 fps + audio, existing path skipped")
    }
}
