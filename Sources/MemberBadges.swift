import AppKit

// Shared drawing in a flipped, 22 x 14 point coordinate system. The stroke
// extents are symmetric around (11, 7), independent of font line metrics.
enum UploaderBadge {
    static let size = CGSize(width: 22, height: 14)
    static func draw(in ctx: CGContext, color: CGColor, outlined: Bool) {
        ctx.saveGState()
        let box = CGRect(origin: .zero, size: size)
        let path = CGPath(roundedRect: outlined ? box.insetBy(dx: 0.5, dy: 0.5) : box,
                          cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        ctx.addPath(path)
        if outlined {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1)
            ctx.strokePath()
        } else {
            ctx.setFillColor(color)
            ctx.fillPath()
            ctx.setStrokeColor(.white)
        }
        ctx.setLineWidth(outlined ? 1.4 : 1.65)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: .init(x: 4.5, y: 3.7))
        ctx.addLine(to: .init(x: 4.5, y: 7.8))
        ctx.addArc(center: .init(x: 7, y: 7.8), radius: 2.5, startAngle: .pi, endAngle: 0, clockwise: true)
        ctx.addLine(to: .init(x: 9.5, y: 3.7))
        ctx.move(to: .init(x: 12.5, y: 10.3))
        ctx.addLine(to: .init(x: 12.5, y: 3.7))
        ctx.addArc(center: .init(x: 15.5, y: 5.7), radius: 2, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        ctx.addLine(to: .init(x: 12.5, y: 7.7))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// Both the recycled AppKit rows and SwiftUI detail views use these same bitmaps.
// Coordinates follow PiliPlus's avatar_badge_type and level_icon artwork.
@MainActor enum BadgeArt {
    private static var avatars = [MemberBadges.Avatar: NSImage]()
    private static var levels = [MemberBadges.Level: NSImage]()

    private static func raster(_ size: CGSize, design: CGSize, draw: (CGContext) -> Void) -> NSImage {
        let w = Int(size.width * 4), h = Int(size.height * 4)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(w) / design.width, y: -CGFloat(h) / design.height)
        draw(ctx)
        return NSImage(cgImage: ctx.makeImage()!, size: size)
    }

    private static func color(_ rgb: Int) -> CGColor {
        CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private static func lightning(_ ctx: CGContext) {
        ctx.addLines(between: [.init(x: 37, y: 9), .init(x: 16, y: 35), .init(x: 29, y: 35),
                               .init(x: 25, y: 55), .init(x: 48, y: 27), .init(x: 34, y: 27)])
        ctx.fillPath()
    }

    static let uploader = raster(UploaderBadge.size, design: UploaderBadge.size) {
        UploaderBadge.draw(in: $0, color: color(0xfa4f85), outlined: false)
    }

    static let uploaderOutline = raster(UploaderBadge.size, design: UploaderBadge.size) {
        UploaderBadge.draw(in: $0, color: .black, outlined: true)
    }

    static func avatar(_ type: MemberBadges.Avatar) -> NSImage {
        if let image = avatars[type] { return image }
        let image = raster(CGSize(width: 13, height: 13), design: CGSize(width: 64, height: 64)) { ctx in
            ctx.setFillColor(CGColor.white)
            ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: 64, height: 64))
            ctx.setFillColor(color(type == .personal ? 0xffcc00 : type == .organization ? 0x40c4ff : 0xff6699))
            ctx.fillEllipse(in: CGRect(x: 4, y: 4, width: 56, height: 56))
            if type == .vip {
                ctx.setStrokeColor(CGColor.white)
                ctx.setLineWidth(7)
                ctx.setLineCap(.round)
                ctx.strokeLineSegments(between: [.init(x: 17, y: 26), .init(x: 47, y: 26)])
                ctx.move(to: .init(x: 32, y: 16))
                ctx.addQuadCurve(to: .init(x: 17, y: 47), control: .init(x: 33, y: 39))
                ctx.move(to: .init(x: 33, y: 27))
                ctx.addQuadCurve(to: .init(x: 47, y: 47), control: .init(x: 36, y: 41))
                ctx.strokePath()
            } else {
                ctx.setFillColor(CGColor.white)
                lightning(ctx)
            }
        }
        avatars[type] = image
        return image
    }

    static func level(_ level: MemberBadges.Level) -> NSImage {
        if let image = levels[level] { return image }
        let design = CGSize(width: level.senior ? 1250 : 930, height: 466)
        let image = raster(CGSize(width: level.senior ? 30 : 22, height: 11), design: design) { ctx in
            let colors = [0xc0c0c0, 0xc0c0c0, 0x8bd29b, 0x7bcdef, 0xfebb8b, 0xee672a, 0xf04c49]
            ctx.setFillColor(color(colors[level.value]))
            ctx.addPath(CGPath(roundedRect: .init(x: 0, y: 48, width: design.width, height: 418),
                               cornerWidth: 27, cornerHeight: 27, transform: nil))
            ctx.addPath(CGPath(roundedRect: .init(x: 576, y: 0, width: design.width - 576, height: 120),
                               cornerWidth: 27, cornerHeight: 27, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(CGColor.white)
            ctx.setStrokeColor(CGColor.white)
            ctx.setLineWidth(68)
            ctx.setLineJoin(.round)
            ctx.addLines(between: [.init(x: 90, y: 106), .init(x: 90, y: 381), .init(x: 256, y: 381)])
            ctx.addLines(between: [.init(x: 330, y: 106), .init(x: 330, y: 292), .init(x: 420, y: 382),
                                   .init(x: 510, y: 292), .init(x: 510, y: 106)])
            ctx.strokePath()
            if level.value == 1 {
                ctx.fill([CGRect(x: 673, y: 55, width: 114, height: 68), CGRect(x: 719, y: 55, width: 68, height: 350),
                          CGRect(x: 673, y: 347, width: 160, height: 68)])
            } else {
                let bits = [0x7e, 0, 0x6d, 0x79, 0x33, 0x5b, 0x5f][level.value]
                let segments: [CGRect] = [
                    .init(x: 629, y: 201, width: 248, height: 68), .init(x: 629, y: 55, width: 68, height: 214),
                    .init(x: 629, y: 201, width: 68, height: 214), .init(x: 629, y: 347, width: 248, height: 68),
                    .init(x: 809, y: 201, width: 68, height: 214), .init(x: 809, y: 55, width: 68, height: 214),
                    .init(x: 629, y: 55, width: 248, height: 68)]
                for (index, segment) in segments.enumerated() where bits & (1 << index) != 0 { ctx.fill(segment) }
            }
            if level.senior {
                ctx.translateBy(x: 842, y: 5)
                ctx.scaleBy(x: 7, y: 7)
                lightning(ctx)
            }
        }
        levels[level] = image
        return image
    }
}
