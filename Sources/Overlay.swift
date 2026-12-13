import QuartzCore
import SwiftUI

struct TimedOverlay: View {
    @ObservedObject var player: Playback
    @ObservedObject var clock: PlayClock
    let theater: () -> Void
    let library: Library
    @StateObject private var target = BulletHitTarget()
    @ObservedObject private var cloud = BarrageCloud.shared
    @AppStorage("bulletClick") var click = false
    @AppStorage("bulletHover") var hover = false
    @AppStorage("bulletSize") var size = 19.0
    @AppStorage("bulletOpacity") var opacity = 0.85
    @AppStorage("bulletDuration") var duration = 7.0
    @AppStorage("bulletCoverage") var coverage = 1.0
    @AppStorage("hideRolling") var hideRolling = false
    @AppStorage("hideTop") var hideTop = false
    @AppStorage("hideBottom") var hideBottom = false
    @AppStorage("hideReverse") var hideReverse = false
    @AppStorage("hideAdvanced") var hideAdvanced = false
    @AppStorage("hideBAS") var hideBAS = false
    @AppStorage("bulletWhite") var white = false
    @AppStorage("bulletWeight") var weight = 0.0
    @AppStorage("mergeBullets") var merge = false
    @AppStorage("bulletBlock") var blocked = ""
    @AppStorage("bulletOwnerBlock") var owners = ""
    @AppStorage("captionBottom") var captionBottom = 20.0
    @AppStorage("captionSize") var captionSize = 20.0
    @AppStorage("captionDelay") var delay = 0.0
    @AppStorage("secondaryDelay") var secondaryDelay = 0.0
    @AppStorage("captionOpacity") var captionOpacity = 0.65
    @AppStorage("hideSuperChat") var hideSuperChat = false
    @AppStorage("liveHideEmoji") var liveHideEmoji = false
    @AppStorage("liveHideColor") var liveHideColor = false
    @AppStorage("liveBlockWords") var liveWords = ""
    @AppStorage("liveBlockUsers") var liveUsers = ""

    var style: BulletStyle {
        let live = player.video.live
        let useCloud = !live && cloud.user != nil && cloud.user == player.user
        let hide = Set([
            hideTop ? 5 : 0, hideBottom ? 4 : 0, hideRolling ? 1 : 0,
            hideReverse ? 6 : 0, hideAdvanced ? 7 : 0, hideBAS ? 9 : 0,
        ])
        let terms =
            live
            ? liveWords.split(separator: "\n").map(String.init) + player.liveShield.words
            : blocked.split(separator: "\n").map(String.init)
        let people =
            live
            ? Set(liveUsers.split(separator: "\n").map(String.init)).union(player.liveShield.users.keys)
            : Set(owners.split(separator: "\n").map(String.init))
        return BulletStyle(
            size: size, duration: duration, coverage: coverage, hiddenModes: hide,
            merge: merge, blocked: useCloud ? terms + cloud.words : terms,
            blockedUsers: useCloud ? people.union(cloud.owners) : people, weight: live ? 0 : Int(weight),
            white: live ? liveHideColor : white, hideEmoji: live && liveHideEmoji,
            patterns: useCloud ? cloud.patterns : [])
    }
    var body: some View {
        let time = clock.seeking ?? clock.time
        ZStack(alignment: .bottom) {
            if player.showBullets && (!player.bullets.isEmpty || player.video.live) {
                let options = style
                BulletSurface(
                    entries: player.bullets, timeline: clock.timeline, preview: clock.seeking,
                    opacity: opacity, style: options, target: target, hover: hover)
                if player.video.live && !hideSuperChat,
                    let card = player.highlights.last(where: {
                        ($0.expiry == 0 || Double($0.expiry) > Date().timeIntervalSince1970)
                            && !options.blockedUsers.contains(String($0.uid))
                            && player.liveShield.allows($0) && !$0.text.matchesBlockedWords(liveWords)
                    })
                {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(card.author)    ¥\(card.price)").font(.headline).foregroundStyle(.yellow)
                        Text(card.text).font(.body).lineLimit(4).foregroundStyle(.white)
                    }.padding(14).frame(maxWidth: 290, alignment: .leading)
                        .background(.black.opacity(0.73), in: .rect(cornerRadius: 15))
                        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            let primary = player.primaryText.text(at: time - delay)
            let secondary = player.secondaryText.text(at: time - delay - secondaryDelay)
            if primary != nil || secondary != nil {
                VStack(spacing: 3) {
                    if let primary { Text(primary).font(.system(size: captionSize, weight: .semibold)) }
                    if let secondary { Text(secondary).font(.system(size: captionSize * 0.86, weight: .medium)) }
                }.multilineTextAlignment(.center)
                    .foregroundStyle(.white).padding(7).background(.black.opacity(captionOpacity), in: .rect(cornerRadius: 5))
                    .padding(.bottom, player.controlsVisible ? max(98, captionBottom) : captionBottom)
            }
            GeometryReader { bounds in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onTapGesture(count: 2, coordinateSpace: .local) { point in
                        target.clear()
                        let position = point.x / max(1, bounds.size.width)
                        if !player.video.live, UserDefaults.standard.bool(forKey: "doubleTapSeek"),
                            position < 0.33 || position > 0.67
                        {
                            let jump = Double(UserDefaults.standard.object(forKey: "jumpInterval") as? Int ?? 10)
                            player.seek(clock.time + (position < 0.5 ? -jump : jump))
                        } else {
                            theater()
                        }
                    }
                    .onTapGesture(coordinateSpace: .local) { point in
                        guard click, player.showBullets, let view = target.view, let item = target.tapped(at: point)
                        else {
                            player.toggle()
                            return
                        }
                        let action = BarrageAction(player: player, bullet: item)
                        action.menu(
                            at: view.localPoint(point), in: view, library: library,
                            destination: item.motion?.destination)
                        view.hover(at: nil)
                    }
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { target.press(at: $0.startLocation) }
                            .onEnded { _ in target.release() },
                        isEnabled: click && player.showBullets
                    )
                    .onContinuousHover { phase in
                        guard hover, player.showBullets, let view = target.view else { return }
                        if case .active(let point) = phase { view.hover(at: point) } else { view.hover(at: nil) }
                    }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .task(id: player.user) {
                if let account = player.user, !player.video.live, !player.local { await cloud.refresh(for: account) }
            }
    }
}

extension String {
    func matchesBlockedWords(_ terms: String) -> Bool {
        terms.split(separator: "\n").contains { localizedCaseInsensitiveContains(String($0)) }
    }
}

struct BarragePreferences: View {
    @AppStorage("bulletClick") var click = false
    @AppStorage("bulletHover") var hover = false
    @AppStorage("hideReverse") var hideReverse = false
    @AppStorage("hideAdvanced") var hideAdvanced = false
    @AppStorage("hideBAS") var hideBAS = false
    @AppStorage("bulletWhite") var white = false
    @AppStorage("bulletWeight") var weight = 0.0
    @AppStorage("bulletOwnerBlock") var owners = ""
    var body: some View {
        Toggle("单击弹幕打开操作菜单", isOn: $click)
        if click {
            Text("单击 BAS 按钮先显示跳转目标。选择菜单里的定位或打开命令后才会跳转。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Toggle("鼠标悬停时定住当前弹幕", isOn: $hover)
        Toggle("隐藏逆向弹幕", isOn: $hideReverse)
        Toggle("隐藏高级弹幕", isOn: $hideAdvanced)
        Toggle("隐藏 BAS 文字与图形动画", isOn: $hideBAS)
        Toggle("视频弹幕统一为白色", isOn: $white)
        Slider(value: $weight, in: 0...10, step: 1) { Text("最低弹幕权重 \(Int(weight))") }.pointerHighlight()
        CloudBulletControl()
        DisclosureGroup {
            Text("按发送者标识匹配，每行一个。可在弹幕列表添加。").foregroundStyle(.secondary).font(.caption)
            TextEditor(text: $owners).pointerHighlight().frame(minHeight: 55)
        } label: { Text("已屏蔽的发送者").pointerHighlight() }
    }
}
