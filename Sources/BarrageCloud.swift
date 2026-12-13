import SwiftUI
import zlib

struct BulletRule: Identifiable, Equatable {
    var id: Int
    var type: Int
    var value: String

    init?(_ row: Object) {
        id = row.int("id")
        type = row.int("type")
        value = row.text("filter")
        guard id > 0, (0...2).contains(type), !value.isEmpty else { return nil }
    }
    static func value(_ raw: String, type: Int) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 1024 else { throw ClientError("请输入有效的弹幕屏蔽规则") }
        if type == 1, let issue = FilterPattern(text).issue { throw ClientError(issue) }
        if type == 2 {
            guard let uid = UInt64(text), uid > 0 else { throw ClientError("请输入用户的数字 UID") }
            let bytes = Array(String(uid).utf8)
            return String(crc32(0, bytes, UInt32(bytes.count)), radix: 16)
        }
        return text
    }
}

extension BiliService {
    func cloudBullets() async throws -> [BulletRule] {
        let current = session
        let rows = try await request("/x/dm/filter/user").object("data").items("rule")
        guard current === session else { throw CancellationError() }
        return rows.compactMap(BulletRule.init)
    }
    func addBulletRule(_ value: String, type: Int, user: Int) async throws -> BulletRule {
        let row = try await request(
            "/x/dm/filter/user/add", form: ["type": String(type), "filter": value], user: user
        )
        .object("data")
        guard let rule = BulletRule(row) else { throw ClientError("站点已接受请求，请刷新后核对规则") }
        return rule
    }
    func deleteBulletRule(_ id: Int, user: Int) async throws {
        _ = try await request("/x/dm/filter/user/del", form: ["ids": String(id)], user: user)
    }
}

@MainActor final class BarrageCloud: ObservableObject {
    static let shared = BarrageCloud()
    @Published private(set) var user: Int?
    @Published private(set) var rows = [BulletRule]()
    @Published var busy = false
    @Published var error: String?
    @Published var showing = false
    @Published var field = ""
    @Published var kind = 0
    @Published var deletion: BulletRule?
    private(set) var words = [String]()
    private(set) var patterns = [FilterPattern]()
    private(set) var owners = Set<String>()
    private var epoch = 0

    private func replace(_ values: [BulletRule]) {
        words = values.filter { $0.type == 0 }.map(\.value)
        patterns = values.filter { $0.type == 1 }.map { FilterPattern($0.value) }
        owners = Set(values.filter { $0.type == 2 }.map { $0.value.lowercased() })
        rows = values
    }
    func reset() {
        epoch += 1
        replace([])
        user = nil
        error = nil
        deletion = nil
        field = ""
        busy = false
        showing = false
    }
    func refresh(for account: Int? = nil) async {
        guard !busy, account == nil || user != account else { return }
        let token = epoch
        busy = true
        error = nil
        defer { if epoch == token { busy = false } }
        do {
            let current: Int
            if let account {
                current = account
            } else if let profile = try await BiliService.shared.account() {
                current = profile.mid
            } else {
                throw ClientError("登录后可以管理账号弹幕屏蔽规则")
            }
            try Task.checkCancellation()
            guard epoch == token else { return }
            if current != user {
                user = nil
                replace([])
            }
            let values = try await BiliService.shared.cloudBullets()
            try Task.checkCancellation()
            guard epoch == token else { return }
            user = current
            replace(values)
        } catch { if epoch == token && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    func change(removing: BulletRule? = nil) {
        guard let account = user, !busy else { return }
        let token = epoch
        let kind = kind
        let field = field
        busy = true
        error = nil
        Task {
            defer { if epoch == token { busy = false } }
            do {
                if let removing {
                    try await BiliService.shared.deleteBulletRule(removing.id, user: account)
                    if epoch == token { replace(rows.filter { $0.id != removing.id }) }
                } else {
                    let value = try BulletRule.value(field, type: kind)
                    let rule = try await BiliService.shared.addBulletRule(value, type: kind, user: account)
                    if epoch == token {
                        self.field = ""
                        replace(rows.filter { $0.id != rule.id } + [rule])
                    }
                }
            } catch { if epoch == token { self.error = error.localizedDescription } }
        }
    }
}

struct CloudBulletControl: View {
    @ObservedObject private var model = BarrageCloud.shared
    var body: some View {
        Button("管理账号弹幕屏蔽规则…") { model.showing = true }
            .childWindow("账号弹幕屏蔽规则", isPresented: $model.showing) {
                CloudBulletPanel(model: model)
            }
    }
}

private struct CloudBulletPanel: View {
    @ObservedObject var model: BarrageCloud
    @Environment(\.closePanel) private var closePanel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("账号弹幕屏蔽规则").font(.headline)
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("刷新") { Task { await model.refresh() } }.disabled(model.busy)
                Button("完成") { closePanel() }.keyboardShortcut(.defaultAction).disabled(model.busy)
            }
            Text("添加和删除会同步至哔哩哔哩账号。本机屏蔽词仍单独保留。").foregroundStyle(.secondary)
            Picker("分类", selection: $model.kind) {
                Text("关键词").tag(0)
                Text("正则表达式").tag(1)
                Text("用户").tag(2)
            }.pointerHighlight().pickerStyle(.segmented).onChange(of: model.kind) { _, _ in model.field = "" }
                .disabled(model.busy)
            HStack {
                TextField(model.kind == 2 ? "数字 UID，提交时转为用户标识" : "输入屏蔽规则", text: $model.field).pointerHighlight()
                Button("添加到账户") { model.change() }.disabled(model.field.isEmpty)
            }.disabled(model.busy || model.user == nil)
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if model.kind == 1 && model.patterns.contains(where: { $0.issue != nil }) {
                Text("部分正则表达式格式无效，已跳过。").foregroundStyle(.secondary)
            }
            List(model.rows.filter { $0.type == model.kind }) { row in
                HStack {
                    Text(row.value).textSelection(.enabled)
                    Spacer()
                    Button("删除…", role: .destructive) { model.deletion = row }
                }.disabled(model.busy)
            }
        }.padding(20).frame(idealWidth: 540, idealHeight: 450)
            .panelCloseDisabled(model.busy)
            .task { await model.refresh() }
            .alert(
                "从账号删除此规则？",
                isPresented: Binding(
                    get: { model.deletion != nil }, set: { if !$0 { model.deletion = nil } }),
                presenting: model.deletion
            ) { row in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { model.change(removing: row) }
            } message: { row in
                Text(row.value)
            }
    }
}
