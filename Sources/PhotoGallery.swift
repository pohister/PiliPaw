import SwiftUI
import UniformTypeIdentifiers

/// Fixed tile frames keep the containing list stable as thumbnails arrive.
/// No nested horizontal scroll view competes with the main vertical gesture.
struct PhotoGrid: View {
    let sources: [String]
    let tile: CGFloat
    var open: ((Int) -> Void)?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tile, maximum: tile), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(sources.indices, id: \.self) { index in
                Button {
                    if let open { open(index) }
                    else { PhotoGallery.open(sources, at: index) }
                } label: {
                    Cover(url: sources[index], width: 400)
                        .frame(width: tile, height: tile).clipShape(.rect(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .hoverButtons(.plain)
                .accessibilityLabel("查看第 \(index + 1) 张图片，共 \(sources.count) 张")
            }
        }
    }
}

@MainActor final class PhotoGallery: ObservableObject {
    let sources: [String]
    @Published private(set) var index: Int
    @Published private(set) var images = [Int: ImageAsset]()
    @Published private(set) var error: String?
    var asset: ImageAsset? { images[index] }
    var image: CGImage? { asset?.poster }

    init(_ sources: [String], at index: Int) {
        self.sources = sources
        self.index = index
    }

    // A gallery stays independent of its originating discussion or post.
    static func open(_ sources: [String], at index: Int, in owner: NSWindow? = nil) {
        guard let owner = owner ?? NSApp.currentEvent?.window ?? NSApp.keyWindow else { return }
        let panel = ReadingPanel()
        let size = owner.screen?.visibleFrame.size ?? owner.frame.size
        let view = PhotoViewer(model: PhotoGallery(sources, at: index)) { [weak panel] in panel?.close() }
            .tint(.bili)
        panel.titleVisibility = .hidden
        panel.present(view, title: "查看图片", kind: "gallery",
                      size: CGSize(width: min(1060, size.width - 80), height: min(820, size.height - 100)), in: owner)
    }

    func select(_ newIndex: Int) {
        error = nil
        images = images.filter { abs($0.key - newIndex) <= 1 }
        index = newIndex
    }

    func load() async {
        let requested = index
        error = nil
        if image == nil {
            do {
                let result = try await ImageStore.shared.loadAsset(sources[requested], width: nil)
                guard !Task.isCancelled, index == requested else { return }
                images[requested] = result
            } catch {
                if !Task.isCancelled && index == requested { self.error = error.localizedDescription }
                return
            }
        }
        // Decode only the immediate neighbors, after the current photo is ready.
        async let previous: Void = prepare(requested - 1)
        async let next: Void = prepare(requested + 1)
        _ = await (previous, next)
    }

    private func prepare(_ target: Int) async {
        guard sources.indices.contains(target), images[target] == nil else { return }
        do {
            let result = try await ImageStore.shared.loadAsset(sources[target], width: nil)
            if !Task.isCancelled && abs(index - target) <= 1 { images[target] = result }
        } catch {
            // Only the selected photo can show an error in the viewer.
            if !Task.isCancelled { NSLog("Gallery preload failed (%ld)", (error as NSError).code) }
        }
    }
}

private struct PhotoViewer: View {
    @ObservedObject var model: PhotoGallery
    let close: () -> Void

    var body: some View {
        PhotoSurface(model: model)
            .task(id: model.index) { await model.load() }
            .overlay {
                if let error = model.error {
                    Text(error + " · ⌘R 重试").foregroundStyle(.secondary).allowsHitTesting(false)
                } else if model.image == nil {
                    ProgressView().controlSize(.small).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                Text("\(model.index + 1) / \(model.sources.count)")
                    .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(.black.opacity(0.58), in: .capsule)
                    .padding(.bottom, 14).allowsHitTesting(false)
            }
            .onExitCommand(perform: close)
            .preference(key: PanelControls.self, value: .init(refresh: {
                if model.error != nil { Task { await model.load() } }
            }))
    }
}

private struct PhotoSurface: NSViewRepresentable {
    @ObservedObject var model: PhotoGallery

    func makeNSView(context: Context) -> PhotoCanvas { PhotoCanvas(model) }
    func updateNSView(_ view: PhotoCanvas, context: Context) { view.positionImages() }
}

// Keep both images on the same moving layer. Only a completed gesture changes
// the selected index, so a reversal can still bring the original image back.
final class PhotoCanvas: NSView {
    private let model: PhotoGallery
    private let strip = CALayer()
    private let photo = CALayer()
    private var displayed: ImageAsset?
    private var playback: Task<Void, Never>?
    deinit { playback?.cancel() }
    #if CONTRACT_CHECK
        var displayedBitmap: CGImage? { photo.contents.map { $0 as! CGImage } }
    #endif
    private let neighbor = CALayer()
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var dragStart: CGPoint?
    private var travel = CGPoint.zero
    private var slide: CGFloat = 0
    private enum Direction { case undecided, vertical, horizontal, finished }
    private var direction = Direction.undecided

    init(_ model: PhotoGallery) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        strip.anchorPoint = .zero
        layer?.addSublayer(strip)
        for item in [photo, neighbor] {
            item.minificationFilter = .trilinear
            strip.addSublayer(item)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if strip.bounds.size != bounds.size {
            slide = 0
            strip.removeAllAnimations()
            neighbor.contents = nil
        }
        positionImages()
    }

    private func fitted(_ image: CGImage, zoom: CGFloat = 1) -> CGSize {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(bounds.width / width, bounds.height / height) * zoom
        return CGSize(width: width * scale, height: height * scale)
    }

    private var panLimit: CGPoint {
        guard let image = model.image else { return .zero }
        let size = fitted(image, zoom: zoom)
        return CGPoint(x: max(0, (size.width - bounds.width) / 2),
                       y: max(0, (size.height - bounds.height) / 2))
    }

    func positionImages() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        strip.bounds = bounds
        strip.position = CGPoint(x: slide, y: 0)
        if displayed !== model.asset {
            playback?.cancel()
            displayed = model.asset
            photo.contents = model.image
            if let file = displayed?.animation {
                playback = Task { [weak self] in
                    await file.play(visible: { self?.canAnimateImage == true }) { image in
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self?.photo.contents = image
                        CATransaction.commit()
                    }
                }
            }
        }
        if let image = model.image {
            let size = fitted(image, zoom: zoom)
            let limit = panLimit
            offset.x = min(limit.x, max(-limit.x, offset.x))
            offset.y = min(limit.y, max(-limit.y, offset.y))
            photo.frame = CGRect(x: bounds.midX - size.width / 2 + offset.x,
                                 y: bounds.midY - size.height / 2 + offset.y,
                                 width: size.width, height: size.height)
        }
        if slide != 0 {
            let step = slide < 0 ? 1 : -1
            let image = model.images[model.index + step]?.poster
            if (neighbor.contents as AnyObject?) !== image { neighbor.contents = image }
            if let image {
                let size = fitted(image)
                neighbor.frame = CGRect(x: bounds.midX + CGFloat(step) * bounds.width - size.width / 2,
                                        y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            }
        }
    }

    private func settle(cancelled: Bool) {
        guard slide != 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var distance = slide
        if !cancelled && abs(slide) >= 36 {
            let step = slide < 0 ? 1 : -1
            let page = CGFloat(step) * bounds.width
            // Rebase at the selected image without moving either image on screen.
            neighbor.contents = photo.contents
            neighbor.frame = photo.frame.offsetBy(dx: -page, dy: 0)
            distance += page
            model.select(model.index + step)
            zoom = 1
            offset = .zero
        }
        slide = 0
        positionImages()
        guard distance != 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let animation = CABasicAnimation(keyPath: "position.x")
        animation.fromValue = distance
        animation.toValue = 0
        animation.duration = 0.17
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        strip.add(animation, forKey: "page")
    }

    func keyAction(_ key: BrowseKey, repeated: Bool) -> Bool {
        guard !repeated || key == .larger || key == .smaller || key == .left || key == .right else { return true }
        switch key {
        case .left, .right:
            let next = model.index + (key == .right ? 1 : -1)
            guard model.sources.indices.contains(next) else { return true }
            strip.removeAllAnimations()
            slide = 0
            direction = .finished
            model.select(next)
            fit()
        case .reset: fit()
        case .larger, .smaller:
            zoom(by: key == .larger ? 1.25 : 0.8, around: CGPoint(x: bounds.midX, y: bounds.midY))
        case .copyImage:
            guard let image = model.image else { NSSound.beep(); return true }
            NSPasteboard.general.clearContents()
            if let file = model.asset?.animation {
                NSPasteboard.general.setData(file.data, forType: NSPasteboard.PasteboardType(file.type.identifier))
            } else {
                NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: .zero)])
            }
        case .saveImage:
            guard let image = model.image, let window else { NSSound.beep(); return true }
            let dialog = NSSavePanel()
            let file = model.asset?.animation
            let type = file?.type ?? .png
            dialog.allowedContentTypes = [type]
            dialog.nameFieldStringValue = "PiliPlus-\(model.index + 1)." + (type.preferredFilenameExtension ?? "png")
            dialog.beginSheetModal(for: window) { result in
                guard result == .OK, let destination = dialog.url else { return }
                Task {
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            if let file {
                                try file.data.write(to: destination, options: .atomic)
                                return
                            }
                            guard let writer = CGImageDestinationCreateWithURL(destination as CFURL,
                                    UTType.png.identifier as CFString, 1, nil) else { throw ClientError("无法创建图片文件") }
                            CGImageDestinationAddImage(writer, image, nil)
                            guard CGImageDestinationFinalize(writer) else { throw ClientError("图片保存失败") }
                        }.value
                    } catch { NSApp.presentError(error) }
                }
            }
        default: return false
        }
        return true
    }

    private func fit() {
        zoom = 1
        offset = .zero
        dragStart = nil
        positionImages()
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    private func zoom(by factor: CGFloat, around point: CGPoint) {
        guard model.image != nil else { return }
        let newZoom = min(6, max(0.25, zoom * factor))
        // Keep the pinched image pixel under the pointer.
        let ratio = newZoom / zoom
        offset.x = offset.x * ratio + (point.x - bounds.midX) * (1 - ratio)
        offset.y = offset.y * ratio + (point.y - bounds.midY) * (1 - ratio)
        zoom = newZoom
        positionImages()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            fit()
        } else {
            dragStart = event.locationInWindow
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let point = event.locationInWindow
        offset.x += point.x - start.x
        offset.y += point.y - start.y
        dragStart = point
        positionImages()
    }
    override func mouseUp(with event: NSEvent) { dragStart = nil }

    override func scrollWheel(with event: NSEvent) {
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if !event.momentumPhase.isEmpty || event.phase.isEmpty {
            // Momentum may finish panning but cannot carry a swipe across pages.
            if zoom > 1, slide == 0 {
                offset.x += dx
                offset.y -= dy
                positionImages()
            }
            return
        }
        if event.phase.contains(.began) {
            direction = .undecided
            travel = .zero
            strip.removeAnimation(forKey: "page")
        }
        if event.phase.contains(.cancelled) || event.phase.contains(.ended) {
            settle(cancelled: event.phase.contains(.cancelled))
            direction = .finished
            return
        }
        if direction == .finished { return }
        if direction == .undecided {
            travel.x += dx
            travel.y += dy
            guard max(abs(travel.x), abs(travel.y)) >= 4 else { return }
            dx = travel.x
            dy = travel.y
            direction = abs(dx) > abs(dy) * 1.3 ? .horizontal : .vertical
        }
        offset.y -= dy
        offset.x += dx
        if direction == .horizontal {
            // Pan to the edge first. Only the excess distance turns a page.
            let x = offset.x + slide
            let limit = panLimit.x
            offset.x = min(limit, max(-limit, x))
            let excess = x - offset.x
            let target = model.index + (excess < 0 ? 1 : -1)
            slide = model.sources.indices.contains(target) ? min(bounds.width, max(-bounds.width, excess)) : 0
        }
        positionImages()
    }
}
