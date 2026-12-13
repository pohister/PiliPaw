import SwiftUI

struct AudioProposal: Equatable {
    let sid: Int
    let state: AudioReactionState
    let call: AudioListenerCall
    let remaining: Int
    let spent: Int
    var available: Bool { call != .triple || !state.complete }

    init(sid: Int, state: AudioReactionState, triple: Bool, coin: CatalogCoin?) throws {
        self.sid = sid
        self.state = state
        call = triple ? .triple : (state.liked ? .unlike : .like)
        if triple {
            guard let coin, coin.audio.id == sid, coin.spent <= coin.limit, (coin.spent > 0) == state.coined else {
                throw ClientError("音频投币状态与移动端不一致，请稍后刷新")
            }
            remaining = coin.remaining
            spent = coin.spent
        } else {
            spent = 0
            remaining = 0
        }
    }

    // Confirmation binds to the AU, existing reactions and coin allowance.
    // A changed offer must be displayed and confirmed again before any write.
    @MainActor func submit(refreshed: AudioProposal, request: (AudioListenerCall) async throws -> AudioProto)
        async throws -> (state: AudioReactionState, note: String)
    {
        guard available, self == refreshed else { throw ClientError("互动状态已变更，请刷新后重新确认") }
        try Task.checkCancellation()
        let reply = try await request(call)
        let receipt = call == .triple ? try AudioListenerCall.tripleReceipt(reply) : nil
        try Task.checkCancellation()
        let after = try AudioListenerCall.current(await request(.playlist), sid: sid)
        return (after, call.outcome(before: state, after: after, receipt: receipt))
    }
}

@MainActor private final class AudioReview: ObservableObject {
    @Published var grant: MobileGrant?
    @Published var offer: AudioProposal?
    @Published var confirm = false
    @Published var busy = false
    @Published var phone = false
    @Published var status: String?
    @Published var problem: String?
    var work: Task<Void, Never>?
    func close() {
        work?.cancel()
        work = nil
        grant = nil
        offer = nil
    }
}

struct AudioReactionPanel: View {
    @ObservedObject var library: Library
    let audio: CatalogAudio
    let user: Int
    let triple: Bool
    @Environment(\.closePanel) private var dismiss
    @StateObject private var model = AudioReview()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(triple ? "音频三连" : "音频点赞").font(.title3.bold())
            Text("AU\(String(audio.id)) · \(audio.song.title)").lineLimit(2)
            Divider()
            if let grant = model.grant {
                if let offer = model.offer {
                    Text(offer.state.summary)
                    if triple {
                        Text("已投 \(offer.spent) 枚，最多还可投 \(offer.remaining) 枚。")
                        if !offer.available { Text("当前已完成三连。") }
                    }
                }
                if let status = model.status { Text(status) }
                if let problem = model.problem { Text(problem).foregroundStyle(.red) }
                HStack {
                    if model.busy {
                        ProgressView().controlSize(.small)
                        Text("正在核对…")
                    }
                    Spacer()
                    Button("刷新状态") { query(grant) }
                    if let offer = model.offer, offer.available {
                        Button("\(offer.call.title)…") { model.confirm = true }.hoverButtons(.borderedProminent)
                    }
                }
                .disabled(model.busy)
                .onAppear { query(grant) }
            } else {
                MobileAuthorization(library: library, user: user, scope: .audio(audio.id), grant: $model.grant)
            }
            HStack {
                Button("手机扫码打开音频…") { model.phone = true }.disabled(model.busy)
                if model.grant != nil {
                    Button("重新授权") { model.close() }.disabled(model.busy)
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.busy)
            }
        }
        .frame(idealWidth: 392, alignment: .leading).padding(20)
        .panelCloseDisabled(model.busy)
        .childWindow("手机音频操作", isPresented: $model.phone) { AudioHandoff(library: library, audio: audio) }
        .onDisappear { model.close() }
        .onChange(of: library.account?.mid) { _, id in
            if id != user {
                model.close()
                dismiss()
            }
        }
        .alert("确认\(model.offer?.call.title ?? "")？", isPresented: $model.confirm, presenting: model.offer) { offer in
            Button("取消", role: .cancel) {}
            Button("确认\(offer.call.title)") { if let grant = model.grant { query(grant, confirming: offer) } }
        } message: { offer in
            let name = "账号 \(String(user)) · AU\(String(audio.id))「\(audio.song.title)」"
            if triple {
                Text("\(name)\n将请求点赞、投币和收藏。最多消耗 \(offer.remaining) 枚硬币，投出后无法撤回。")
            } else {
                Text(name)
            }
        }
    }

    private func check(_ grant: MobileGrant) throws {
        try Task.checkCancellation()
        guard library.account?.mid == user, grant.mid == user, grant.scope == .audio(audio.id) else {
            throw ClientError("账号或音频已变更")
        }
    }
    private func query(_ grant: MobileGrant, confirming offer: AudioProposal? = nil) {
        guard !model.busy else { return }
        model.busy = true
        model.offer = nil
        model.problem = nil
        model.status = nil
        model.work = Task {
            defer {
                model.work = nil
                model.busy = false
            }
            var submitting = false
            do {
                try check(grant)
                if offer != nil {
                    let web = try await BiliService.shared.account()
                    guard web?.mid == user else { throw ClientError("网页登录已失效或登录账号已切换") }
                    try check(grant)
                }
                let row = try await grant.execute(.playlist, current: library.account?.mid)
                try check(grant)
                let state = try AudioListenerCall.current(row, sid: audio.id)
                let coin = triple ? try await BiliService.shared.catalogCoin(audio) : nil
                try check(grant)
                let fresh = try AudioProposal(sid: audio.id, state: state, triple: triple, coin: coin)
                guard let offer else {
                    model.offer = fresh
                    return
                }
                let result = try await offer.submit(refreshed: fresh) { call in
                    try check(grant)
                    if call != .playlist { submitting = true }
                    return try await grant.execute(call, current: library.account?.mid)
                }
                try check(grant)
                model.status = result.note
                if !triple {
                    model.offer = try AudioProposal(sid: audio.id, state: result.state, triple: false, coin: nil)
                }
            } catch {
                if !Task.isCancelled {
                    let caution = submitting ? "。结果可能尚未同步，请先刷新状态，避免重复提交。" : ""
                    model.problem = error.localizedDescription + caution
                }
            }
        }
    }
}
