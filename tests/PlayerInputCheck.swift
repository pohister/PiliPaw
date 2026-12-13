import AppKit

private final class InputEvent: NSEvent {
    let phaseValue: NSEvent.Phase
    let delta: CGPoint
    let time: TimeInterval
    let coast: NSEvent.Phase
    init(_ phase: NSEvent.Phase, dx: CGFloat = 0, dy: CGFloat = 0, time: TimeInterval = 1,
         coast: NSEvent.Phase = []) {
        self.phaseValue = phase
        self.delta = CGPoint(x: dx, y: dy)
        self.time = time
        self.coast = coast
        super.init()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var scrollingDeltaX: CGFloat { delta.x }
    override var scrollingDeltaY: CGFloat { delta.y }
    override var timestamp: TimeInterval { time }
    override var phase: NSEvent.Phase { phaseValue }
    override var momentumPhase: NSEvent.Phase { coast }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var magnification: CGFloat { delta.x }
}

private final class TestEngine: VideoEngine {
    var positions = [Double]()
    var paused = false
    override func seek(to position: Double) { positions.append(position) }
    override func setPaused(_ paused: Bool) { self.paused = paused }
}

private final class FullScreenWindow: NSWindow {
    var requests = 0
    override func toggleFullScreen(_ sender: Any?) { requests += 1 }
}

@main @MainActor struct PlayerInputCheck {
    static func main() async throws {
        _ = NSApplication.shared
        let engine = TestEngine()
        let player = Playback()
        let library = Library()
        let window = FullScreenWindow(contentRect: .init(x: 0, y: 0, width: 700, height: 400),
                                      styleMask: .titled, backing: .buffered, defer: false)
        player.window = window
        player.engine = engine
        player.video = Video(id: "BV0000000000", title: "窗口内操作")
        player.part = Part(id: 1, name: "第一集", duration: 600, aid: 9)
        player.ready = true
        player.clock.duration = 600
        player.clock.time = 200
        player.volume = 60
        defer { player.close() }
        func check(_ condition: Bool, _ reason: String) throws {
            if !condition { throw ClientError(reason) }
        }
        @discardableResult func scroll(_ event: InputEvent, inside: Bool = true) -> Bool {
            player.slideVideo(event, inside: inside, wheel: true)
        }
        try check(!scroll(InputEvent(.began, dx: 50), inside: false), "跨入播放器误触")
        UserDefaults.standard.set(false, forKey: "trackpadActions")
        try check(!scroll(InputEvent(.began, dx: 50)) &&
                  !player.pinchVideo(InputEvent(.began, dx: 0.5), inside: true), "手势关闭时不能触发")
        UserDefaults.standard.set(true, forKey: "trackpadActions")
        UserDefaults.standard.set(1.0, forKey: "trackpadSensitivity")
        scroll(InputEvent(.began))
        scroll(InputEvent(.changed, dx: 10, time: 1.1))
        let slow = (player.clock.seeking ?? 0) - 200
        try check(slow > 0 && slow < 1 && engine.positions.isEmpty && engine.paused, "慢滑预览")
        scroll(InputEvent(.changed, dx: 10, dy: 80, time: 1.11))
        let fast = (player.clock.seeking ?? 0) - 200 - slow
        try check(fast > slow && player.volume == 60 && engine.positions.isEmpty, "快滑或方向锁")
        scroll(InputEvent(.ended))
        scroll(InputEvent(.ended))
        scroll(InputEvent(.began, dx: 100, coast: .began))
        try check(engine.positions.count == 1 && player.clock.seeking == nil && !engine.paused, "松手只提交一次")
        scroll(InputEvent(.began, dx: -80))
        scroll(InputEvent(.cancelled))
        try check(!engine.paused && engine.positions.count == 1, "手势取消后应恢复")
        UserDefaults.standard.set(1.5, forKey: "trackpadSensitivity")
        player.clock.paused = true
        scroll(InputEvent(.began))
        scroll(InputEvent(.changed, dx: 10, time: 1.1))
        try check(abs((player.clock.seeking ?? 0) - 200 - slow * 1.5) < 0.001, "手势灵敏度")
        player.cancelPlaybackInput()
        try check(engine.paused && engine.positions.count == 1 && player.clock.seeking == nil, "失焦后保留暂停状态")
        player.clock.paused = false
        UserDefaults.standard.set(1.0, forKey: "trackpadSensitivity")
        scroll(InputEvent(.began, dy: 100))
        scroll(InputEvent(.changed, dx: -200))
        scroll(InputEvent(.ended))
        try check(player.volume == 78 && engine.positions.count == 1, "音量方向锁")
        for sign in [1, -1] {
            player.fullScreen = sign < 0
            for phase in [NSEvent.Phase.began, .changed, .changed, .ended] {
                _ = player.pinchVideo(InputEvent(phase, dx: CGFloat(sign) * 0.15), inside: true)
            }
        }
        try check(window.requests == 2, "捏合进退各一次")
        player.fullScreen = false
        print("PASS player surface enable, sensitivity, speed preview, direction lock, one seek on release, cancel, volume and pinch")

        @discardableResult func key(_ chars: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = [],
                                    up: Bool = false) -> Bool {
            let event = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            return player.handlePlaybackKey(event, library: library)
        }
        let left = "\u{f702}", right = "\u{f703}", down = "\u{f701}"
        key(left, 123)
        try await Task.sleep(for: .milliseconds(470))
        try check(player.clock.seeking == 180 && engine.positions.count == 1, "按住快退")
        key(left, 123, up: true)
        try check(engine.positions == [200 + slow + fast, 180], "松手快退")
        key(right, 124)
        try await Task.sleep(for: .milliseconds(250))
        try check(player.clock.speed == 3, "临时 3 倍速")
        player.cancelPlaybackInput()
        try check(player.clock.speed == player.rate, "失焦恢复倍速")
        key(down, 125)
        try await Task.sleep(for: .milliseconds(193))
        key(down, 125, up: true)
        try check(player.volume == 58, "按住音量每次 10%")
        key("m")
        key("m")
        try check(player.volume == 58, "静音恢复")
        key("2", 19, .shift)
        try check(player.rate == 2, "Shift+2")
        key(",")
        try check(player.rate == 1.75, "逗号减速")
        key(".")
        try check(player.rate == 2, "句号加速")
        key(".")
        key(".")
        try check(player.rate == 3, "原版 2 倍后应为 3 倍并封顶")
        key(",")
        try check(player.rate == 2, "原版 3 倍减速回到 2 倍")
        key("1", 18, .shift)
        try check(player.rate == 1, "Shift+1")
        try check(!key("1", 18, .command) && !key(down, 125, .option) && !key("w", 13, .command)
                  && !key(right, 124, .option, up: true), "组合键应留给窗口")
        key("f", 3, .shift)
        key("l")
        try check(player.controlsLocked && !scroll(InputEvent(.began, dx: 100)), "窗口内全屏锁定")
        key("f")
        try check(!player.controlsLocked && !player.theater, "退出全屏解除锁定")
        print("PASS original arrows, volume repeat, mute, speed steps and presets, lock, fullscreen and modifier isolation")

        library.account = Profile(name: "测试", avatar: "", mid: 9)
        key("w")
        try check(player.choosingCoins, "投币打开确认")
        player.choosingCoins = false
        key("r")
        key("r", up: true)
        try check(library.presentation.spaces.isEmpty, "短按 R 误触")
        key("q")
        try await Task.sleep(for: .milliseconds(1550))
        key("q", up: true)
        guard case .confirm(_, _, .triple(9))? = library.presentation.spaces.last?.route else {
            throw ClientError("长按三连应等待用户确认")
        }
        key("\r", 36)
        guard case .bullet? = library.presentation.spaces.last?.route else { throw ClientError("回车应打开发弹幕窗口") }
        print("PASS W opens coin confirmation, short R cancels, hold Q asks before triple, Return opens composer")
    }
}
