import SwiftUI

enum DustbinAction: String {
    case read = "全部标记已读"
    case clear = "清空被拦截消息"
    var path: String {
        "/session_svr/v1/session_svr/" + (self == .clear ? "batch_rm_dustbin" : "batch_update_dustbin_ack")
    }
}

extension PeopleModel {
    func performDustbin(_ action: DustbinAction, user: Int) {
        guard !busy, scope == .dustbin else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                _ = try await api.request(
                    action.path, host: "api.vc.bilibili.com", referer: "https://message.bilibili.com/", form: [:],
                    user: user)
                dustbinCount = 0
                if action == .clear {
                    entries = []
                    more = false
                    page = 0
                    cursor = ""
                } else {
                    for index in entries.indices { entries[index].unread = 0 }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct DustbinControls: View {
    @ObservedObject var model: PeopleModel
    let user: Int
    var body: some View {
        Menu("管理") {
            ForEach([DustbinAction.read, .clear], id: \.self) { operation in
                Button(operation.rawValue, role: operation == .clear ? .destructive : nil) {
                    model.dustbinAction = operation
                    model.confirmDustbin = true
                }
            }
        }.fixedSize().disabled(user == 0 || model.busy || model.entries.isEmpty)
            .alert(model.dustbinAction.rawValue + "？", isPresented: $model.confirmDustbin) {
                Button("取消", role: .cancel) {}
                Button(model.dustbinAction.rawValue, role: model.dustbinAction == .clear ? .destructive : nil) {
                    model.performDustbin(model.dustbinAction, user: user)
                }
            } message: {
                Text(model.dustbinAction == .clear ? "删除账号中所有被拦截的会话，包括未加载的内容。此操作无法撤销。" : "将账号中所有被拦截的消息标为已读，包括未加载的内容。")
            }
    }
}

struct SocialReport {
    let mid: Int
    let message: String?
    var profile = Set<Int>()
    var reason = -1
    var details = ""
    static let targets = ["头像违规", "昵称违规", "签名违规"]
    static let memberReasons = ["色情低俗", "不实信息", "违禁", "人身攻击", "赌博诈骗", "违规引流外链"]
    static let messageReasons = ["其他问题", "色情低俗", "政治敏感", "违法有害", "广告骚扰", "人身攻击", "诈骗"]

    func fields(user: Int) throws -> [String: String] {
        guard user > 0, mid > 0, user != mid else { throw ClientError("请确认当前账号和举报对象") }
        if let message {
            guard let key = UInt64(message), key > 0, Self.messageReasons.indices.contains(reason) else {
                throw ClientError("请确认消息编号并选择举报原因")
            }
            let explanation = details.trimmingCharacters(in: .whitespacesAndNewlines)
            guard reason != 0 || !explanation.isEmpty else { throw ClientError("请填写其他问题的具体说明") }
            let evidence: Object = ["group_id": 0, "msg_key": message]
            let comment = String(decoding: try JSONSerialization.data(withJSONObject: evidence), as: UTF8.self)
            return [
                "biz_code": "4", "accused_uid": "\(mid)", "object_id": "\(mid)", "reason_type": "\(reason)",
                "reason_desc": explanation.isEmpty ? Self.messageReasons[reason] : explanation, "module": "604",
                "comment": comment, "extra": "{\"msg_keys\":[]}",
            ]
        }
        guard !profile.isEmpty, profile.allSatisfy({ (1...Self.targets.count).contains($0) }) else {
            throw ClientError("请选择要举报的资料")
        }
        var fields = ["mid": "\(mid)", "reason": profile.sorted().map(String.init).joined(separator: ",")]
        if Self.memberReasons.indices.contains(reason) { fields["reason_v2"] = "\(reason+1)" }
        return fields
    }
}

extension BiliService {
    func socialReport(_ report: SocialReport, user: Int) async throws {
        let fields = try report.fields(user: user)
        if report.message != nil {
            _ = try await request(
                "/x/bplus/im/report/add", host: "api.vc.bilibili.com", referer: "https://message.bilibili.com/",
                form: fields, user: user)
        } else {
            // Space's profile API uses a boolean status instead of a numeric code.
            let transport = session
            let req = try await prepared(
                "/ajax/report/add", host: "space.bilibili.com", referer: "https://space.bilibili.com/\(report.mid)",
                form: fields, user: user)
            guard transport === session else { throw CancellationError() }
            let (bytes, response) = try await transport.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                let result = try JSONSerialization.jsonObject(with: bytes) as? Object,
                result["status"] as? Bool == true
            else {
                throw ClientError("哔哩哔哩未确认资料举报成功")
            }
        }
    }
}

@MainActor final class SocialReportModel: ObservableObject {
    @Published var profile = Set<Int>()
    @Published var reason = -1
    @Published var details = ""
    @Published var confirm = false
    @Published var busy = false
    @Published var done = false
    @Published var error: String?
    func send(_ report: SocialReport, user: Int) {
        guard !busy, !done else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await BiliService.shared.socialReport(report, user: user)
                done = true
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SocialReportView: View {
    @ObservedObject var library: Library
    let mid: Int
    let name: String
    var line: ChatLine? = nil
    @StateObject private var state = SocialReportModel()
    var body: some View {
        SocialChild(title: line == nil ? "举报用户资料" : "举报这条私信") {
            Form {
                Text("\(name) · UID \(mid)").font(.headline)
                if let line {
                    Text(line.content).lineLimit(4)
                } else {
                    Section("举报内容，可多选") {
                        ForEach(SocialReport.targets.indices, id: \.self) { i in
                            Toggle(
                                SocialReport.targets[i],
                                isOn: Binding(
                                    get: { state.profile.contains(i + 1) },
                                    set: { yes in
                                        if yes { state.profile.insert(i + 1) } else { state.profile.remove(i + 1) }
                                    }))
                        }
                    }
                }
                let reasons = line == nil ? SocialReport.memberReasons : SocialReport.messageReasons
                Picker("举报原因", selection: $state.reason) {
                    Text(line == nil ? "不指定" : "请选择").tag(-1)
                    ForEach(reasons.indices, id: \.self) { index in Text(reasons[index]).tag(index) }
                }.pointerHighlight()
                if line != nil {
                    TextField(state.reason == 0 ? "请说明具体问题" : "补充说明（可选）", text: $state.details, axis: .vertical).pointerHighlight()
                        .lineLimit(2...5)
                }
                if let error = state.error { Text(error).foregroundStyle(.red) }
                if state.done {
                    Text("举报已提交").foregroundStyle(.secondary)
                } else if state.busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("提交举报") { state.confirm = true }
                        .disabled(
                            line == nil
                                ? state.profile.isEmpty
                                : state.reason < 0
                                    || state.reason == 0
                                        && state.details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }
            }.formStyle(.grouped).disabled(state.done)
        }
        .panelCloseDisabled(state.busy)
        .disabled(state.busy)
        .alert("使用当前账号向哔哩哔哩提交举报？", isPresented: $state.confirm) {
            Button("取消", role: .cancel) {}
            Button("确认提交", role: .destructive) {
                let report = SocialReport(
                    mid: mid, message: line?.key, profile: state.profile, reason: state.reason, details: state.details
                )
                state.send(report, user: library.account?.mid ?? 0)
            }
        }
    }
}
