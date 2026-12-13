import AppKit
import AVFoundation
import Foundation

/// Pass a temporary fixture folder containing a 60 fps H.264 video.mp4 and audio.m4a.
@main struct OfflineExportCheck {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        guard (2...3).contains(CommandLine.arguments.count) else { throw ClientError("请提供测试素材文件夹") }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default
        let sandbox = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: sandbox) }
        var video = Video(id: "BV1YRxn6jE6e", title: "本地合成色卡")
        video.cid = 1234
        let codec = CommandLine.arguments.count == 3 ? CommandLine.arguments[2] : "aac"
        let trackID = ["aac": 30280, "flac": 30251, "eac3": 30250][codec]
        let item = CachedItem(video: video, part: "测试", quality: "60 帧", separateAudio: true, created: Date(),
                              base: sandbox, codecID: 7, audioID: trackID)
        let dir = sandbox.appendingPathComponent(item.id, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        for file in item.files {
            try fm.copyItem(at: root.appendingPathComponent(file), to: dir.appendingPathComponent(file))
        }
        try JSONEncoder().encode(item).write(to: dir.appendingPathComponent("entry.json"))
        let exported = try OfflineTransfer.export([item], to: sandbox, from: sandbox)
        guard let source = exported.items.first, source.codecID == 7, source.audioID == trackID,
              let audio = source.audioFile,
              fm.contentsEqual(atPath: audio.path, andPath: root.appendingPathComponent("audio.m4a").path),
              fm.contentsEqual(atPath: source.videoFile.path, andPath: root.appendingPathComponent("video.mp4").path)
        else { throw ClientError("原始音画或轨道标签有变化") }
        print("PASS raw export byte comparison", codec)
        let engine = VideoEngine()
        defer { engine.close() }
        var snapshot = Object()
        engine.diagnostics = true
        engine.onUpdate = { row in snapshot = row }
        engine.openVideo(source.videoFile.path, audio: audio.path, start: 0, rate: 1, volume: 0, paused: false)
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(20))
            if let error = snapshot["error"] as? String { throw ClientError(error) }
            if snapshot.int("frames") > 10 && !snapshot.text("audio").isEmpty { break }
        }
        guard snapshot.int("frames") > 10, snapshot.text("audio") == codec else {
            throw ClientError("导出后播放的音轨不符 · " + snapshot.text("audio"))
        }
        print("PASS 4K local video and separate", codec, "decoded")
        let result = await OfflineTransfer.movies([item], to: sandbox, from: sandbox)
        if result.items.isEmpty, codec != "aac", result.failures.count == 1 {
            guard !fm.fileExists(atPath: sandbox.appendingPathComponent(item.id + ".mp4").path),
                  result.message.contains("原始音画") else { throw ClientError("合并失败仍产生输出，或未提示原始导出") }
            print("UNAVAILABLE mp4 passthrough", codec, result.message)
            return
        }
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
