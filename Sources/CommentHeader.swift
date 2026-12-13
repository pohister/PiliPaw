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
        self.uploader = uploader > 0 && row.int("mid") == uploader
        let fans = member.object("fans_detail")
        let name = fans.text("medal_name").decodingHTMLEntities()
        let level = fans.int("level")
        if !self.uploader, !name.isEmpty, level > 0 {
            medal = Medal(name: name, level: level,
                          background: Int(fans.text("medal_color")) ?? Int(fans.text("medal_color_start")) ?? 0x6994dd,
                          foreground: Int(fans.text("medal_color_name")) ?? 0xffffff)
        }
        func image(_ source: String) -> String {
            let value = https(source)
            guard !value.isEmpty, let url = URL(string: value), url.scheme == "https", url.host != nil else { return "" }
            return value
        }
        let sailing = member.object("user_sailing_v2")
        let legacy = member.object("user_sailing")
        let frame = sailing.object("pendant").text("image")
        pendant = image(frame.isEmpty ? member.object("pendant").text("image") : frame)
        let cardBG = sailing.object("card_bg")
        let art = cardBG.isEmpty ? legacy.object("cardbg") : cardBG
        card = image(art.text("image"))
        let fan = art.object("fan")
        if !card.isEmpty, fan.int("is_fan") == 1 {
            let label = fan.text("num_desc").isEmpty ? fan.text("number") : fan.text("num_desc")
            if !label.isEmpty {
                number = [fan.text("num_prefix"), label].filter { !$0.isEmpty }.joined(separator: "\n")
                numberColor = Int(fan.text("color").drop(while: { $0 == "#" }), radix: 16) ?? 0xffffff
            }
        }
    }
}

// Use the same header in the recycled player column and in SwiftUI discussion windows.
@MainActor final class CommentHeader: NSView {
    static let indent: CGFloat = 37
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
    private var byline = Comment.Byline()
    private var badges = MemberBadges()
    private var avatarURL: String?
    private var nameWidth: CGFloat = 0
    private var subtitle = ""
    private var medal: NSAttributedString?
    private var medalWidth: CGFloat = 0
    private var medalColor = NSColor.clear
    private var mid = 0
    private weak var library: Library?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = false // The pendant extends five points into the row's leading inset.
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
            pendantTask = load(next.pendant, width: 96) { $0.pendant?.image = $1 }
        }
        if next.card != byline.card {
            cardTask?.cancel()
            cardTask = load(next.card, width: 200) { view, image in
                view.card = image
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
        author.setAccessibilityValue([medal?.string ?? "", subtitle, next.number].filter { !$0.isEmpty }.joined(separator: "，"))
        needsDisplay = true
        needsLayout = true
    }

    private func tint(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private func makeMedal(_ info: Comment.Byline) {
        let label = NSMutableAttributedString(string: "")
        if info.uploader {
            medalColor = NSColor(Color.bili)
            label.append(NSAttributedString(string: "UP", attributes: [.font: NSFont.boldSystemFont(ofSize: 9),
                                                                        .foregroundColor: NSColor.white]))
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

    private var cardWidth: CGFloat {
        !byline.card.isEmpty && bounds.width >= Self.indent + 80 + 64 + medalWidth ? 80 : 0
    }

    override func layout() {
        super.layout()
        let left = Self.indent
        let available = max(0, bounds.width - left - cardWidth)
        let withFrame = !byline.pendant.isEmpty
        let size: CGFloat = withFrame ? 22 : 28
        let top: CGFloat = byline.hasDetails ? 6 : 3
        avatar.frame = .init(x: (28 - size) / 2, y: top + (28 - size) / 2, width: size, height: size)
        avatar.layer?.cornerRadius = size / 2
        pendant?.frame = .init(x: -5, y: 1, width: 38, height: 38)
        verification.frame = .init(x: 15, y: top + 15, width: 13, height: 13)
        let rank = level.image?.size.width ?? 0
        let gap: CGFloat = rank > 0 ? 5 : 0
        let reserved = medalWidth + (medal == nil ? 0 : 6) + gap + rank
        let width = min(nameWidth, max(min(32, available), available - reserved))
        author.frame = .init(x: left, y: 3, width: width, height: Self.nameHeight)
        level.frame = .init(x: author.frame.maxX + gap, y: round(author.frame.midY - 5.5), width: rank, height: 11)
        level.isHidden = level.frame.maxX > bounds.width
    }

    override func draw(_ dirtyRect: NSRect) {
        if let medal {
            let x = level.frame.maxX + 6
            let width = min(medalWidth, bounds.width - x - cardWidth)
            if width > 14 {
                let rect = NSRect(x: x, y: round(author.frame.midY - 7), width: width, height: 14)
                medalColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                medal.draw(with: rect.insetBy(dx: 5, dy: 0), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            }
        }
        if !subtitle.isEmpty {
            let rect = NSRect(x: Self.indent, y: author.frame.maxY + 2,
                              width: max(1, bounds.width - Self.indent - cardWidth), height: 16)
            (subtitle as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        }
        if let card, cardWidth > 0, card.size.height > 0 {
            let scale = min(cardWidth / card.size.width, 38 / card.size.height)
            let size = CGSize(width: card.size.width * scale, height: card.size.height * scale)
            let rect = NSRect(x: bounds.width - size.width, y: round((38 - size.height) / 2), width: size.width, height: size.height)
            card.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if !byline.number.isEmpty {
                let label = NSAttributedString(string: byline.number, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .medium),
                    .foregroundColor: tint(byline.numberColor)])
                let size = label.size()
                label.draw(in: NSRect(x: rect.maxX - min(size.width, rect.width), y: round(rect.midY - size.height / 2),
                                      width: min(size.width, rect.width), height: ceil(size.height)))
            }
        }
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
        CGSize(width: proposal.width ?? 200, height: entry.byline.hasDetails ? 40 : 28)
    }
}
