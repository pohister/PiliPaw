import AppKit

// Route pixel scrolls through AppKit's local monitors and the fixture window only.
// NSEvent(cgEvent:) has no window, so give it the host without posting system events.
// The sidebar test supplies gesture and momentum phases explicitly.
final class FixtureWheel: NSEvent {
    let wheel: NSEvent
    let owner: NSWindow
    let number: Int

    @MainActor init(_ owner: NSWindow, at point: NSPoint, dx: Int32, dy: Int32,
                    phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        // AppKit consults the underlying CGEvent during gesture tracking.
        let touch: CGScrollPhase? = switch phase {
        case .mayBegin: .mayBegin
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        case .cancelled: .cancelled
        default: nil
        }
        // CoreGraphics defines momentum as none, begin, continue and end (0…3).
        let coast: Int64 = switch momentum {
        case .began: 1
        case .changed: 2
        case .ended: 3
        default: 0
        }
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(touch?.rawValue ?? 0))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: coast)
        event.timestamp = UInt64(ProcessInfo.processInfo.systemUptime * 1e9)
        event.location = CGPoint(x: point.x, y: NSScreen.screens[0].frame.height - point.y)
        self.wheel = NSEvent(cgEvent: event)!
        self.owner = owner
        self.number = owner.windowNumber
        super.init()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { owner }
    override var windowNumber: Int { number }
    override var locationInWindow: NSPoint { wheel.locationInWindow }
    override var cgEvent: CGEvent? { wheel.cgEvent }
    override var deltaX: CGFloat { wheel.deltaX }
    override var deltaY: CGFloat { wheel.deltaY }
    override var scrollingDeltaX: CGFloat { wheel.scrollingDeltaX }
    override var scrollingDeltaY: CGFloat { wheel.scrollingDeltaY }
    override var timestamp: TimeInterval { wheel.timestamp }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var isDirectionInvertedFromDevice: Bool { true }
    override var phase: NSEvent.Phase { wheel.phase }
    override var momentumPhase: NSEvent.Phase { wheel.momentumPhase }
    override var hasPreciseScrollingDeltas: Bool { true }
}

@MainActor func loadScrollComments(_ player: Playback, mixed: Bool = false) {
    player.video = Video(id: "BV0000000001", title: "滚动对照")
    player.detail = Detail(video: player.video, aid: 3, summary: "", parts: [], avatar: "", counts: .init(likes: 0, comments: 180))
    player.comments = (1...180).map { i -> Comment in
        let message = String(repeating: "这是一条用来测量快速滚动的评论，包含中文、English 和数字 123。", count: i % 7 == 0 ? 5 : 1)
        var row = Comment(id: i, author: "评论用户 \(i)", avatar: mixed ? "https://fixture.invalid/avatar-\(i).jpg" : "", vip: i.isMultiple(of: 2),
                          text: "\(i). \(message)", likes: i, authorID: i + 500)
        if mixed {
            row.badges = MemberBadges(["official_verify": ["type": i % 4 - 2],
                                       "vip": ["vipStatus": row.vip ? 1 : 0],
                                       "level_info": ["current_level": i % 7], "is_senior_member": i % 7 == 6 ? 1 : 0])
        }
        if i.isMultiple(of: 3) {
            row.replies = 42
            row.preview = (1...2).map { offset in
                Comment(id: i * 100 + offset, author: "回复 \(offset)", avatar: "", vip: false, text: "精华回复 \(i)", likes: 1,
                        authorID: offset + 500, root: i, parent: i)
            }
        }
        if mixed && i.isMultiple(of: 9) { row.pictures = [.init(url: "https://fixture.invalid/comment-\(i).jpg", width: 480, height: 320)] }
        if mixed && i.isMultiple(of: 5) {
            row.pieces = [.text(row.text), .timestamp("01:55", 115),
                          .sticker(name: "[测试]", url: "https://fixture.invalid/sticker.jpg", large: false)]
        }
        return row
    }
    player.moreComments = false
    player.panel = .comments
}
