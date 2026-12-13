import SwiftUI

// Reuse a small number of native cells even for a full multi-hour archive.
// Search produces a snapshot, so scrolling never filters or compares the list.
struct BulletTable: NSViewRepresentable {
    let player: Playback
    let library: Library
    let state: SheetState
    let rows: [Bullet]
    let revision: Int
    let query: String
    let liked: Set<String>

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let table = Table()
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowHeight = 40
        table.selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: .init("bullet"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.autoresizingMask = .width
        table.delegate = table
        table.dataSource = table
        table.setAccessibilityLabel("弹幕列表")
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? Table else { return }
        let old = table.source
        table.source = self
        if old?.revision != revision || old?.query != query || old?.rows.count != rows.count ||
           old?.player !== player {
            table.reloadData()
            if old?.query != query || old?.player !== player { scroll.contentView.scroll(to: .zero) }
        } else if old?.liked != liked {
            let visible = table.rows(in: table.visibleRect)
            for index in visible.location..<NSMaxRange(visible) {
                (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? Row)?.setLiked(liked.contains(rows[index].id))
            }
        }
    }

    final class Table: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
        var source: BulletTable?
        func numberOfRows(in tableView: NSTableView) -> Int { source?.rows.count ?? 0 }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let source, let column else { return nil }
            let view = makeView(withIdentifier: column.identifier, owner: nil) as? Row ?? Row(frame: .zero)
            view.identifier = column.identifier
            view.bind(source.rows[row], in: source)
            return view
        }
    }

    final class Row: NSTableCellView {
        private let time = NSButton()
        private let message = NSTextField(wrappingLabelWithString: "")
        private let like = NSButton(), blockAuthor = NSButton(), blockText = NSButton(), more = NSButton()
        private var action: BarrageAction?
        private var start = 0.0
        private weak var library: Library?
        private weak var state: SheetState?

        override init(frame: NSRect) {
            super.init(frame: frame)
            func button(_ view: NSButton, _ symbol: String?, _ title: String, _ selector: Selector) {
                view.isBordered = false
                view.title = ""
                view.target = self
                view.action = selector
                view.contentTintColor = .secondaryLabelColor
                view.toolTip = title
                view.setAccessibilityLabel(title)
                if let symbol {
                    view.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                    view.imagePosition = .imageOnly
                }
                addSubview(view)
            }
            button(time, nil, "跳转到弹幕时间", #selector(seek))
            time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            time.contentTintColor = .controlAccentColor
            message.isSelectable = true
            message.maximumNumberOfLines = 2
            message.lineBreakMode = .byWordWrapping
            message.cell?.truncatesLastVisibleLine = true
            message.font = .systemFont(ofSize: 13)
            addSubview(message)
            button(like, "hand.thumbsup", "赞", #selector(vote))
            button(blockAuthor, "person.slash", "屏蔽此人", #selector(blockUser))
            button(blockText, "text.badge.minus", "屏蔽此内容", #selector(blockMessage))
            button(more, "ellipsis.circle", "复制或举报弹幕", #selector(showMenu))
        }
        required init?(coder: NSCoder) { fatalError() }

        func bind(_ bullet: Bullet, in source: BulletTable) {
            action = BarrageAction(player: source.player, bullet: bullet)
            library = source.library
            state = source.state
            start = bullet.start
            time.title = clockText(start)
            time.setAccessibilityLabel("跳转到 " + time.title)
            message.stringValue = bullet.text
            message.toolTip = bullet.text
            like.isHidden = action?.canLike != true
            blockAuthor.isHidden = bullet.owner.isEmpty
            setLiked(source.liked.contains(bullet.id))
            needsLayout = true
        }
        func setLiked(_ selected: Bool) {
            like.image = NSImage(systemSymbolName: selected ? "hand.thumbsup.fill" : "hand.thumbsup", accessibilityDescription: nil)
            like.contentTintColor = selected ? .systemRed : .secondaryLabelColor
            like.toolTip = selected ? "取消赞" : "赞"
            like.setAccessibilityLabel(like.toolTip)
        }
        override func layout() {
            super.layout()
            let h = bounds.height
            time.frame = NSRect(x: 0, y: 0, width: 65, height: h)
            var right = bounds.maxX - 8
            for view in [more, blockText, blockAuthor, like] where !view.isHidden {
                right -= 29
                view.frame = NSRect(x: right, y: 0, width: 29, height: h)
            }
            let width = max(0, right - 74)
            message.preferredMaxLayoutWidth = width
            let height = min(h, message.sizeThatFits(NSSize(width: width, height: h)).height)
            message.frame = NSRect(x: 68, y: floor((h - height) / 2), width: width, height: height)
        }
        @objc private func seek() {
            action?.player.seek(start)
            action?.player.window?.makeKeyAndOrderFront(nil)
        }
        @objc private func vote() { if let library { action?.like(library) } }
        @objc private func blockUser() {
            action?.block(sender: true)
            state?.feedback = "已屏蔽这位用户"
        }
        @objc private func blockMessage() {
            action?.block(sender: false)
            state?.feedback = "已加入屏蔽词"
        }
        @objc private func showMenu() {
            guard let library else { return }
            action?.menu(at: NSPoint(x: 0, y: more.bounds.maxY), in: more, library: library, destination: nil)
        }
    }
}
