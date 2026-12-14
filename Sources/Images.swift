import ImageIO
import SwiftUI

/// Coalesce visible requests, cancel a download only after its last consumer leaves.
@MainActor final class ImageStore {
    static let shared = ImageStore()
    #if CONTRACT_CHECK
        static var fixture: URLProtocol.Type?
    #endif
    private let cache = NSCache<NSString, ImageAsset>()
    // Each gallery already retains its visible photo and both neighbors.
    // Share those originals across open windows without pinning them after close.
    private let originals = NSMapTable<NSString, ImageAsset>.strongToWeakObjects()
    private let picturePreviews = NSMapTable<NSString, ImageAsset>.strongToWeakObjects()
    private let session: URLSession
    private var flights = [String: Flight]()
    private var previews = [Task<Void, Never>]()
    private final class Flight {
        var waiters = 0
        var task: Task<ImageAsset, Error>
        init(_ task: Task<ImageAsset, Error>) { self.task = task }
    }
    private let decoder: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PiliPlus.ThumbnailDecoder"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 3
        return queue
    }()

    init() {
        cache.totalCostLimit = 192 * 1024 * 1024
        cache.countLimit = 1600
        let config = URLSessionConfiguration.default
        #if SCROLL_CHECK
            config.protocolClasses = [ScrollFixture.self]
        #elseif CONTRACT_CHECK
            if let fixture = Self.fixture { config.protocolClasses = [fixture] }
        #endif
        config.httpAdditionalHeaders = ["Referer": "https://www.bilibili.com/", "User-Agent": BiliService.agent]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 14
        config.urlCache = URLCache(memoryCapacity: 12 * 1024 * 1024, diskCapacity: 240 * 1024 * 1024)
        #if SCROLL_CHECK
            if CommandLine.arguments.contains("--cold") {
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
                config.urlCache = nil
            }
        #endif
        session = URLSession(configuration: config)
    }

    static func url(_ source: String, width: Int?) throws -> URL {
        guard var url = URL(string: https(source)), url.scheme == "https" else { throw ClientError("图片地址无效") }
        if let width, let host = url.host, host.hasSuffix(".hdslb.com"), !url.path.contains("@"),
            url.query == nil, ["jpg", "jpeg", "webp", "png"].contains(url.pathExtension.lowercased()),
            let scaled = URL(string: url.absoluteString + "@\(width)w_85q.webp")
        {
            url = scaled
        }
        return url
    }
    // Feed layers use the original decoded bitmap. Do not round-trip it through
    // NSImage on the main thread when a batch of covers arrives together.
    func cachedBitmap(_ key: String) -> CGImage? {
        cachedAsset(key)?.poster
    }
    func cachedAsset(_ source: String, width: Int, use: ImageAsset.Use) -> ImageAsset? {
        cachedAsset(source + "@\(width)" + use.rawValue)
    }
    func galleryPreview(_ source: String) -> ImageAsset? {
        picturePreviews.object(forKey: source as NSString) ?? cachedAsset(source, width: 400, use: .album)
            ?? cachedAsset(source, width: 400, use: .still)
    }
    func cachedOriginal(_ source: String) -> ImageAsset? { cachedAsset(source + "@original") }
    private func cachedAsset(_ key: String) -> ImageAsset? {
        cache.object(forKey: key as NSString) ?? originals.object(forKey: key as NSString)
    }
    #if CONTRACT_CHECK
        func seedOriginal(_ image: CGImage, source: String, width: Int? = nil) {
            cache.setObject(ImageAsset(image), forKey: (source + "@" + (width.map(String.init) ?? "original")) as NSString)
        }
    #endif
    // Share the visible cells' cache and downloads. Limit speculation to two
    // concurrent readers so current covers still get priority on a slow link.
    func prefetch(_ videos: [Video], width: Int) -> [Task<Void, Never>] {
        for preview in previews { preview.cancel() }
        let sources = videos.prefix(8).map(\.cover).filter { !$0.isEmpty }
        previews = (0..<min(2, sources.count)).map { lane in
            Task(priority: .utility) {
                for i in stride(from: lane, to: sources.count, by: 2) {
                    guard !Task.isCancelled else { return }
                    do { _ = try await loadBitmap(sources[i], width: width) }
                    catch is CancellationError { return }
                    catch let error as URLError where error.code == .cancelled && Task.isCancelled { return }
                    catch {
                        // A failed preview never poisons the cache or prevents
                        // the cell from issuing its own visible request.
                        NSLog("Cover prefetch failed (%ld)", (error as NSError).code)
                    }
                }
            }
        }
        return previews
    }
    // Keep the old recommendations visible while the first screen decodes.
    // Slow downloads continue into the new grid through the same image store.
    func prepareReplacement(_ videos: ArraySlice<Video>, width: Int) async {
        let sources = videos.map(\.cover).filter { !$0.isEmpty && cachedBitmap("\($0)@\(width)") == nil }
        guard !sources.isEmpty else { return }
        let (events, ready) = AsyncStream<Void>.makeStream()
        let requests = sources.map { source in
            Task {
                defer { ready.yield(()) }
                do { _ = try await loadBitmap(source, width: width) }
                catch {
                    if !Task.isCancelled { NSLog("Cover prefetch failed (%ld)", (error as NSError).code) }
                }
            }
        }
        let deadline = Task {
            try await Task.sleep(for: .milliseconds(150))
            ready.finish()
        }
        var pending = requests.count
        for await _ in events {
            pending -= 1
            if pending == 0 { break }
        }
        deadline.cancel()
        if Task.isCancelled { requests.forEach { $0.cancel() } }
    }

    private func appKitImage(_ bitmap: CGImage) -> NSImage {
        NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
    }
    func load(_ source: String, width: Int) async throws -> NSImage {
        appKitImage(try await loadBitmap(source, width: width))
    }
    // A full-screen photo uses the source URL, without a lossy CDN thumbnail suffix.
    func loadBitmap(_ source: String, width: Int?) async throws -> CGImage {
        try await loadAsset(source, width: width, use: width == nil ? .picture : .still).poster
    }
    func loadAsset(_ source: String, width: Int?, use: ImageAsset.Use = .picture) async throws -> ImageAsset {
        try Task.checkCancellation()
        let key = source + "@" + (width.map { String($0) + use.rawValue } ?? "original")
        if let image = cachedAsset(key) { return image }
        let group: Flight
        if let pending = flights[key] {
            group = pending
        } else {
            // The CDN's single-frame WebP conversion can flatten animated PNGs and stickers.
            let ext = use == .picture || use == .sticker ? URL(string: source)?.pathExtension.lowercased() : nil
            let original = ext == "webp" || ext == "png"
            let url = try Self.url(source, width: original ? nil : width)
            let originalFile = use == .picture && url.absoluteString == https(source)
            group = Flight(
                Task {
                    let data: Data
                    if originalFile, let saved = picturePreviews.object(forKey: source as NSString)?.sourceData {
                        data = saved
                    } else {
                        #if SCROLL_CHECK
                            let fetchStart = CACurrentMediaTime()
                        #endif
                        let response: URLResponse
                        (data, response) = try await session.data(from: url)
                        #if SCROLL_CHECK
                            ScrollTrace.event("network", fetchStart)
                        #endif
                        try Task.checkCancellation()
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ClientError("无法加载图片") }
                    }
                    let bitmap = try await Self.thumbnail(data, width: width, use: use, originalFile: originalFile, on: decoder)
                    try Task.checkCancellation()
                    if width == nil {
                        originals.setObject(bitmap, forKey: key as NSString)
                    } else {
                        cache.setObject(bitmap, forKey: key as NSString, cost: bitmap.cost)
                        if use == .picture {
                            let previous = picturePreviews.object(forKey: source as NSString)
                            if bitmap.poster.width >= (previous?.poster.width ?? 0) {
                                picturePreviews.setObject(bitmap, forKey: source as NSString)
                            }
                            if originalFile && bitmap.sourceData == nil {
                                originals.setObject(bitmap, forKey: (source + "@original") as NSString)
                            }
                        }
                    }
                    return bitmap
                })
            flights[key] = group
        }
        group.waiters += 1
        return try await withTaskCancellationHandler {
            defer { if flights[key] === group { flights[key] = nil } }
            let image = try await group.task.value
            try Task.checkCancellation()
            return image
        } onCancel: {
            Task { @MainActor in
                guard self.flights[key] === group else { return }
                group.waiters -= 1
                if group.waiters == 0 {
                    self.flights[key] = nil
                    group.task.cancel()
                }
            }
        }
    }
    private static func thumbnail(_ data: Data, width: Int?, use: ImageAsset.Use, originalFile: Bool,
                                  on queue: OperationQueue) async throws -> ImageAsset {
        let operation = BlockOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.addOperation {
                    guard !operation.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    #if SCROLL_CHECK
                        let decodeStart = CACurrentMediaTime()
                        defer { ScrollTrace.event("decode", decodeStart) }
                    #endif
                    continuation.resume(with: Result {
                        try ImageAsset.decode(data, limit: width, use: use, originalFile: originalFile)
                    })
                }
            }
        } onCancel: {
            operation.cancel()
        }
    }
}

@MainActor final class CoverLoader: ObservableObject {
    @Published private(set) var asset: ImageAsset?
    var image: CGImage? { asset?.poster }
    @Published private(set) var unavailable = false
    private var key = ""
    func set(_ source: String, width: Int, use: ImageAsset.Use = .still) async {
        let request = "\(source)@\(width)" + use.rawValue
        if key == request && image != nil { return }
        key = request
        if unavailable { unavailable = false }
        if let existing = ImageStore.shared.cachedAsset(source, width: width, use: use) {
            asset = existing
            return
        }
        if asset != nil { asset = nil }
        guard !source.isEmpty else { return }
        do {
            let result = try await ImageStore.shared.loadAsset(source, width: width, use: use)
            if !Task.isCancelled, key == request {
                #if SCROLL_CHECK
                    let publishStart = CACurrentMediaTime()
                    defer { ScrollTrace.event("publish", publishStart) }
                #endif
                asset = result
            }
        } catch { if !Task.isCancelled, key == request { unavailable = true } }
    }
}

struct Cover: View {
    let url: String
    var width = 640

    // Cached thumbnails and missing avatars don't need a loader, a task or
    // observable state for every trip through the lazy stack.
    var body: some View {
        Rectangle().fill(.primary.opacity(0.055)).overlay {
            if url.isEmpty {
                placeholder
            } else if let bitmap = ImageStore.shared.cachedBitmap("\(url)@\(width)") {
                Image(decorative: bitmap, scale: 1).resizable().scaledToFill()
            } else {
                PendingCover(cover: self).id("\(url)@\(width)")
            }
        }.clipped().accessibilityHidden(true)
    }

    fileprivate var placeholder: some View {
        Image(systemName: width <= 128 ? "person.crop.circle.fill" : "photo").foregroundStyle(.tertiary)
    }
}

private struct PendingCover: View {
    let cover: Cover
    @StateObject private var loader = CoverLoader()
    var body: some View {
        ZStack {
            if let image = loader.image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else if loader.unavailable {
                cover.placeholder
            }
        }.task { await loader.set(cover.url, width: cover.width) }
    }
}

struct Avatar: View {
    let url: String
    var diameter: CGFloat = 32
    var badge: MemberBadges.Avatar?
    var body: some View {
        Cover(url: url, width: 96).frame(width: diameter, height: diameter).clipShape(Circle())
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    let side = min(20, (diameter * 0.45).rounded())
                    Image(nsImage: BadgeArt.avatar(badge)).renderingMode(.original)
                        .resizable().frame(width: side, height: side)
                        .accessibilityLabel(badge.rawValue).allowsHitTesting(false)
                }
            }
    }
}

struct ProfileAvatar: View {
    let library: Library
    let mid: Int
    let avatar: String
    let name: String
    var diameter: CGFloat = 32

    var body: some View {
        Button { library.show(.author(mid)) } label: {
            Avatar(url: avatar, diameter: diameter).contentShape(Circle())
        }
        .disabled(mid <= 0)
        .accessibilityLabel("打开\(name)的个人空间")
    }
}

struct AuthorLink: View {
    let library: Library
    let mid: Int?
    let avatar: String
    let name: String
    var diameter: CGFloat = 32
    var uploader = false

    private var label: some View {
        HStack(spacing: 8) {
            Avatar(url: avatar, diameter: diameter)
            if uploader {
                Image(nsImage: BadgeArt.uploaderOutline).renderingMode(.template)
                    .foregroundStyle(.secondary).accessibilityLabel("UP 主")
            }
            Text(verbatim: name).lineLimit(1)
        }.contentShape(Rectangle())
    }

    var body: some View {
        if let mid, mid > 0 {
            Button { library.show(.author(mid)) } label: { label }
                .hoverButtons(.plain).accessibilityHint("打开个人空间")
        } else {
            label
        }
    }
}

struct MemberName: View {
    let name: String
    let vip: Bool
    var level: MemberBadges.Level?
    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: name).foregroundStyle(vip ? Color.red : Color.primary)
            if let level {
                Image(nsImage: BadgeArt.level(level)).renderingMode(.original).fixedSize()
                    .accessibilityLabel("等级 \(level.value)" + (level.senior ? "，硬核会员" : ""))
            }
        }
    }
}
