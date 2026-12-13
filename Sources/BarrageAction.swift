import AppKit
import SwiftUI

/// Capture the selected message and the account when the menu opens. Never
/// retarget a pending action to another part, room or account.
@MainActor struct BarrageAction {
    let player: Playback
    let user: Int?
    let room: String?
    let cid: Int?
    let id: String
    let owner: String
    let text: String
    let live: RoomLine?

    init(player: Playback, bullet: Bullet) {
        self.player = player
        user = player.user
        room = player.video.live ? String(player.video.id.dropFirst(5)) : nil
        cid = room == nil ? player.part?.id : nil
        id = bullet.id
        owner = bullet.owner
        text = bullet.text
        live = room == nil ? nil : player.liveLines.last { $0.id == bullet.id }
    }

    init(player: Playback, line: RoomLine) {
        self.player = player
        user = player.user
        room = String(player.video.id.dropFirst(5))
        cid = nil
        id = line.id
        owner = String(line.uid)
        text = line.text
        live = line
    }
    var canLike: Bool { cid != nil && (UInt64(id) ?? 0) > 0 }
    var canReport: Bool {
        if room == nil { return canLike }
        guard let live, live.uid > 0, live.reportType != nil else { return false }
        return !live.reportTime.isEmpty && !live.reportSign.isEmpty
    }

    func copy() {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(text, forType: .string) { player.announce?("已复制弹幕") } else { player.announce?("无法写入剪贴板") }
    }

    func block(sender: Bool) {
        let key =
            room == nil
            ? (sender ? "bulletOwnerBlock" : "bulletBlock") : (sender ? "liveBlockUsers" : "liveBlockWords")
        let defaults = UserDefaults.standard
        let value = sender ? owner : text
        var items = (defaults.string(forKey: key) ?? "").split(separator: "\n").map(String.init)
        for term in value.components(separatedBy: .newlines) where !term.isEmpty && !items.contains(term) {
            items.append(term)
        }
        defaults.set(items.joined(separator: "\n"), forKey: key)
        player.announce?(sender ? "已在本机屏蔽发送者" : "已加入本机屏蔽词")
    }

    private func send(_ note: String, operation: @escaping (Int) async throws -> Void) {
        guard let user, user > 0, player.user == user else {
            player.announce?("请先登录并重新选择弹幕")
            return
        }
        Task {
            do {
                try await operation(user)
                if player.user == user { player.announce?(note) }
            } catch {
                if player.user == user { player.announce?(error.localizedDescription) }
            }
        }
    }

    func like(_ library: Library) {
        guard canLike, let cid, user == player.user, user == library.account?.mid else { return }
        library.vote(.bullet(cid: cid, id: id), current: library.likedBullets.contains(id) ? 1 : 0)
    }

    static let videoReasons = [
        1: "违法违禁", 2: "色情低俗", 3: "赌博诈骗", 4: "人身攻击", 5: "侵犯隐私", 6: "垃圾广告",
        7: "引战", 8: "剧透", 9: "恶意刷屏", 10: "视频无关", 11: "其他", 12: "青少年不良信息", 13: "违法信息外链",
    ]
    static let liveReasons = [1: "违法违规", 2: "低俗色情", 3: "垃圾广告", 4: "辱骂引战", 5: "政治敏感", 6: "青少年不良信息", 0: "其他"]

    func report() {
        guard canReport else { return }
        guard let user, player.user == user else {
            player.announce?("请先登录后再举报")
            return
        }
        let alert = NSAlert()
        alert.messageText = room == nil ? "举报视频弹幕" : "举报直播弹幕"
        alert.informativeText = "确认使用当前账号向哔哩哔哩举报以下内容？\n\n" + String(text.prefix(180))
        let reasons = room == nil ? Self.videoReasons : Self.liveReasons
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.addItem(withTitle: "请选择举报原因")
        picker.lastItem?.tag = -1
        for key in reasons.keys.sorted() {
            picker.addItem(withTitle: reasons[key]!)
            picker.lastItem?.tag = key
        }
        let detail = NSTextField(string: "")
        detail.placeholderString = "选择「其他」时请填写原因"
        let panel = NSStackView(views: room == nil ? [picker, detail] : [picker])
        panel.orientation = .vertical
        panel.alignment = .leading
        panel.spacing = 8
        panel.frame = NSRect(x: 0, y: 0, width: 300, height: room == nil ? 62 : 30)
        picker.widthAnchor.constraint(equalToConstant: 300).isActive = true
        if room == nil { detail.widthAnchor.constraint(equalToConstant: 300).isActive = true }
        alert.accessoryView = panel
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "提交举报")
        while alert.runModal() == .alertSecondButtonReturn {
            let reason = picker.selectedTag()
            guard let description = reasons[reason] else {
                alert.messageText = "请选择举报原因后再提交"
                continue
            }
            let content = detail.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if room == nil && reason == 11 && content.isEmpty {
                alert.messageText = "请填写具体原因"
                continue
            }
            send("已提交举报") { user in
                if let room, let live, let type = live.reportType {
                    let fields = [
                        "id": "0", "roomid": room, "tuid": String(live.uid), "msg": text,
                        "reason": description, "ts": live.reportTime, "sign": live.reportSign,
                        "reason_id": String(reason), "token": "", "dm_type": String(type),
                        "id_str": live.id, "visit_id": "",
                    ]
                    _ = try await BiliService.shared.request(
                        "/xlive/web-ucenter/v1/dMReport/Report",
                        host: "api.live.bilibili.com", referer: "https://live.bilibili.com/" + room, form: fields,
                        user: user)
                } else if let cid {
                    var fields = [
                        "cid": String(cid), "dmid": id, "reason": String(reason), "block": "false",
                        "originCid": String(cid), "polaris_app_id": "100", "polaris_platform": "5",
                        "spmid": "333.788.0.0", "from_spmid": "333.788.0.0",
                        "statistics": #"{"appId":100,"platform":5,"abtest":"","version":""}"#,
                    ]
                    if reason == 11 { fields["content"] = content }
                    _ = try await BiliService.shared.request("/x/dm/report/add", form: fields, user: user)
                }
            }
            return
        }
    }

    /// Navigation is only dispatched by an explicit native menu selection.
    /// Re-check the account and the playing content after the menu is dismissed.
    private func open(_ destination: BASDestination, origin: String, library: Library) {
        guard player.window != nil, player.user == user, player.video.id == origin, player.part?.id == cid,
            !player.video.live, player.showBullets, UserDefaults.standard.bool(forKey: "bulletClick"),
            !UserDefaults.standard.bool(forKey: "hideBAS")
        else { return }
        switch destination {
        case .seek(let time):
            guard player.clock.duration > 0, time <= player.clock.duration else {
                player.announce?("目标时间超出当前视频长度")
                return
            }
            player.seek(time)
        case .video(let code, let page, let time):
            var item = Video(id: code, title: code)
            item.partIndex = page
            item.resume = time
            library.open(item)
        case .archive(let aid, let page, let time):
            guard case .video(let code) = SocialLink.archive(aid) else { return }
            var item = Video(id: code, title: "av\(aid)")
            item.partIndex = page
            item.resume = time
            library.open(item)
        case .series(let season, let episode, let time):
            guard let key = episode.map({ "ep\($0)" }) ?? season.map({ "ss\($0)" }), var item = Video.pgc(key) else {
                return
            }
            item.resume = time
            library.open(item)
        }
    }
    func menu(at point: CGPoint, in view: NSView, library: Library, destination: BASDestination?) {
        let menu = NSMenu()
        let title = String(text.prefix(30)).components(separatedBy: .newlines).joined(separator: " ")
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        if let destination {
            let origin = player.video.id
            menu.addItem(
                BarrageOption(destination.label) {
                    DispatchQueue.main.async { open(destination, origin: origin, library: library) }
                })
            menu.addItem(.separator())
        }
        if canLike {
            let title = library.likedBullets.contains(id) ? "取消点赞" : "点赞"
            menu.addItem(BarrageOption(title) { like(library) })
        }
        menu.addItem(BarrageOption("复制弹幕", copy))
        menu.addItem(BarrageOption("在本机屏蔽此内容") { block(sender: false) })
        if !owner.isEmpty && owner != "0" {
            menu.addItem(BarrageOption("在本机屏蔽此用户") { block(sender: true) })
        }
        if canReport { menu.addItem(BarrageOption("举报…") { DispatchQueue.main.async { report() } }) }
        menu.popUp(positioning: nil, at: point, in: view)
    }
}

private final class BarrageOption: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) {
        run = {}
        super.init(coder: coder)
    }
    @objc private func invoke() { run() }
}
