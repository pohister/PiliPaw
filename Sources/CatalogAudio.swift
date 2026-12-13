import CoreImage.CIFilterBuiltins
import SwiftUI

// AU resources have their own identifiers. An associated video can have a
// different creator, comment thread, and independent interaction state.
struct CatalogAudio {
    let id: Int
    let song: Video
    var label = ""
    init?(dynamic: Object, owner: Object) {
        guard dynamic.int("id") > 0 else { return nil }
        let sid = dynamic.int("id")
        var track = Video(
            id: "au:\(sid)", title: dynamic.text("title").isEmpty ? "音频 au\(sid)" : dynamic.text("title"),
            cover: BiliService.catalogImageURL(dynamic.text("cover"))?.absoluteString ?? "",
            author: owner.text("name"))
        if owner.int("mid") > 0 { track.mid = owner.int("mid") }
        id = sid
        song = track
        label = dynamic.text("label")
    }
    init?(_ song: Video) {
        guard song.id.hasPrefix("au:"), let id = Int(song.id.dropFirst(3)), id > 0 else { return nil }
        self.id = id
        self.song = song
    }
    var link: URL { URL(string: "https://www.bilibili.com/audio/au\(id)")! }
    func query(_ user: Int) -> [String: String] {
        ["up_mid": String(user), "rid": String(id), "type": "12"]
    }
    func favorite(from old: Set<Int>, to new: Set<Int>) throws -> [String: String] {
        guard old != new else { throw ClientError("收藏夹未发生变化") }
        return [
            "resources": "\(id):12",
            "add_media_ids": new.subtracting(old).sorted().map(String.init).joined(separator: ","),
            "del_media_ids": old.subtracting(new).sorted().map(String.init).joined(separator: ","),
        ]
    }
    func share(_ text: String, privateOnly: Bool) throws -> Data {
        let segment: Object = ["raw_text": text, "type": 1, "biz_id": ""]
        var request: Object = [
            "content": ["contents": [segment]], "scene": 5,
            "upload_id": "0_\(Int(Date().timeIntervalSince1970))_\(Int.random(in:1000...9999))",
            "meta": ["app_meta": ["from": "create.dynamic.web", "mobi_app": "web"]],
        ]
        if privateOnly { request["option"] = ["private_pub": 1] }
        let source: Object = ["revs_id": ["dyn_type": 256, "rid": id]]
        return try JSONSerialization.data(withJSONObject: ["dyn_req": request, "web_repost_src": source])
    }
}

private struct SongOperation: Identifiable {
    let id = UUID()
    let audio: CatalogAudio
    let user: Int
    enum Edition { case share, favorite, coin, mobile, like, triple }
    let edition: Edition
    var sharing: Bool { edition == .share }
}
@MainActor private final class SongMenuModel: ObservableObject {
    @Published var operation: SongOperation?
}
struct AudioSongActions: View {
    @ObservedObject var library: Library
    let song: Video
    @StateObject private var menu = SongMenuModel()
    var body: some View {
        if let audio = CatalogAudio(song) {
            Menu("音频操作", systemImage: "music.note.list") {
                Button("音频评论") { library.show(.repliesFor(14, audio.id, song.title)) }
                if let mid = song.mid, mid > 0 {
                    Button("UP 主的音频") { library.show(.catalogLink(.music, String(mid))) }
                }
                Divider()
                if let user = library.account?.mid {
                    if MobileRegistration(info: Bundle.main.infoDictionary ?? [:]) != nil {
                        Button("点赞或取消赞…") { menu.operation = SongOperation(audio: audio, user: user, edition: .like) }
                        Button("音频三连…") { menu.operation = SongOperation(audio: audio, user: user, edition: .triple) }
                    }
                    Button("投币…") { menu.operation = SongOperation(audio: audio, user: user, edition: .coin) }
                    Button("收藏到…") { menu.operation = SongOperation(audio: audio, user: user, edition: .favorite) }
                    Button("分享至动态…") { menu.operation = SongOperation(audio: audio, user: user, edition: .share) }
                } else {
                    Button("登录后使用音频互动") {
                        library.showLogin = true
                    }
                }
                Button("复制音频链接") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(audio.link.absoluteString, forType: .string)
                }
                Button("手机点赞、取消赞或三连…") { menu.operation = SongOperation(audio: audio, user: 0, edition: .mobile) }
                Button("前往站点音频页") { library.show(.web(song.title, audio.link)) }
            }
            .fixedSize()
            .childWindow("音频操作", item: $menu.operation) { selection in
                if selection.edition == .mobile {
                    AudioHandoff(library: library, audio: selection.audio)
                } else if selection.edition == .like || selection.edition == .triple {
                    AudioReactionPanel(library: library, audio: selection.audio, user: selection.user,
                        triple: selection.edition == .triple)
                } else if selection.edition == .coin {
                    SongCoinEditor(library: library, selection: selection)
                } else {
                    SongEditor(library: library, selection: selection)
                }
            }
        }
    }
}

@MainActor private final class SongEditorModel: ObservableObject {
    @Published var folders = [Folder]()
    @Published var previous = Set<Int>()
    @Published var chosen = Set<Int>()
    @Published var text = ""
    @Published var onlyMe = false
    @Published var busy = false
    @Published var confirm = false
    @Published var problem: String?
}
private struct SongEditor: View {
    @ObservedObject var library: Library
    let selection: SongOperation
    @Environment(\.closePanel) private var dismiss
    @StateObject private var model = SongEditorModel()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selection.sharing ? "分享音频至动态" : "收藏音频").font(.headline)
            Text(selection.audio.song.title).lineLimit(2)
            if selection.sharing {
                TextField("说说这首音频…", text: $model.text, axis: .vertical).pointerHighlight().lineLimit(4...8).textFieldStyle(
                    .roundedBorder)
                Toggle("仅自己可见", isOn: $model.onlyMe)
            } else {
                List(model.folders) { folder in
                    Toggle(
                        isOn: Binding(
                            get: { model.chosen.contains(folder.id) },
                            set: { flag in
                                if flag { model.chosen.insert(folder.id) } else { model.chosen.remove(folder.id) }
                            }
                        )
                    ) {
                        Text(folder.title)
                        if folder.privateFolder { Image(systemName: "lock") }
                    }
                }.frame(idealHeight: 245)
                if model.folders.isEmpty && !model.busy && model.problem == nil { Text("请先在“我的收藏”中创建收藏夹。") }
            }
            if let problem = model.problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selection.sharing ? "发布…" : "保存") {
                    if selection.sharing { model.confirm = true } else { save() }
                }.hoverButtons(.borderedProminent).disabled(!selection.sharing && model.chosen == model.previous)
            }
        }.padding(20).frame(idealWidth: 420).disabled(model.busy).panelCloseDisabled(model.busy)
            .alert(model.onlyMe ? "发布仅自己可见的音频动态？" : "公开分享这首音频至动态？", isPresented: $model.confirm) {
                Button("取消", role: .cancel) {}
                Button("发布") { save() }
            } message: {
                Text(selection.audio.song.title)
            }
            .task { if !selection.sharing { await load() } }
    }
    private func checkAccount() throws {
        guard library.account?.mid == selection.user else { throw ClientError("登录账号已切换，请重新打开") }
    }
    private func load() async {
        model.busy = true
        defer { model.busy = false }
        do {
            try checkAccount()
            let response = try await BiliService.shared.request(
                "/x/v3/fav/folder/created/list-all", selection.audio.query(selection.user))
            try Task.checkCancellation()
            try checkAccount()
            model.folders = response.object("data").items("list").compactMap { row in
                guard row.int("id") > 0 else { return nil }
                return Folder(
                    id: row.int("id"), title: row.text("title"), selected: row.int("fav_state") == 1,
                    privateFolder: row.int("attr") & 1 != 0)
            }
            model.previous = Set(model.folders.filter(\.selected).map(\.id))
            model.chosen = model.previous
        } catch { if !Task.isCancelled { model.problem = error.localizedDescription } }
    }
    private func save() {
        guard !model.busy else { return }
        model.busy = true
        model.problem = nil
        Task {
            defer { model.busy = false }
            do {
                try checkAccount()
                let audio = selection.audio
                if selection.sharing {
                    let payload = try audio.share(model.text, privateOnly: model.onlyMe)
                    _ = try await BiliService.shared.request(
                        "/x/dynamic/feed/create/dyn",
                        [
                            "platform": "web", "x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\"}",
                            "x-bili-web-req-json": "{\"spm_id\":\"333.999\"}",
                        ],
                        referer: "https://t.bilibili.com/", user: selection.user, json: payload)
                } else {
                    let fields = try audio.favorite(from: model.previous, to: model.chosen)
                    _ = try await BiliService.shared.request(
                        "/x/v3/fav/resource/batch-deal", referer: audio.link.absoluteString, form: fields,
                        user: selection.user)
                }
                dismiss()
                library.flash(selection.sharing ? "音频动态已提交" : "音频收藏已更新")
            } catch { model.problem = error.localizedDescription }
        }
    }
}

// The public AU player uses a separate coin API. Never submit an audio SID
// to the video endpoint or infer the linked video's interaction state.
struct CatalogCoin {
    let audio: CatalogAudio
    let spent: Int
    let limit: Int
    var remaining: Int { max(0, limit - spent) }
    init(_ audio: CatalogAudio, info: Object, state: Object) throws {
        guard info.int("id") == audio.id, let kind = Int(info.text("crtype")), let flags = Int(info.text("limit")),
            flags == 0
        else { throw ClientError("此音频未开放网页投币") }
        guard let amount = Int(state.text("data")), (0...2).contains(amount) else { throw ClientError("未能确认已投币数量") }
        self.audio = audio
        spent = amount
        limit = kind == 3 ? 1 : 2
    }
    func fields(_ n: Int) throws -> [String: String] {
        guard n > 0, n <= remaining else { throw ClientError("超出音频投币上限") }
        return ["sid": String(audio.id), "multiply": String(n)]
    }
}
extension BiliService {
    func catalogCoin(_ audio: CatalogAudio) async throws -> CatalogCoin {
        let params = ["sid": String(audio.id)]
        async let info = request(
            "/audio/music-service-c/web/song/info", params, host: "www.bilibili.com",
            referer: audio.link.absoluteString)
        async let state = request(
            "/audio/music-service-c/web/coin/audio", params, host: "www.bilibili.com",
            referer: audio.link.absoluteString)
        return try await CatalogCoin(audio, info: info.object("data"), state: state)
    }
}
@MainActor private final class SongCoinModel: ObservableObject {
    @Published var offer: CatalogCoin?
    @Published var amount = 1
    @Published var confirm = false
    @Published var busy = false
    @Published var error: String?
}
private struct SongCoinEditor: View {
    @ObservedObject var library: Library
    let selection: SongOperation
    @Environment(\.closePanel) private var dismiss
    @StateObject private var model = SongCoinModel()
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("音频投币").font(.headline)
            Text(selection.audio.song.title).lineLimit(2)
            if let offer = model.offer {
                Text("已投 \(offer.spent) 枚，最多 \(offer.limit) 枚").foregroundStyle(.secondary)
                if offer.remaining > 0 {
                    Picker("投币数量", selection: $model.amount) {
                        ForEach(1...offer.remaining, id: \.self) { count in Text("\(count) 枚").tag(count) }
                    }.pointerHighlight().pickerStyle(.segmented)
                }
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("投币…") { model.confirm = true }.disabled((model.offer?.remaining ?? 0) < 1)
            }
        }.frame(idealWidth: 350).padding(20).disabled(model.busy).panelCloseDisabled(model.busy)
            .task {
                model.busy = true
                defer { model.busy = false }
                do {
                    let offer = try await BiliService.shared.catalogCoin(selection.audio)
                    try Task.checkCancellation()
                    guard library.account?.mid == selection.user else { throw ClientError("账号已切换") }
                    model.offer = offer
                } catch { if !Task.isCancelled { model.error = error.localizedDescription } }
            }
            .alert("向音频投 \(model.amount) 枚硬币？", isPresented: $model.confirm) {
                Button("取消", role: .cancel) {}
                Button("确认投币") { submit() }
            } message: {
                Text("将投给「\(selection.audio.song.title)」。投出后无法撤回。")
            }
    }
    private func submit() {
        guard !model.busy, let offer = model.offer else { return }
        model.busy = true
        model.offer = nil
        Task {
            defer { model.busy = false }
            do {
                guard library.account?.mid == selection.user else { throw ClientError("账号已切换") }
                let fields = try offer.fields(model.amount)
                _ = try await BiliService.shared.request(
                    "/audio/music-service-c/web/coin/add", host: "www.bilibili.com",
                    referer: offer.audio.link.absoluteString, form: fields, user: selection.user)
                library.flash("音频投币成功")
                dismiss()
            } catch { model.error = error.localizedDescription + "。请重新打开核对投币状态。" }
        }
    }
}

/// The AU web player reports these two states only. Neither the linked video's
/// like flag nor the existence of a coin is evidence of an AU like.
struct AudioWebState {
    let spent: Int
    let favorite: Bool

    init(coin: Object, collection: Object) throws {
        guard let amount = coin["data"] as? NSNumber, CFGetTypeID(amount) != CFBooleanGetTypeID(),
            let count = Int(amount.stringValue), (0...2).contains(count),
            let flag = collection["data"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID()
        else { throw ClientError("无法确认此音频的投币或收藏状态") }
        spent = count
        favorite = flag.boolValue
    }
}

extension BiliService {
    func audioWebState(_ audio: CatalogAudio, user: Int) async throws -> AudioWebState {
        let transport = session
        guard try await account()?.mid == user else { throw ClientError("网页登录已失效或账号已切换") }
        let params = ["sid": String(audio.id)]
        async let coin = request(
            "/audio/music-service-c/web/coin/audio", params, host: "www.bilibili.com",
            referer: audio.link.absoluteString)
        async let collection = request(
            "/audio/music-service-c/web/collections/songs-coll", params, host: "www.bilibili.com",
            referer: audio.link.absoluteString)
        let result = try await AudioWebState(coin: coin, collection: collection)
        guard transport === session else { throw ClientError("登录账号已切换") }
        return result
    }
}

@MainActor private final class HandoffReview: ObservableObject {
    @Published var state: AudioWebState?
    @Published var problem: String?
    @Published var refresh = 0
    @Published var operation: SongOperation?
}

struct AudioHandoff: View {
    @Environment(\.closePanel) private var dismiss
    @ObservedObject var library: Library
    let audio: CatalogAudio
    let image: NSImage?
    @StateObject private var model = HandoffReview()

    init(library: Library, audio: CatalogAudio) {
        self.library = library
        self.audio = audio
        let qr = CIFilter.qrCodeGenerator()
        qr.message = Data(audio.link.absoluteString.utf8)
        if let output = qr.outputImage?.transformed(by: CGAffineTransform(scaleX: 7, y: 7)),
            let code = CIContext().createCGImage(output, from: output.extent)
        {
            image = NSImage(cgImage: code, size: NSSize(width: code.width, height: code.height))
        } else {
            image = nil
        }
    }
    var body: some View {
        VStack(spacing: 14) {
            Text(audio.song.title).font(.headline).lineLimit(2)
            if let image {
                Image(nsImage: image).interpolation(.none).padding().background(.white, in: .rect(cornerRadius: 12))
                Text("用哔哩哔哩扫描二维码，打开音频后在手机上操作。")
            } else {
                Text("无法生成二维码，可复制以下链接。")
            }
            Text(audio.link.absoluteString).textSelection(.enabled).foregroundStyle(.secondary)
            if let user = library.account?.mid {
                VStack(alignment: .leading, spacing: 8) {
                    Text("当前账号 UID \(String(user))").font(.headline)
                    HStack {
                        if let state = model.state {
                            Text("已投 \(state.spent) 枚 · \(state.favorite ? "已收藏" : "未收藏")")
                        } else if let problem = model.problem {
                            Text(problem).foregroundStyle(.red)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Spacer()
                        Button("核对投币和收藏") { model.refresh += 1 }
                            .disabled(model.state == nil && model.problem == nil)
                    }
                    Text("请在手机上核对点赞状态。三连可能消耗硬币。如果刚在手机上操作，请先刷新，避免重复投币。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text("Mac 上单独操作").foregroundStyle(.secondary)
                        Spacer()
                        Button("投币…") { model.operation = SongOperation(audio: audio, user: user, edition: .coin) }
                        Button("管理收藏…") { model.operation = SongOperation(audio: audio, user: user, edition: .favorite) }
                    }
                }
                .childWindow("音频操作", item: $model.operation, onDismiss: { model.refresh += 1 }) { selection in
                    if selection.edition == .coin {
                        SongCoinEditor(library: library, selection: selection)
                    } else {
                        SongEditor(library: library, selection: selection)
                    }
                }
                .task(id: model.refresh) {
                    model.state = nil
                    model.problem = nil
                    do {
                        let result = try await BiliService.shared.audioWebState(audio, user: user)
                        try Task.checkCancellation()
                        if library.account?.mid == user { model.state = result }
                    } catch {
                        if !Task.isCancelled { model.problem = error.localizedDescription }
                    }
                }
            }
            Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(22).frame(idealWidth: 410)
        .onChange(of: library.account?.mid) { _, _ in dismiss() }
    }
}
