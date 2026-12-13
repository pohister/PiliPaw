import SwiftUI

// Read only the site's contact sheet. No Playback, player session, or history entry.
@MainActor final class GridFilmstrip: ObservableObject {
    @Published var image: CGImage?
    @Published var status = "正在读取预览…"

    func load(_ video: Video, api: BiliService = .shared) async {
        image = nil
        status = "正在读取预览…"
        guard video.id.hasPrefix("BV") || video.season else {
            status = "封面预览"
            return
        }
        do {
            var id = video.id
            var cid = video.cid
            if cid == 0 || video.season || video.partIndex != nil {
                let detail = try await video.season ? api.seriesDetail(video) : api.detail(id)
                try Task.checkCancellation()
                let part = video.partIndex.flatMap { p in
                    p > 0 && p <= detail.parts.count ? detail.parts[p - 1] : nil
                } ?? detail.parts.first { $0.id == detail.video.cid || $0.id == cid } ?? detail.parts.first
                guard let part else { throw ClientError("没有可用分集") }
                cid = part.id
                id = part.bvid ?? id
            }
            guard id.hasPrefix("BV"), let sheet = try await api.preview(id, cid) else {
                status = "该视频未提供预览帧"
                return
            }
            let frames = PreviewFrames()
            // Sample up to 12 tiles from one sprite. A long preview still downloads just one image.
            let count = min(sheet.columns * sheet.rows, sheet.times.count)
            var index = 0
            while !Task.isCancelled {
                guard let frame = try await frames.frame(sheet, index: index) else {
                    throw ClientError("预览帧不可用")
                }
                try Task.checkCancellation()
                image = frame
                status = clockText(Double(sheet.times[index]))
                if count == 1 { break }
                try await Task.sleep(for: .milliseconds(650))
                index += max(1, (count + 11) / 12)
                if index >= count { index = 0 }
            }
        } catch {
            if !Task.isCancelled { status = "预览不可用 · " + error.localizedDescription }
        }
    }
}

struct GridQuickLook: View {
    let video: Video
    let close: () -> Void
    let open: () -> Void
    @StateObject private var preview = GridFilmstrip()

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(video.title).font(.headline).lineLimit(1)
                    Spacer()
                    Button("关闭预览", systemImage: "xmark.circle.fill", action: close)
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.title3).help("关闭预览（Esc）")
                }
                Rectangle().fill(.black)
                    .overlay {
                        if let image = preview.image {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                        } else {
                            Cover(url: video.cover)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 10))
                    .onTapGesture(perform: open)
                HStack {
                    Text(preview.status).monospacedDigit().lineLimit(1).foregroundStyle(.secondary)
                    Spacer()
                    Button("打开视频", systemImage: "play.fill", action: open).help("打开视频")
                }
            }
            .padding(16).frame(maxWidth: 540, maxHeight: 372)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
            .padding(16)
        }
        .task(id: video.id) { await preview.load(video) }
    }
}

struct GridActions: View {
    let manageLabel: String
    let manageIcon: String
    let manage: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            action(manageLabel, manageIcon, .accentColor, manage)
            action("移除", "trash", .red, remove)
        }
    }

    private func action(_ name: String, _ image: String, _ color: Color, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: 6) {
                Image(systemName: image).font(.title3)
                Text(name).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.white).background(color)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
