import ImageIO
import SwiftUI

struct PreviewSheet {
    let images: [String]
    let times: [Int]
    let columns: Int
    let rows: Int
    init?(_ data: Object) {
        guard let images = data["image"] as? [String], !images.isEmpty, let index = data["index"] as? [Int],
            !index.isEmpty,
            (1...100).contains(data.int("img_x_len")), (1...100).contains(data.int("img_y_len"))
        else { return nil }
        self.images = images.map(https)
        times = index
        columns = data.int("img_x_len")
        rows = data.int("img_y_len")
    }
    func index(_ time: Double) -> Int {
        var left = 0
        var right = times.count
        while left < right {
            let mid = (left + right) / 2
            if Double(times[mid]) <= time { left = mid + 1 } else { right = mid }
        }
        return min(max(0, left - 1), columns * rows * images.count - 1)
    }
    func tile(_ index: Int, width: Int, height: Int) -> CGRect {
        let w = width / columns
        let h = height / rows
        return CGRect(x: index % columns * w, y: index / columns % rows * h, width: w, height: h)
    }
}

extension BiliService {
    func preview(_ bvid: String, _ cid: Int) async throws -> PreviewSheet? {
        let data = try await request(
            "/x/player/videoshot", ["bvid": bvid, "cid": String(cid), "index": "1"],
            referer: "https://www.bilibili.com/video/" + bvid
        ).object("data")
        return PreviewSheet(data)
    }
    func energy(_ bvid: String, aid: Int, cid: Int) async throws -> [Double] {
        var link = URLComponents(string: "https://bvc.bilivideo.com/pbp/data")!
        link.queryItems = ["aid": String(aid), "cid": String(cid), "bvid": bvid, "r": "loader"].map {
            URLQueryItem(name: $0.key, value: $0.value)
        }
        var req = URLRequest(url: link.url!, timeoutInterval: 10)
        req.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        req.setValue("https://www.bilibili.com/video/" + bvid, forHTTPHeaderField: "Referer")
        let (raw, response) = try await session.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
            let root = try JSONSerialization.jsonObject(with: raw) as? Object
        else { throw ClientError("高能进度数据不可用") }
        let data = root.items("modules").first?.object("params").object("data") ?? root
        let values = (data.object("events")["default"] as? [NSNumber] ?? []).map(\.doubleValue)
        guard let maxValue = values.max(), maxValue > 0 else { return [] }
        return values.map { max(0, $0 / maxValue) }
    }
}
actor PreviewFrames {
    private var url = ""
    private var bitmap: CGImage?
    func frame(_ sheet: PreviewSheet, index: Int) async throws -> CGImage? {
        let path = sheet.images[index / (sheet.columns * sheet.rows)]
        if url != path {
            guard let location = URL(string: path), location.scheme == "https" else { throw ClientError("预览图地址无效") }
            var req = URLRequest(url: location, timeoutInterval: 10)
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            let (data, response) = try await URLSession.shared.data(for: req)
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                let decoded = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4096,
                        kCGImageSourceShouldCacheImmediately: true,
                    ] as CFDictionary)
            else { throw ClientError("无法读取预览图") }
            url = path
            bitmap = decoded
        }
        guard let bitmap else { return nil }
        return bitmap.cropping(to: sheet.tile(index, width: bitmap.width, height: bitmap.height))
    }
}

@MainActor final class PlaybackProgress: ObservableObject {
    @Published var preview: PreviewSheet?
    @Published var energy = [Double]()
    @Published var x: Double?
    @Published var bitmap: CGImage?
    @Published var issue: String?
    let frames = PreviewFrames()
    private var fetch: Task<Void, Never>?
    private var energyFetch: Task<Void, Never>?
    private var picture: Task<Void, Never>?
    private var last: Int?
    func reset() {
        fetch?.cancel()
        energyFetch?.cancel()
        picture?.cancel()
        x = nil
        preview = nil
        energy = []
        bitmap = nil
        last = nil
        issue = nil
    }
    func load(_ bv: String, aid: Int, cid: Int) {
        reset()
        let d = UserDefaults.standard
        fetch = Task {
            if d.object(forKey: "seekPreview") as? Bool ?? true {
                do {
                    let sheet = try await BiliService.shared.preview(bv, cid)
                    try Task.checkCancellation()
                    preview = sheet
                } catch { if !Task.isCancelled { issue = "预览 · " + error.localizedDescription } }
            }
        }
        if d.bool(forKey: "showEnergy") {
            energyFetch = Task {
                do {
                    let curve = try await BiliService.shared.energy(bv, aid: aid, cid: cid)
                    try Task.checkCancellation()
                    energy = curve
                } catch { if !Task.isCancelled { issue = "高能进度 · " + error.localizedDescription } }
            }
        }
    }
    func point(_ fraction: Double?, duration: Double) {
        x = fraction
        guard let fraction, let sheet = preview else { return }
        let index = sheet.index(duration * fraction)
        guard index != last else { return }
        last = index
        picture?.cancel()
        picture = Task {
            do {
                try await Task.sleep(for: .milliseconds(45))
                let frame = try await frames.frame(sheet, index: index)
                try Task.checkCancellation()
                bitmap = frame
            } catch {
                if !Task.isCancelled {
                    bitmap = nil
                    issue = error.localizedDescription
                }
            }
        }
    }
}

struct ScrubBar: View {
    let player: Playback
    @ObservedObject var clock: PlayClock
    @ObservedObject var progress: PlaybackProgress
    @AppStorage("seekPreview") var previews = true
    @AppStorage("showEnergy") var showEnergy = false
    var body: some View {
        GeometryReader { box in
            let width = max(1, box.size.width)
            let length = max(1, clock.duration)
            Slider(
                value: Binding(
                    get: { clock.seeking ?? clock.time },
                    set: {
                        clock.seeking = $0
                        progress.point($0 / length, duration: length)
                    }), in: 0...length,
                onEditingChanged: { editing in
                    player.scrub(editing)
                    if !editing { progress.point(nil, duration: length) }
                }
            ).controlSize(.small).tint(.bili).accessibilityLabel("播放进度")
                .background(alignment: .top) {
                    if showEnergy && progress.energy.count > 1 {
                        let values = progress.energy
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 0))
                            for (index, value) in values.enumerated() {
                                path.addLine(
                                    to: CGPoint(x: width * Double(index) / Double(values.count - 1), y: -value * 24))
                            }
                            path.addLine(to: CGPoint(x: width, y: 0))
                            path.closeSubpath()
                        }.fill(Color.bili.opacity(0.65)).allowsHitTesting(false)
                    }
                }
                .onContinuousHover { event in
                    if case .active(let location) = event {
                        progress.point(min(max(0, location.x / width), 1), duration: length)
                    } else if clock.seeking == nil {
                        progress.point(nil, duration: length)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let x = progress.x {
                        VStack(spacing: 4) {
                            if previews, let bitmap = progress.bitmap {
                                Image(decorative: bitmap, scale: 1).resizable().aspectRatio(contentMode: .fit).frame(
                                    width: 150, height: 86
                                ).clipShape(.rect(cornerRadius: 7))
                            }
                            Text(clockText(x * length)).monospacedDigit().font(.caption.bold())
                        }.frame(width: 152).padding(6).background(.black.opacity(0.78), in: .rect(cornerRadius: 11))
                            .offset(x: min(max(0, width * x - 82), max(0, width - 164)), y: -24).allowsHitTesting(
                                false)
                    }
                }
        }.frame(height: 15)
            .onDisappear { progress.point(nil, duration: clock.duration) }
            .onChange(of: showEnergy) { _, _ in player.loadPreview() }
            .onChange(of: previews) { _, _ in player.loadPreview() }
    }
}
