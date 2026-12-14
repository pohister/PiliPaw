import AppKit
import ImageIO
import UniformTypeIdentifiers

// Retain the poster and compressed bytes, never an array of decoded frames.
// Full-size gallery photos are weakly shared by ImageStore.
final class ImageAsset {
    enum Use: String { case still = "", sticker = "-sticker", picture = "-picture", album = "-album" }
    let poster: CGImage
    let animation: AnimatedImage?
    let pixelSize: CGSize
    var isLong: Bool { pixelSize.width > 100 && pixelSize.height > pixelSize.width * 2.6 }
    // Fraction of the original height present in a top-aligned album preview.
    let visibleFraction: CGFloat
    // A downsampled comment photo may already have downloaded the original.
    // Account for the encoded file in the same bounded cache as its poster.
    let sourceData: Data?
    var cost: Int { poster.bytesPerRow * poster.height + (sourceData?.count ?? animation?.data.count ?? 0) }

    init(_ poster: CGImage, size: CGSize? = nil, animation: AnimatedImage? = nil, sourceData: Data? = nil,
         visibleFraction: CGFloat = 1) {
        self.poster = poster
        self.animation = animation
        self.pixelSize = size ?? CGSize(width: poster.width, height: poster.height)
        self.visibleFraction = visibleFraction
        self.sourceData = sourceData
    }

    static func decode(_ data: Data, limit: Int?, use: Use, originalFile: Bool) throws -> ImageAsset {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ClientError("无法解码图片") }
        var pixels = limit ?? 4096
        if use == .still {
            guard let image = thumbnail(source, index: 0, limit: pixels) else { throw ClientError("无法解码图片") }
            return ImageAsset(image)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        if (props?[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 { swap(&width, &height) }
        if (use == .picture || use == .album) && width > 0 && height > width {
            // ImageIO limits the long edge. Budget by area instead for long
            // stills, keeping text legible without exceeding a 4096² original.
            let ratio = Double(height) / Double(width)
            var edge = 4096.0
            if ratio > 2.6 && (use == .album || CGImageSourceGetCount(source) == 1) {
                let side = limit == nil ? 4096.0 : (use == .album ? 2560.0 : 2048.0)
                edge = min(limit == nil ? 32768 : 16384, side * sqrt(ratio))
            }
            pixels = Int(min(edge, ceil(Double(min(width, pixels)) * ratio)))
        }
        guard let poster = thumbnail(source, index: 0, limit: pixels) else { throw ClientError("无法解码图片") }
        let size = width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
        if use == .album {
            // Only the top of a long strip is visible in a tile. Keep enough
            // for the gallery's first screen, without retaining the entire
            // decoder buffer through a CGImage subimage.
            let rows = poster.width * 4
            guard poster.height > rows else { return ImageAsset(poster, size: size) }
            let area = CGRect(x: 0, y: 0, width: poster.width, height: rows)
            guard let top = poster.cropping(to: area),
                  let context = CGContext(data: nil, width: poster.width, height: rows, bitsPerComponent: 8,
                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw ClientError("无法裁切长图") }
            context.draw(top, in: area)
            guard let preview = context.makeImage() else { throw ClientError("无法生成长图预览") }
            return ImageAsset(preview, size: size, visibleFraction: CGFloat(rows) / CGFloat(poster.height))
        }
        let animation = AnimatedImage(source, data: data, limit: pixels)
        let keep = originalFile && limit != nil && (poster.width != width || poster.height != height)
        return ImageAsset(poster, size: size, animation: animation, sourceData: keep ? data : nil)
    }

    static func thumbnail(_ source: CGImageSource, index: Int, limit: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }
}

struct AnimatedImage {
    let data: Data
    let type: UTType
    let count: Int
    let limit: Int
    let firstDelay: Double

    init?(_ source: CGImageSource, data: Data, limit: Int) {
        let count = CGImageSourceGetCount(source)
        guard count > 1, let name = CGImageSourceGetType(source) as String?,
              let type = UTType(name), [.gif, .webP, .png].contains(type) else { return nil }
        self.data = data
        self.type = type
        self.count = count
        self.limit = limit
        self.firstDelay = Self.delay(source, 0)
    }

    private static func delay(_ source: CGImageSource, _ index: Int) -> Double {
        let p = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let format = (p?[kCGImagePropertyGIFDictionary] ?? p?[kCGImagePropertyWebPDictionary]
                      ?? p?[kCGImagePropertyPNGDictionary]) as? [CFString: Any]
        let delay = (format?["UnclampedDelayTime" as CFString] ?? format?["DelayTime" as CFString]) as? Double ?? 0.1
        return delay.isFinite && delay >= 0.011 ? delay : 0.1
    }

    private actor Reader {
        private var source: CGImageSource?
        func frame(_ file: AnimatedImage, index: Int) throws -> (CGImage, Double) {
            try Task.checkCancellation()
            if source == nil { source = CGImageSourceCreateWithData(file.data as CFData, nil) }
            guard let source, let image = ImageAsset.thumbnail(source, index: index, limit: file.limit)
            else { throw ClientError("动图帧解码失败") }
            return (image, delay(source, index))
        }
    }

    // Decode one frame ahead off the main actor. A clipped row releases its
    // decoder until it returns, and cancellation drops any in-flight frame.
    @MainActor func play(visible: () -> Bool, show: (CGImage) -> Void) async {
        var reader: Reader?
        var index = 0
        var interval = firstDelay
        do {
            while !Task.isCancelled {
                if !visible() {
                    reader = nil
                    try await Task.sleep(for: .milliseconds(250))
                    continue
                }
                let next = ContinuousClock.now.advanced(by: .seconds(interval))
                let decoder = reader ?? Reader()
                reader = decoder
                index = (index + 1) % count
                let frame = try await decoder.frame(self, index: index)
                try await Task.sleep(until: next, clock: .continuous)
                guard !Task.isCancelled else { return }
                if visible() { show(frame.0) }
                interval = frame.1
            }
        } catch is CancellationError {
            return
        } catch {
            NSLog("Animated image: %@", error.localizedDescription)
        }
    }
}

extension NSView {
    var canAnimateImage: Bool {
        guard let window, window.isVisible, !window.isMiniaturized else { return false }
        return window.occlusionState.contains(.visible) && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
    }
}
