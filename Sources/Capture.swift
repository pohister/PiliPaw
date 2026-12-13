import SwiftUI
import UniformTypeIdentifiers

extension Playback {
    func capture(_ gif: Bool, library: Library) {
        guard !recording, let engine else { return }
        recording = true
        if gif { library.flash("正在截取 3 秒动图") }
        let title = video.title.replacingOccurrences(of: "/", with: "-")
        let time = Int(clock.time)
        Task {
            defer { recording = false }
            do {
                let data = try await FrameCapture().collect(engine: engine, animated: gif)
                let save = NSSavePanel()
                save.allowedContentTypes = gif ? [.gif] : [.png]
                save.nameFieldStringValue = String(title.prefix(66)) + "-\(time)s." + (gif ? "gif" : "png")
                if save.runModal() == .OK, let url = save.url {
                    try data.write(to: url, options: .atomic)
                    library.flash("已保存 \(url.lastPathComponent)")
                }
            } catch { library.flash(error.localizedDescription) }
        }
    }
}
