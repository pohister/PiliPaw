import AppKit
import MediaPlayer
import SwiftUI

@MainActor final class DesktopPlayback {
    private weak var library: Library?
    private(set) weak var current: Playback?
    private var targets = [(MPRemoteCommand, Any)]()
    private var lastPublish: CFTimeInterval = 0
    private var lastRate = -1.0
    private var lastPosition = 0.0
    private var privateTitles = false

    func configure(_ library: Library, enabled: Bool, incognito: Bool) {
        self.library = library
        privateTitles = incognito
        if !enabled {
            if current != nil { clear() }
            for (command, token) in targets { command.removeTarget(token); command.isEnabled = false }
            targets = []
            return
        }
        if targets.isEmpty {
            let commands = MPRemoteCommandCenter.shared()
            func register(_ command: MPRemoteCommand, _ run: @escaping @MainActor (Playback, Library, MPRemoteCommandEvent) -> Void) {
                command.isEnabled = true
                let token = command.addTarget { [weak self] event in
                    Task { @MainActor in
                        guard let self, !self.targets.isEmpty, let current = self.current, let library = self.library, current.ready else { return }
                        run(current, library, event)
                    }
                    return .success
                }
                targets.append((command, token))
            }
            register(commands.playCommand) { player, _, _ in if player.clock.paused || player.clock.ended { player.toggle() } }
            register(commands.pauseCommand) { player, _, _ in player.yieldPlayback() }
            register(commands.togglePlayPauseCommand) { player, _, _ in player.toggle() }
            register(commands.nextTrackCommand) { player, library, _ in
                if library.hasNext { library.playNext(in: player) }
                else if let next = player.nextPart { player.choose(next, continuing: true) }
            }
            register(commands.previousTrackCommand) { player, _, _ in
                if let parts = player.detail?.parts, let current = parts.firstIndex(where: { $0.id == player.part?.id }),
                   parts.indices.contains(current + (player.reversedEpisodes ? 1 : -1)) {
                    player.choose(parts[current + (player.reversedEpisodes ? 1 : -1)], continuing: true)
                } else { player.seek(0) }
            }
            register(commands.changePlaybackPositionCommand) { player, _, event in
                if let change = event as? MPChangePlaybackPositionCommandEvent { player.seek(change.positionTime) }
            }
        }
        lastPublish = 0
        if let current { update(current, began: true) }
        else if let active = library.presentation.players.last(where: { $0.ready && !$0.clock.paused && !$0.clock.ended }) {
            update(active, began: true)
        }
    }
    func update(_ player: Playback, began: Bool) {
        guard !targets.isEmpty, player.ready else { return }
        if began { current = player }
        guard current === player else { return }
        let clock = player.clock
        let stamp = CACurrentMediaTime()
        let rate = clock.ended || clock.paused || clock.buffering ? 0.0 : clock.speed
        if !began && rate == lastRate && stamp - lastPublish < 5 &&
            abs(lastPosition + (stamp - lastPublish) * rate - clock.time) < 1 { return }
        lastRate = rate
        lastPosition = clock.time
        lastPublish = stamp
        var fields: [String:Any] = [
            MPMediaItemPropertyTitle: privateTitles ? "PiliPlus Native" : player.video.title,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyIsLiveStream: player.video.live,
        ]
        if !privateTitles { fields[MPMediaItemPropertyArtist] = player.video.author }
        if !player.video.live {
            fields[MPMediaItemPropertyPlaybackDuration] = clock.duration
            fields[MPNowPlayingInfoPropertyElapsedPlaybackTime] = clock.time
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = fields
        center.playbackState = clock.ended ? .stopped : clock.paused ? .paused : .playing
    }
    func release(_ player: Playback) {
        guard current === player else { return }
        clear()
        if let another = library?.presentation.players.last(where: { $0 !== player && $0.ready && !$0.clock.paused && !$0.clock.ended }) {
            update(another, began: true)
        }
    }
    private func clear() {
        current = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

extension Playback {
    func toggleMini() {
        guard let window, !fullScreen, !window.styleMask.contains(.fullScreen) else { return }
        if let normalFrame {
            window.level = .normal
            window.collectionBehavior = [.fullScreenPrimary]
            window.contentMinSize = CGSize(width:740, height:390)
            window.setFrame(window.constrainFrameRect(normalFrame, to: window.screen), display:true)
            self.normalFrame = nil
        } else {
            normalFrame = window.frame
            window.contentMinSize = CGSize(width:320, height:180)
            window.collectionBehavior = [.fullScreenAuxiliary]
            updateMiniLevel()
            let screen = window.screen?.visibleFrame ?? window.frame
            let w = min(520, screen.width * 0.42)
            let height = w * 9 / 16 + (window.frame.height - window.contentLayoutRect.height)
            window.setFrame(CGRect(x:screen.maxX-w-18, y:screen.minY+18, width:w, height:height), display:true)
        }
        reveal()
    }
    func updateMiniLevel() {
        if mini { window?.level = UserDefaults.standard.object(forKey: "miniOnTop") as? Bool == false ? .normal : .floating }
    }
}

struct MiniTransport: View {
    @ObservedObject var player: Playback
    @ObservedObject var clock: PlayClock
    @ObservedObject var library: Library
    var body: some View {
        VStack {
            Spacer()
            HStack {
                Button(action: player.toggle) { Image(systemName: clock.paused || clock.ended ? "play.fill" : "pause.fill") }
                if !player.video.live {
                    Slider(value: Binding(get: { clock.seeking ?? clock.time }, set: { clock.seeking = $0 }),
                           in: 0...max(clock.duration, 1), onEditingChanged: { player.scrub($0) })
                        .accessibilityLabel("进度")
                } else { Spacer(); Text("直播中"); Spacer() }
                Button(action: player.mute) {
                    Image(systemName: player.volume > 0 ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .frame(width: 23, height: 20).contentShape(Rectangle())
                }.accessibilityLabel(player.volume == 0 ? "取消静音" : "静音")
                if library.hasNext { Button("下一个", systemImage: "forward.end.fill") { library.playNext(in: player) }.labelStyle(.iconOnly) }
                Button("退出迷你播放器", systemImage: "rectangle.expand.vertical", action: player.toggleMini).labelStyle(.iconOnly)
            }.buttonStyle(.plain).foregroundStyle(.white).padding(12)
                .glassEffect(.regular.tint(Color.black.opacity(0.35)), in: .capsule).padding(10)
        }.environment(\.colorScheme, .dark)
    }
}
