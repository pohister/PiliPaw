import SwiftUI

struct SocialSubscription {
    // Bind the service's subscription key to the envelope's sender. An ID in
    // the untrusted message body cannot change the target of an update.
    let sender: Int
    let business: String
    private let numeric: Bool
    init?(_ cosmo: Object, sender: Int) {
        let key = cosmo.text("business")
        guard sender > 0, !key.isEmpty, key.utf8.count <= 128 else { return nil }
        self.sender = sender
        business = key
        numeric = cosmo["business"] is NSNumber
    }
    func payload(_ state: SocialSubscriptionState?) throws -> Data {
        var fields: Object = ["card_send_mid": sender]
        if numeric { fields["business"] = Int(business) } else { fields["business"] = business }
        if let state {
            fields["op_type"] = state.operation
            fields["cosmo_state"] = state.enabled ? 1 : 0
        }
        return try JSONSerialization.data(withJSONObject: fields)
    }
}
struct SocialSubscriptionState: Equatable {
    let operation: Int
    let enabled: Bool
    init(_ data: Object) throws {
        guard let value = Int(data.text("cosmo_state")), [0, 1].contains(value), let op = Int(data.text("op_type"))
        else { throw ClientError("未取得当前订阅状态") }
        enabled = value == 1
        operation = op
    }
}

extension BiliService {
    func socialSubscription(_ key: SocialSubscription, user: Int, change: SocialSubscriptionState? = nil) async throws
        -> Object
    {
        let path = "/x/im/notify_card/" + (change == nil ? "get_user_cosmo_state" : "update_user_cosmo_state")
        return try await request(
            path, host: "api.vc.bilibili.com", referer: "https://message.bilibili.com/", user: user,
            json: key.payload(change)
        ).object("data")
    }
}

@MainActor private final class SubscriptionModel: ObservableObject {
    @Published var current: SocialSubscriptionState?
    @Published var busy = false
    @Published var confirm = false
    @Published var error: String?
    func perform(_ key: SocialSubscription, user: Int, library: Library, change: SocialSubscriptionState? = nil) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let session = SocialAccount(library: library, user: user)
                let service = BiliService.shared
                try session.check()
                let checked = try await SocialSubscriptionState(service.socialSubscription(key, user: user))
                try session.check()
                current = checked
                if let change {
                    guard checked == change else { throw ClientError("订阅状态已变化，请重新确认") }
                    let response = try await service.socialSubscription(key, user: user, change: change)
                    try session.check()
                    current = nil
                    library.flash(response.text("text").isEmpty ? "已修改消息订阅" : response.text("text"))
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
struct SocialSubscriptionControl: View {
    @ObservedObject var library: Library
    let key: SocialSubscription
    @StateObject private var model = SubscriptionModel()
    var body: some View {
        if let user = library.account?.mid {
            if model.busy {
                ProgressView().controlSize(.small)
            } else if let state = model.current {
                Button(state.enabled ? "不再订阅此类提醒" : "恢复订阅此类提醒") { model.confirm = true }
                    .alert(state.enabled ? "不再接收此类提醒？" : "恢复接收此类提醒？", isPresented: $model.confirm) {
                        Button("取消", role: .cancel) {}
                        Button("确认修改") { model.perform(key, user: user, library: library, change: state) }
                    } message: {
                        Text("这项设置会同步到当前哔哩哔哩账号。")
                    }
            } else {
                Button("查看此类提醒的订阅状态") { model.perform(key, user: user, library: library) }
            }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}
