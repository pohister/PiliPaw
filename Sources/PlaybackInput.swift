import AppKit

// A hold belongs to one playback window. The renderer only receives the final
// seek, while the clock drives the same preview as the progress bar.
@MainActor final class PlaybackInput {
    enum Hold: Equatable { case back, volume(Int), triple(String) }
    var hold: Hold?
    var repeating: Task<Void, Never>?
    var favorite: Task<Void, Never>?
    var charging = false
    var slide: Slide?
    var pinch: CGFloat?

    struct Slide {
        enum Axis { case pending, time, volume }
        var axis = Axis.pending
        var x: CGFloat = 0
        var y: CGFloat = 0
        var last: TimeInterval
        let sensitivity: CGFloat
    }

    func cancelHold() {
        repeating?.cancel()
        repeating = nil
        hold = nil
        charging = false
    }
}

extension Playback {
    // Match the original player's default comma/period steps. The native
    // speed picker also offers 2.5, 3.5 and 4.
    private static var keyboardSpeeds: [Double] { SpeedSteps.custom ?? [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3] }
    private var jumpSeconds: Double {
        Double(UserDefaults.standard.object(forKey: "jumpInterval") as? Int ?? 10)
    }
    private var immersive: Bool { theater || fullScreen || window?.styleMask.contains(.fullScreen) == true }

    func cancelPlaybackInput() {
        releaseForward(cancelled: true)
        cancelSlide()
        input.pinch = nil
        if input.hold == .back && clock.seeking != nil { scrub(false, cancelled: true) }
        input.cancelHold()
    }

    func cancelSlide() {
        if input.slide?.axis == .time { scrub(false, cancelled: true) }
        input.slide = nil
    }

    // A gesture can only start on the video. A mouse wheel retains the original
    // volume behavior, while precise swipes lock their axis until lift-off.
    func slideVideo(_ event: NSEvent, inside: Bool, wheel: Bool) -> Bool {
        guard event.momentumPhase.isEmpty else { return false }
        if event.phase.isEmpty {
            guard inside, wheel, canUseSurface, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
            else { return false }
            adjustVolume(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.18 : 3))
            return true
        }
        if event.phase.contains(.began) {
            cancelSlide()
            guard inside, canUseSurface, clock.seeking == nil, input.hold == nil, !holdingForward,
                  event.hasPreciseScrollingDeltas, InputOptions.gestures else { return false }
            input.slide = .init(last: event.timestamp, sensitivity: InputOptions.sensitivity)
        }
        guard var slide = input.slide else { return false }
        if event.phase.contains(.cancelled) || !canUseSurface {
            cancelSlide()
            return true
        }
        if event.phase.contains(.ended) {
            if slide.axis == .time { scrub(false) }
            input.slide = nil
            return true
        }
        slide.x += event.scrollingDeltaX
        slide.y += event.scrollingDeltaY
        if slide.axis == .pending {
            guard max(abs(slide.x), abs(slide.y)) >= 4 else {
                input.slide = slide
                return true
            }
            if abs(slide.x) > abs(slide.y) * 1.2 {
                guard !video.live, clock.duration > 0 else { input.slide = nil; return false }
                slide.axis = .time
                scrub(true)
            } else {
                guard wheel else { input.slide = nil; return false }
                slide.axis = .volume
            }
        }
        if slide.axis == .time {
            let elapsed = max(1.0 / 120, event.timestamp - slide.last)
            let speed = min(1, abs(slide.x) / elapsed / 1600)
            let seconds = slide.x * (0.035 + 0.24 * speed * speed) * slide.sensitivity
            clock.seeking = min(clock.duration, max(0, (clock.seeking ?? clock.time) + seconds))
        } else {
            adjustVolume(slide.y * 0.18 * slide.sensitivity)
        }
        slide.last = event.timestamp
        slide.x = 0
        slide.y = 0
        input.slide = slide
        return true
    }

    func pinchVideo(_ event: NSEvent, inside: Bool) -> Bool {
        if event.phase.contains(.began) {
            input.pinch = nil
            guard inside, canUseSurface, InputOptions.gestures, clock.seeking == nil, input.slide == nil else { return false }
            input.pinch = 0
        }
        guard let start = input.pinch else { return false }
        if !canUseSurface || !event.phase.intersection([.ended, .cancelled]).isEmpty {
            input.pinch = nil
            return true
        }
        let scale = start + event.magnification
        input.pinch = scale
        guard abs(scale) * InputOptions.sensitivity >= 0.14 else { return true }
        input.pinch = nil
        if scale > 0, !fullScreen, window?.styleMask.contains(.fullScreen) != true {
            window?.toggleFullScreen(nil)
        } else if scale < 0 && immersive {
            togglePresentation(inWindow: false)
        }
        return true
    }

    private func adjustVolume(_ delta: Double) {
        let next = min(100, max(0, volume + delta))
        if next != volume { volume = next }
        reveal()
    }

    private func beginRepeat(_ hold: PlaybackInput.Hold, every milliseconds: Int) {
        input.hold = hold
        input.repeating = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
                guard let self, input.hold == hold else { return }
                switch hold {
                case .back:
                    if clock.seeking == nil { scrub(true) }
                    clock.seeking = max(0, (clock.seeking ?? clock.time) - jumpSeconds)
                case .volume(let step): adjustVolume(Double(step))
                case .triple: return
                }
            }
        }
    }

    private func beginTriple(_ key: String, library: Library) {
        input.hold = .triple(key)
        input.repeating = Task { [weak self, weak library] in
            do { try await Task.sleep(for: .milliseconds(255)) } catch { return }
            guard let self, let library else { return }
            input.charging = true
            if hasTriple {
                library.flash("已完成三连")
                return
            }
            library.flash("继续按住以确认三连")
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            input.cancelHold()
            confirmTriple(library)
        }
    }

    func confirmTriple(_ library: Library, held: Bool = false) {
        guard aid > 0 else { return }
        guard !hasTriple else { library.flash("已完成三连"); return }
        let action: Interaction
        if video.season {
            guard let episode = part?.episode else { library.flash("缺少番剧分集编号"); return }
            action = .episodeTriple(episode)
        } else { action = .triple(aid) }
        if held {
            library.perform(action, "三连成功")
            return
        }
        let name = video.title + (video.season ? " · " + (part?.name ?? "") : "")
        library.show(.confirm("确认三连", "将为「\(name)」点赞、投币并收藏，投出的硬币无法撤回。",
                              action), login: true, player: self)
    }

    func toggleFollow(_ library: Library) {
        if video.season {
            library.perform(.chase(video.id, !engagement.seasonFollowed), "追番状态已更新", then: refreshEngagement)
            return
        }
        guard let target = detail?.video, let mid = target.mid, mid > 0, library.account?.mid != mid else { return }
        if engagement.following {
            library.show(.confirm("取消关注", "确认取消关注 \(target.author)？", .follow(mid, 2)), login: true, player: self)
        } else {
            library.perform(.follow(mid, 1), "已关注", then: refreshEngagement)
        }
    }

    func toggleLater(_ library: Library) {
        var target = video
        if let bv = part?.bvid, bv.hasPrefix("BV") { target.id = bv }
        guard target.id.hasPrefix("BV") else { return }
        target.aid = aid
        let add = !inWatchLater
        library.perform(.later(target, add), add ? "已加入稍后再看" : "已移出稍后再看") { [weak self, aid] in
            if self?.aid == aid { self?.setLater(add) }
            if library.section == .later { library.reloadAfterChange() }
        }
    }

    private func quickFavorite(_ library: Library) {
        guard let user = library.account?.mid else { library.showLogin = true; return }
        guard input.favorite == nil else { return }
        input.favorite = Task { [weak self, weak library, aid, api] in
            defer { self?.input.favorite = nil }
            do {
                let folders = try await api.folders(mid: user, aid: aid)
                guard let self, let library, !Task.isCancelled, self.aid == aid, library.account?.mid == user else { return }
                let selected = Set(folders.filter(\.selected).map(\.id))
                if !selected.isEmpty {
                    library.show(.confirm("取消收藏", "从已选择的 \(selected.count) 个收藏夹中移除「\(video.title)」？",
                                          .favorite([aid], [], selected)), player: self)
                } else if let first = folders.first {
                    library.perform(.favorite([aid], [first.id], []), "已收藏至「\(first.title)」")
                } else {
                    library.show(.favorite([aid], nil), player: self)
                }
            } catch { if !Task.isCancelled { library?.flash(error.localizedDescription) } }
        }
    }

    private func changeEpisode(_ step: Int, library: Library) {
        guard let detail else { return }
        if detail.parts.count > 1, let current = detail.parts.firstIndex(where: { $0.id == part?.id }) {
            let index = current + (reversedEpisodes ? -step : step)
            if detail.parts.indices.contains(index) { choose(detail.parts[index]); return }
        }
        if let current = EpisodePanel.current(in: detail, collection: true, cid: part?.id),
           detail.collection.indices.contains(current + step) {
            let next = detail.collection[current + step].video
            if collectionQueue, step > 0, library.queue.first?.id == next.id {
                library.playNext(in: self)
            } else {
                collectionQueue = false
                load(next)
            }
            return
        }
        library.flash(step > 0 ? "已经是最后一集了" : "已经是第一集了")
    }

    @discardableResult
    func handlePlaybackKey(_ event: NSEvent, library: Library?) -> Bool {
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let arrow = event.specialKey
        if event.type == .keyUp {
            if arrow == .rightArrow && holdingForward { releaseForward(); return true }
            switch input.hold {
            case .back where arrow == .leftArrow:
                input.cancelHold()
                if clock.seeking != nil { scrub(false) } else { seek(clock.time - jumpSeconds) }
                return true
            case .volume(let step) where arrow == (step > 0 ? .upArrow : .downArrow):
                input.cancelHold()
                return true
            case .triple(let held) where held == key:
                let like = held == "q" && !input.charging && modifiers.isEmpty
                input.cancelHold()
                if like { library?.vote(.video(aid), current: engagement.liked ? 1 : 0) }
                return true
            default: return false
            }
        }
        guard event.type == .keyDown else { return false }
        if !event.isARepeat, case .triple = input.hold { input.cancelHold() }
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        let shift = modifiers == .shift
        if key == "f" {
            if !event.isARepeat {
                controlsLocked = false
                togglePresentation(inWindow: shift)
            }
            return true
        }
        if video.live, !shift, key == "q" || key == "r" {
            if !event.isARepeat { reload() }
            return true
        }
        guard ready else { return false }
        if shift {
            guard !video.live, !boosting else { return false }
            if event.keyCode == 18 || key == "1" { rate = 1 }
            else if event.keyCode == 19 || key == "2" { rate = 2 }
            else { return false }
            announce?(rate.speedLabel + " 播放")
            return true
        }
        if let arrow, [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(arrow) {
            if event.isARepeat { return true }
            guard input.hold == nil, !holdingForward, input.slide == nil, clock.seeking == nil else { return true }
            switch arrow {
            case .upArrow, .downArrow:
                let step = arrow == .upArrow ? 10 : -10
                adjustVolume(Double(step))
                beginRepeat(.volume(step), every: 150)
            case .leftArrow:
                if !video.live { beginRepeat(.back, every: 200) }
            case .rightArrow: pressForward()
            default: break
            }
            return true
        }
        guard !event.isARepeat else { return false }
        switch key {
        case " ": toggle()
        case "d": showBullets.toggle()
        case "p":
            guard !immersive || pip?.active == true else { return true }
            if let pip { controlsLocked = false; pip.toggle() }
            else { pipError = "当前画面暂不支持画中画" }
        case "m":
            mute()
            announce?(volume > 0 ? "取消静音" : "静音")
        case "s":
            if immersive, !audioOnly, let library { capture(false, library: library) }
        case "l":
            if immersive || pip?.active == true {
                controlsLocked.toggle()
                announce?(controlsLocked ? "控件已锁定，按 L 解锁" : "控件已解锁")
            }
        case "\r", "\u{3}":
            if let cut = ((source?.cuts ?? []) + sponsors).first(where: { $0.start <= clock.time && clock.time < $0.end }) {
                seek(cut.end)
                announce?("已跳过" + cut.text)
            } else if !local, video.live || part != nil {
                library?.show(.bullet(video, part, clock.time), login: true, player: self)
            }
        case ",", ".":
            guard !video.live, !boosting else { return true }
            let next = key == "." ? Self.keyboardSpeeds.first { $0 > rate } : Self.keyboardSpeeds.last { $0 < rate }
            if let next { rate = next }
            announce?(rate.speedLabel + " 播放")
        default:
            guard !local, !video.live, let library, aid > 0 else { return false }
            switch key {
            case "[", "]": changeEpisode(key == "[" ? -1 : 1, library: library)
            case "q", "r":
                guard input.hold == nil else { return true }
                beginTriple(key, library: library)
            case "w":
                if library.account == nil { library.showLogin = true }
                else if engagement.coins >= 2 { library.flash("已达到投币上限") }
                else { choosingCoins = true }
            case "e": quickFavorite(library)
            case "t", "v": toggleLater(library)
            case "g": toggleFollow(library)
            default: return false
            }
        }
        return true
    }
}
