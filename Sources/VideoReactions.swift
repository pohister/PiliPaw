import SwiftUI

// UGC returns booleans and the number of coins added. PGC returns the
// resulting coin total and integer flags. A partial result is possible.
struct TripleReceipt {
    let liked, favorite, coined: Bool
    let amount, total: Int?
    init(_ data: Object) {
        liked = data.int("like") == 1
        favorite = data.int("fav") == 1 || data.int("favorite") == 1
        total = Int(data.text("coin_number"))
        amount = Int(data.text("multiply"))
        coined = data.int("coin") > 0 || (total ?? 0) > 0
    }

    @MainActor func apply(to player: Playback) {
        let existing = player.engagement.coins
        let added = total.map { max(0, $0 - existing) } ?? (coined ? amount ?? 0 : 0)
        player.applyReaction(liked: liked ? true : nil, coins: min(max(0, 2 - existing), added),
                             favorite: favorite ? true : nil)
        if !player.hasTriple || (coined && total == nil && amount == nil) {
            player.refreshEngagement()
            player.readCounts()
        }
    }

    var warning: String? {
        liked && favorite && coined ? nil : "站点未确认全部三连操作，请查看互动状态"
    }
}

extension Playback {
    var hasTriple: Bool { engagement.liked && engagement.coins > 0 && engagement.favorite }
}

extension Library {
    // All count changes are made after a successful write. Match the ID
    // captured by the command, even if another window is now in front.
    func submitInteraction(_ action: Interaction, user: Int, replyType: Int = 1,
                           favorited: Bool? = nil) async throws -> String? {
        let warning = try await api.submit(action, user: user, replyType: replyType, onTriple: { [weak self] receipt in
            guard let self, account?.mid == user else { return }
            for player in presentation.players + [idlePlayer] {
                switch action {
                case .triple(let id) where id == player.aid: receipt.apply(to: player)
                case .episodeTriple(let id) where id == player.part?.episode: receipt.apply(to: player)
                default: break
                }
            }
        })
        guard account?.mid == user else { return warning }
        switch action {
        case .coin(let id, let amount):
            for session in presentation.players + [idlePlayer] where session.aid == id {
                session.applyReaction(coins: amount)
            }
        case .favorite(let ids, let added, _):
            for session in presentation.players + [idlePlayer] where ids.contains(session.aid) {
                if let favorited { session.applyReaction(favorite: favorited) }
                else if !added.isEmpty { session.applyReaction(favorite: true) }
                else {
                    // A bulk removal from one folder doesn't tell us whether
                    // the same video remains in any of the user's other folders.
                    session.refreshEngagement()
                    session.readCounts()
                }
            }
        case .transferLater(let ids, _, _):
            for session in presentation.players + [idlePlayer] where ids.contains(session.aid) {
                session.applyReaction(favorite: true)
            }
        default: break
        }
        return warning
    }
}

// A button keeps keyboard and accessibility activation as a normal like.
// Pointer tracking is nonblocking so that holding does not freeze playback.
struct VideoLikeButton: NSViewRepresentable {
    let player: Playback
    let library: Library
    let count: Int?
    let liked: Bool

    final class Control: NSButton {
        weak var player: Playback?
        weak var library: Library?
        private var hold: Task<Void, Never>?
        private var charging = false
        private let meter = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            isBordered = false
            wantsLayer = true
            imagePosition = .imageLeading
            imageScaling = .scaleProportionallyDown
            target = self
            action = #selector(like)
            meter.anchorPoint = CGPoint(x: 0, y: 0.5)
            meter.backgroundColor = NSColor(Color.bili).cgColor
            meter.cornerRadius = 1.5
            meter.isHidden = true
            layer?.addSublayer(meter)
            setAccessibilityHelp("点击点赞或取消赞，长按完成三连（含投币），提前松开取消")
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit { hold?.cancel() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            cancelHold()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(cancelHold),
                    name: NSWindow.didResignKeyNotification, object: window)
            }
        }

        @objc private func like() {
            guard let player else { return }
            library?.vote(.video(player.aid), current: player.engagement.liked ? 1 : 0)
        }
        @objc func cancelHold() {
            if charging, library?.notice == "继续按住三连并投币，松开取消" { library?.notice = nil }
            hold?.cancel()
            hold = nil
            charging = false
            alphaValue = 1
            meter.isHidden = true
            meter.removeAllAnimations()
        }
        override func mouseDown(with event: NSEvent) {
            cancelHold()
            guard isEnabled, let player, let library else { return }
            let aid = player.aid, user = library.account?.mid
            alphaValue = 0.64
            hold = Task { [weak self, weak player, weak library] in
                do { try await Task.sleep(for: .milliseconds(255)) } catch { return }
                guard let self, let player, let library else { return }
                charging = true
                guard player.aid == aid, library.account?.mid == user else { return }
                guard user != nil else { library.showLogin = true; return }
                guard !player.hasTriple else { library.flash("已完成三连"); return }
                alphaValue = 1
                library.flash("继续按住三连并投币，松开取消")
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                meter.bounds = CGRect(x: 0, y: 0, width: bounds.width - 4, height: 3)
                meter.position = CGPoint(x: 2, y: bounds.maxY - 2)
                meter.isHidden = false
                CATransaction.commit()
                let progress = CABasicAnimation(keyPath: "transform.scale.x")
                progress.fromValue = 0.0
                progress.toValue = 1.0
                progress.duration = 1.2
                progress.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                meter.add(progress, forKey: "progress")
                do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                guard window?.isKeyWindow == true, isEnabled, player.aid == aid, library.account?.mid == user else { return }
                cancelHold()
                player.confirmTriple(library, held: true)
            }
        }
        override func mouseDragged(with event: NSEvent) {
            if !bounds.contains(convert(event.locationInWindow, from: nil)) { cancelHold() }
        }
        override func mouseUp(with event: NSEvent) {
            let tapped = hold != nil && !charging && isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
            cancelHold()
            if tapped { like() }
        }
    }

    func makeNSView(context: Context) -> Control { Control() }
    func updateNSView(_ view: Control, context: Context) {
        if view.tag != player.aid || !context.environment.isEnabled { view.cancelHold() }
        view.tag = player.aid
        view.player = player
        view.library = library
        view.isEnabled = context.environment.isEnabled
        let color = liked ? NSColor(Color.bili) : .labelColor
        view.image = NSImage(systemSymbolName: liked ? "hand.thumbsup.fill" : "hand.thumbsup", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        view.contentTintColor = color
        view.attributedTitle = NSAttributedString(string: " " + (count.map(countText) ?? "—"),
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: color])
        view.toolTip = "点赞 · \(count.map(String.init) ?? "—")，长按完成三连（含投币），提前松开取消"
        view.setAccessibilityLabel((liked ? "取消点赞" : "点赞") + (count.map { "，\($0)" } ?? ""))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? {
        CGSize(width: max(43, ceil(nsView.intrinsicContentSize.width) + 6), height: 24)
    }
}
