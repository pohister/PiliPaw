import AVFoundation
import Foundation

extension OfflineTransfer {
    /// Remux without transcoding. Unsupported codecs stay available via raw export.
    static func movies(_ items: [CachedItem], to folder: URL, from root: URL = CachedItem.root) async -> Result {
        var result = Result()
        for item in items {
            do {
                try item.validate()
                let target = folder.appendingPathComponent(item.id + ".mp4")
                guard !fm.fileExists(atPath: target.path) else {
                    result.skipped += 1
                    continue
                }
                let entry = try Entry(root.appendingPathComponent(item.id, isDirectory: true))
                for track in entry.tracks { try validateMedia(track) }
                let temporary = folder.appendingPathComponent(".PiliPlus-" + UUID().uuidString + ".mp4")
                defer { if fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) } }
                if entry.item.separateAudio {
                    try await mux(video: entry.tracks[0], audio: entry.tracks[1], to: temporary)
                } else {
                    try fm.copyItem(at: entry.tracks[0], to: temporary)
                }
                try fm.moveItem(at: temporary, to: target)
                result.items.append(item)
            } catch {
                result.failures.append(item.id + " · " + error.localizedDescription + "，可选择导出原始音画")
            }
        }
        return result
    }
    private static func mux(video: URL, audio: URL, to destination: URL) async throws {
        let composition = AVMutableComposition()
        for (url, type) in [(video, AVMediaType.video), (audio, AVMediaType.audio)] {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: type).first,
                let output = composition.addMutableTrack(
                    withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw ClientError("系统无法读取缓存音视频轨道") }
            let range = try await track.load(.timeRange)
            try output.insertTimeRange(range, of: track, at: CMTimeMaximum(range.start, .zero))
            if type == .video { output.preferredTransform = try await track.load(.preferredTransform) }
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
            session.supportedFileTypes.contains(.mp4)
        else { throw ClientError("系统不支持该编码的无损合并") }
        try await session.export(to: destination, as: .mp4)
    }
}
