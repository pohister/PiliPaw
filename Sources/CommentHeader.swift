import SwiftUI

extension Comment.Byline {
    // Resolve time and server-provided labels while parsing, never per scroll tick.
    init(_ row: Object, member: Object, uploader: Int, now: Date = .now) {
        self.init()
        let control = row.object("reply_control")
        let published = row.int("ctime")
        if published > 0 {
            let date = Date(timeIntervalSince1970: Double(published))
            let calendar = Calendar.current
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            let monthDay = String(format: "%02d-%02d", parts.month!, parts.day!)
            let fullDay = String(format: "%04d-", parts.year!) + monthDay
            let clock = String(format: "%02d:%02d", parts.hour!, parts.minute!)
            exactTime = fullDay + " " + clock + String(format: ":%02d", parts.second!)
            let elapsed = now.timeIntervalSince(date)
            if elapsed < 60 { time = "刚刚" }
            else if elapsed < 3600 { time = "\(Int(elapsed / 60))分钟前" }
            else if elapsed < 86400 { time = "\(Int(elapsed / 3600))小时前" }
            else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
                time = monthDay
            } else { time = fullDay }
            if (86400..<4 * 86400).contains(elapsed) {
                let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                                    to: calendar.startOfDay(for: now)).day!
                if days == 1 { time = "昨天 " + clock }
                else if (2...3).contains(days) { time = "\(days)天前" }
            }
        } else {
            time = control.text("time_desc").decodingHTMLEntities()
            exactTime = time
        }
        location = control.text("location").decodingHTMLEntities().trimmingCharacters(in: .whitespacesAndNewlines)
        if !location.isEmpty && !location.hasPrefix("IP") { location = "IP属地：" + location }
        self.uploader = uploader > 0 && Comment.authorID(in: row, member: member) == uploader
        readBadges(member)
    }

    init(dynamic member: Object) {
        self.init()
        time = member.text("pub_time")
        readBadges(member)
    }

    private mutating func readBadges(_ member: Object) {
        let fans = member.object("fans_detail")
        let name = fans.text("medal_name").decodingHTMLEntities()
        let level = fans.int("level")
        if !self.uploader, !name.isEmpty, level > 0 {
            medal = Medal(name: name, level: level,
                          background: Int(fans.text("medal_color")) ?? Int(fans.text("medal_color_start")) ?? 0x6994dd,
                          foreground: Int(fans.text("medal_color_name")) ?? 0xffffff)
        }
        let sailing = member.object("user_sailing_v2")
        let legacy = member.object("user_sailing")
        let frame = sailing.object("pendant").text("image")
        pendant = CatalogProduct.url(frame.isEmpty ? member.object("pendant").text("image") : frame)?.absoluteString ?? ""
        let cardBG = sailing.object("card_bg")
        let decoration = member.object("decorate")
        let art = [cardBG, legacy.object("cardbg"), decoration, member.object("decoration_card")]
            .first { !$0.text("image").isEmpty || !$0.text("card_url").isEmpty } ?? [:]
        let source = art.text("image").isEmpty ? art.text("card_url") : art.text("image")
        card = CatalogProduct.url(source)?.absoluteString ?? ""
        let fan = art.object("fan")
        if !card.isEmpty, fan.int("is_fan") == 1 || (fan["is_fan"] == nil && !art.text("card_url").isEmpty) {
            if let label = ["num_str", "num_desc", "number"].map(fan.text).first(where: { !$0.isEmpty && $0 != "0" }) {
                number = [fan.text("num_prefix"), label].filter { !$0.isEmpty }.joined(separator: "\n")
                let color = fan.text("color").drop(while: { $0 == "#" })
                numberColor = Int(color.prefix(6), radix: 16) ?? 0xffffff
            }
        }
    }
}

struct MemberHeading {
    let authorID: Int
    let author: String
    let avatar: String
    let vip: Bool
    let badges: MemberBadges
    let byline: Comment.Byline

    init(dynamic member: Object) {
        authorID = member.int("mid")
        author = member.text("name")
        avatar = https(member.text("face"))
        vip = isActiveVIP(member)
        badges = MemberBadges(member)
        byline = Comment.Byline(dynamic: member)
    }

    init(_ reply: Comment) {
        authorID = reply.authorID
        author = reply.author
        avatar = reply.avatar
        vip = reply.vip
        badges = reply.badges
        byline = reply.byline
    }
}

// Use the same header in the recycled player column and in SwiftUI discussion windows.
@MainActor final class CommentHeader: NSView {
    static let postDiameter: CGFloat = 40
    static let diameter: CGFloat = 36
    static let indent = diameter + 9
    private var leading: CGFloat { inline ? Self.postDiameter + 8 : Self.indent }
    static let font = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
    static let nameHeight = ceil(font.ascender - font.descender)
    private static let placeholder = NSImage(systemSymbolName: "person.crop.circle.fill", accessibilityDescription: nil)
    private final class Badge: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private let avatar = ReplyButton()
    let author = ReplyButton()
    private let verification = Badge()
    private let level = Badge()
    private var avatarTask: Task<Void, Never>?
    private var pendantTask: Task<Void, Never>?
    private var cardTask: Task<Void, Never>?
    private var pendant: Badge?
    private var card: NSImage?
    static let cardPixels = 480
    private var byline = Comment.Byline()
    private var badges = MemberBadges()
    private var avatarURL: String?
    private var nameWidth: CGFloat = 0
    private var subtitle = ""
    private var inline = false
    private var medal: NSAttributedString?
    private var medalWidth: CGFloat = 0
    private var medalColor = NSColor.clear
    private var mid = 0
    private weak var library: Library?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return inline && hit === self ? nil : hit
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = false // The pendant extends into the row's leading inset.
        for button in [avatar, author] {
            button.target = self
            button.action = #selector(open)
            button.isBordered = false
            button.title = ""
            addSubview(button)
        }
        avatar.wantsLayer = true
        avatar.layer?.masksToBounds = true
        avatar.imagePosition = .imageOnly
        avatar.imageScaling = .scaleProportionallyUpOrDown
        avatar.contentTintColor = .tertiaryLabelColor
        author.font = Self.font
        author.alignment = .left
        author.cell?.lineBreakMode = .byTruncatingTail
        for badge in [verification, level] {
            badge.setAccessibilityElement(false)
            addSubview(badge)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    convenience init(inline: Bool) {
        self.init(frame: .zero)
        self.inline = inline
        if inline { author.font = .preferredFont(forTextStyle: .headline) }
    }
    deinit { avatarTask?.cancel(); pendantTask?.cancel(); cardTask?.cancel() }
    @objc private func open() { library?.show(.author(mid)) }

    private func load(_ url: String, width: Int, apply: @escaping (CommentHeader, NSImage?) -> Void) -> Task<Void, Never>? {
        let bitmap = url.isEmpty ? nil : ImageStore.shared.cachedBitmap("\(url)@\(width)")
        apply(self, bitmap.map { NSImage(cgImage: $0, size: .zero) })
        guard !url.isEmpty, bitmap == nil else { return nil }
        return Task { [weak self] in
            do {
                let image = try await ImageStore.shared.load(url, width: width)
                if !Task.isCancelled, let self { apply(self, image) }
            } catch {
                // Optional art stays empty on a failed request. The avatar retains its placeholder.
                if !Task.isCancelled { NSLog("Comment image failed (%ld)", (error as NSError).code) }
            }
        }
    }

    func bind(_ entry: Comment, library: Library, enabled: Bool, original: Bool = false) {
        bind(MemberHeading(entry), library: library, enabled: enabled, original: original)
    }

    func reset() {
        avatarTask?.cancel()
        pendantTask?.cancel()
        cardTask?.cancel()
        avatarURL = nil
        avatar.image = nil
        pendant?.image = nil
        card = nil
        byline = .init()
        medal = nil
        medalWidth = 0
    }

    func bind(_ entry: MemberHeading, library: Library, enabled: Bool, original: Bool = false) {
        self.library = library
        mid = entry.authorID
        avatar.isEnabled = enabled && mid > 0
        author.isEnabled = avatar.isEnabled
        if avatarURL != entry.avatar {
            avatarURL = entry.avatar
            avatarTask?.cancel()
            avatarTask = load(entry.avatar, width: 96) { $0.avatar.image = $1 ?? Self.placeholder }
        }
        if author.title != entry.author {
            author.title = entry.author
            nameWidth = ceil(author.attributedTitle.size().width) + 4
        }
        author.contentTintColor = entry.vip ? .systemRed : .labelColor
        if badges != entry.badges {
            badges = entry.badges
            verification.image = badges.avatar.map(BadgeArt.avatar)
            level.image = badges.level.map(BadgeArt.level)
        }
        let next = entry.byline
        if next.pendant != byline.pendant {
            pendantTask?.cancel()
            if !next.pendant.isEmpty && pendant == nil {
                let frame = Badge()
                frame.imageScaling = .scaleProportionallyUpOrDown
                frame.setAccessibilityElement(false)
                addSubview(frame, positioned: .below, relativeTo: verification)
                pendant = frame
            }
            pendantTask = load(next.pendant, width: 104) { $0.pendant?.image = $1 }
        }
        if next.card != byline.card {
            cardTask?.cancel()
            cardTask = load(next.card, width: Self.cardPixels) { view, image in
                view.card = image
                view.needsLayout = true
                view.needsDisplay = true
            }
        }
        if next.medal != byline.medal || next.uploader != byline.uploader {
            makeMedal(next)
        }
        byline = next
        subtitle = next.subtitle(original: original)
        let mark = badges.avatar.map { "，\($0.rawValue)" } ?? ""
        let rank = badges.level.map { "，等级 \($0.value)" + ($0.senior ? "，硬核会员" : "") } ?? ""
        avatar.setAccessibilityLabel("打开\(entry.author)的个人空间\(mark)\(rank)")
        author.setAccessibilityValue([next.uploader ? "UP 主" : medal?.string ?? "", subtitle, next.number].filter { !$0.isEmpty }.joined(separator: "，"))
        needsDisplay = true
        needsLayout = true
    }

    private func tint(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    // The number sits over the banner's transparent end. Some decorations
    // provide white digits even in light appearance (or the reverse).
    private var cardInk: NSColor {
        let ink = tint(byline.numberColor)
        let brightness = ink.redComponent * 0.213 + ink.greenComponent * 0.715 + ink.blueComponent * 0.072
        if effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            if brightness < 0.58 {
                return ink.blended(withFraction: (0.58 - brightness) / (1 - brightness), of: .white) ?? .labelColor
            }
        } else if brightness > 0.42 {
            return ink.blended(withFraction: 1 - 0.42 / brightness, of: .black) ?? .labelColor
        }
        return ink
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func makeMedal(_ info: Comment.Byline) {
        let label = NSMutableAttributedString(string: "")
        if info.uploader {
            medal = nil
            medalWidth = UploaderBadge.size.width
            return
        } else if let value = info.medal {
            medalColor = tint(value.background)
            let ink = tint(value.foreground)
            label.append(NSAttributedString(string: value.name, attributes: [.font: NSFont.systemFont(ofSize: 10),
                                                                             .foregroundColor: ink]))
            label.append(NSAttributedString(string: " \(value.level)", attributes: [.font: NSFont.boldSystemFont(ofSize: 10),
                                                                                     .foregroundColor: ink]))
        } else {
            medal = nil
            medalWidth = 0
            return
        }
        medal = label
        medalWidth = ceil(label.size().width) + 10
    }

    // The site's 6:1 card has transparent space on the left. Reserve the
    // illustrated end and the number, not the entire transparent banner.
    private var cardWidth: CGFloat {
        guard let card, card.size.height > 0 else { return 0 }
        let room = bounds.width - leading - medalWidth - (level.image?.size.width ?? 0) - 72
        guard room >= 74 else { return 0 }
        return min(104, room)
    }

    override func layout() {
        super.layout()
        let available = max(0, bounds.width - leading - cardWidth)
        let diameter = inline ? Self.postDiameter : Self.diameter
        let top = (bounds.height - diameter) / 2
        let slot = CGRect(x: 0, y: top, width: diameter, height: diameter)
        let inset: CGFloat = byline.pendant.isEmpty ? 0 : 4
        avatar.frame = slot.insetBy(dx: inset, dy: inset)
        avatar.layer?.cornerRadius = avatar.frame.width / 2
        pendant?.frame = slot.insetBy(dx: -6, dy: -6)
        verification.frame = .init(x: slot.maxX - 15, y: slot.maxY - 15, width: 15, height: 15)
        let rank = level.image?.size.width ?? 0
        let gap: CGFloat = rank > 0 ? 5 : 0
        let reserved = medalWidth + (medalWidth == 0 ? 0 : 6) + gap + rank
        let width = min(nameWidth, max(min(32, available), available - reserved))
        author.frame = .init(x: leading, y: inline ? bounds.midY - 10 : 3, width: width, height: inline ? 20 : Self.nameHeight)
        level.frame = .init(x: author.frame.maxX + gap, y: round(author.frame.midY - 5.5), width: rank, height: 11)
        level.isHidden = level.frame.maxX + (byline.uploader ? medalWidth + 6 : 0) > bounds.width - cardWidth
    }

    override func draw(_ dirtyRect: NSRect) {
        let x = (level.isHidden ? author.frame.maxX : level.frame.maxX) + 6
        if byline.uploader, x + medalWidth <= bounds.width - cardWidth {
            BadgeArt.uploader.draw(in: .init(x: x, y: round(author.frame.midY - 7), width: medalWidth, height: 14),
                                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else if let medal {
            let width = min(medalWidth, bounds.width - x - cardWidth)
            if width > 14 {
                let rect = NSRect(x: x, y: round(author.frame.midY - 7), width: width, height: 14)
                medalColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                let text = rect.insetBy(dx: 5, dy: max(0, (rect.height - medal.size().height) / 2))
                medal.draw(with: text, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            }
        }
        if !subtitle.isEmpty {
            let left = inline ? x + (medalWidth > 0 ? medalWidth + 6 : 0) : Self.indent
            let rect = NSRect(x: left, y: inline ? bounds.midY - 8 : author.frame.maxY + 2,
                              width: max(1, bounds.width - left - cardWidth), height: 16)
            (subtitle as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        }
        if let card, cardWidth > 0 {
            let slot = NSRect(x: bounds.width - cardWidth, y: 1, width: cardWidth, height: bounds.height - 2)
            let ratio = card.size.width / card.size.height
            let numberWidth: CGFloat = byline.number.isEmpty ? 0 : 36
            // A regular square decoration can also be supplied instead of the banner.
            let banner = ratio >= 4
            let height = min(slot.height, banner ? slot.width / 2 : (slot.width - numberWidth) / ratio)
            let right = slot.maxX - (banner ? 0 : numberWidth)
            let rect = NSRect(x: right - height * ratio, y: slot.midY - height / 2,
                              width: height * ratio, height: height)
            NSGraphicsContext.saveGraphicsState()
            slot.clip()
            card.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            if !byline.number.isEmpty {
                let rows = byline.number.split(separator: "\n")
                let ink = cardInk
                for (index, value) in rows.enumerated() {
                    let last = index == rows.count - 1
                    let label = NSAttributedString(string: String(value), attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: last ? 8.5 : 7, weight: .semibold),
                        .foregroundColor: ink])
                    let size = label.size()
                    let y = slot.midY + (rows.count == 1 ? 0 : last ? 4.5 : -5)
                    let w = min(numberWidth, ceil(size.width))
                    label.draw(with: NSRect(x: slot.maxX - numberWidth / 2 - w / 2, y: round(y - size.height / 2),
                                            width: w, height: ceil(size.height)),
                               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
                }
            }
        }
    }
}

struct PostAuthor: NSViewRepresentable {
    let library: Library
    let member: MemberHeading
    func makeNSView(context: Context) -> CommentHeader { CommentHeader(inline: true) }
    func updateNSView(_ view: CommentHeader, context: Context) {
        view.bind(member, library: library, enabled: context.environment.isEnabled)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CommentHeader, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: CommentHeader.postDiameter)
    }
}

struct CommentAuthor: NSViewRepresentable {
    let library: Library
    let entry: Comment
    let original: Bool

    func makeNSView(context: Context) -> CommentHeader { CommentHeader() }
    func updateNSView(_ view: CommentHeader, context: Context) {
        view.bind(entry, library: library, enabled: context.environment.isEnabled, original: original)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CommentHeader, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: entry.byline.hasDetails ? 40 : CommentHeader.diameter)
    }
}
