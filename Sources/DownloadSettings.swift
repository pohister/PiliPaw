import SwiftUI

struct DownloadSettings: View {
    @ObservedObject var cache: OfflineCache
    @AppStorage("offlineResume") private var resume = true
    @AppStorage("cacheDanmaku") private var comments = true
    @AppStorage("cacheSubtitles") private var subtitles = true
    @AppStorage("offlineSort") private var sort = "recent"
    private var copy = State(initialValue: true)

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "为 PiliPaw Downloads 文件夹选择保存位置，或直接选择已有的下载文件夹。"
        guard panel.runModal() == .OK, let base = panel.url else { return }
        let folder = ["PiliPaw Downloads", "PiliPlus Downloads"].contains(base.lastPathComponent)
            ? base : base.appending(path: "PiliPaw Downloads", directoryHint: .isDirectory)
        cache.changeDirectory(folder.path, copy: copy.wrappedValue)
    }

    var body: some View {
        Section("下载与续播") {
            Toggle("保存弹幕", isOn: $comments)
            Toggle("保存字幕与章节", isOn: $subtitles)
            Toggle("按分集记住离线进度，看完后重置", isOn: $resume)
            OfflineSortPicker(sort: $sort)
        }
        Section("存储位置") {
            LabeledContent("已完成 \(cache.items.count) 集", value: cache.items.isEmpty ? "0 字节" : ByteCountFormatter.string(
                fromByteCount: cache.items.reduce(0) { $0 + $1.byteCount }, countStyle: .file) + " 媒体文件")
            Text(cache.root.path).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).id("location")
            Toggle("切换时复制当前资料库已完成的下载", isOn: copy.projectedValue).disabled(cache.busy)
            HStack {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([cache.root]) }
                Spacer()
                Button("恢复默认位置") { cache.changeDirectory(nil, copy: copy.wrappedValue) }
                    .disabled(cache.busy || cache.root == OfflineCache.location(nil, suffix: cache.suffix))
                Button("选择新位置…", action: choose).disabled(cache.busy)
            }
            SettingsNote("可选择外置磁盘。原文件与未完成任务留在原目录。目的地有同名冲突时停止复制，原件不会被覆盖。")
            if cache.busy { ProgressView().controlSize(.small) }
            if let text = cache.transferStatus { Text(text).textSelection(.enabled) }
            if let error = cache.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        Section("离线文件") {
            HStack {
                Button("导入缓存…") { cache.transfer() }.id("files")
                Button("导出全部缓存…") { cache.transfer(export: cache.items) }.disabled(cache.items.isEmpty)
                Button("重新扫描") { cache.refreshIndex() }
            }.disabled(cache.busy)
            SettingsNote("支持原版 download 目录和原生版的缓存包。可在离线下载页按分集导出或封装 MP4。")
        }
    }
}
